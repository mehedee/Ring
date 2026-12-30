import AVFoundation
import CryptoKit

/// Multi-resolution min/max envelope of a whole file (all channels combined).
///
/// Level 0 stores one (min, max) pair per `baseBucket` frames; each further level
/// halves the resolution. Rendering picks the coarsest level that still has at least
/// one bucket per pixel, so drawing cost is proportional to the view width, not the file length.
struct WaveformData: Sendable, Equatable {
    static let baseBucket = 32

    let sampleRate: Double
    let frameCount: Int64
    /// `levels[k]` holds interleaved [min0, max0, min1, max1, …] for bucket size `baseBucket << k`.
    let levels: [[Float]]

    func bucketSize(level: Int) -> Int { Self.baseBucket << level }
    func bucketCount(level: Int) -> Int { levels[level].count / 2 }

    /// Chooses the level whose bucket size is the largest not exceeding `framesPerPixel`.
    func level(forFramesPerPixel fpp: Double) -> Int {
        var level = 0
        while level + 1 < levels.count, Double(bucketSize(level: level + 1)) <= fpp { level += 1 }
        return level
    }

    /// Min/max over the frame range `[from, to)` using the given level.
    func envelope(from: Double, to: Double, level: Int) -> (min: Float, max: Float)? {
        let size = Double(bucketSize(level: level))
        let count = bucketCount(level: level)
        guard count > 0 else { return nil }
        var first = Int(from / size)
        var last = Int(ceil(to / size)) - 1
        first = max(0, first)
        last = min(count - 1, max(last, first))
        guard first < count, last >= 0 else { return nil }
        var lo = Float.greatestFiniteMagnitude, hi = -Float.greatestFiniteMagnitude
        levels[level].withUnsafeBufferPointer { p in
            for b in first...last {
                lo = min(lo, p[2 * b])
                hi = max(hi, p[2 * b + 1])
            }
        }
        return (lo, hi)
    }

    static func buildLevels(base: [Float]) -> [[Float]] {
        var levels = [base]
        while let last = levels.last, last.count / 2 > 512 {
            let n = last.count / 2
            let m = (n + 1) / 2
            var next = [Float](repeating: 0, count: m * 2)
            for i in 0..<m {
                let a = 2 * i, b = min(2 * i + 1, n - 1)
                next[2 * i] = min(last[2 * a], last[2 * b])
                next[2 * i + 1] = max(last[2 * a + 1], last[2 * b + 1])
            }
            levels.append(next)
        }
        return levels
    }
}

/// A short run of raw samples (mono mix) for drawing individual samples at high zoom.
struct RawSampleWindow: Sendable, Equatable {
    let startFrame: Int64
    let samples: [Float]
    var endFrame: Int64 { startFrame + Int64(samples.count) }
}

protocol WaveformProviding: Sendable {
    func waveform(for url: URL, progress: @Sendable @escaping (Double) -> Void) async throws -> WaveformData
    func rawSamples(for url: URL, from start: Int64, count: Int) async throws -> RawSampleWindow
    func clearCache() async throws
    func cacheSize() async -> Int64
}

extension FileManager {
    /// Space the files inside these folders take on disk.
    func allocatedSize(of folders: [URL]) -> Int64 {
        folders.reduce(0) { total, folder in
            let files = enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
            return (files?.allObjects as? [URL] ?? []).reduce(total) {
                $0 + Int64((try? $1.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
            }
        }
    }
}

/// Generates waveform envelopes off the main actor by streaming the file in chunks
/// (the whole file is never held in memory) and caches them in memory and on disk.
actor WaveformService: WaveformProviding {
    private var memoryCache: [String: WaveformData] = [:]
    private var memoryOrder: [String] = []
    private var cacheGeneration = 0
    private let cacheDirectory: URL?
    private let maxMemoryEntries = 4

    init(cacheDirectory: URL? = WaveformService.defaultCacheDirectory) {
        self.cacheDirectory = cacheDirectory
    }

    static var defaultCacheDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("com.mehedee.RingtoneStudio/Waveforms", isDirectory: true)
    }

    func waveform(for url: URL, progress: @Sendable @escaping (Double) -> Void) async throws -> WaveformData {
        let key = Self.cacheKey(for: url)
        if let key, let cached = memoryCache[key] {
            progress(1)
            return cached
        }
        if let key, let cached = loadFromDisk(key: key) {
            remember(cached, key: key)
            progress(1)
            return cached
        }
        let generation = cacheGeneration
        let data = try await Self.generate(url: url, progress: progress)
        if let key, generation == cacheGeneration {
            remember(data, key: key)
            saveToDisk(data, key: key)
        }
        return data
    }

    func rawSamples(for url: URL, from start: Int64, count: Int) async throws -> RawSampleWindow {
        try await Self.readRaw(url: url, start: start, count: count)
    }

    func clearCache() async throws {
        cacheGeneration += 1
        memoryCache.removeAll()
        memoryOrder.removeAll()
        if let cacheDirectory, FileManager.default.fileExists(atPath: cacheDirectory.path) {
            try FileManager.default.removeItem(at: cacheDirectory)
        }
    }

    func cacheSize() -> Int64 { FileManager.default.allocatedSize(of: cacheDirectory.map { [$0] } ?? []) }

    // MARK: Generation

    @concurrent
    static func generate(url: URL, progress: @Sendable @escaping (Double) -> Void) async throws -> WaveformData {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch {
            throw AudioError.decodingFailed(error.localizedDescription)
        }
        let format = file.processingFormat
        let total = file.length
        let chunkFrames = AVAudioFrameCount(WaveformData.baseBucket * 4096)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else {
            throw AudioError.decodingFailed("Could not allocate a decode buffer.")
        }
        let bucket = WaveformData.baseBucket
        let bucketCount = Int((total + Int64(bucket) - 1) / Int64(bucket))
        var base = [Float](repeating: 0, count: bucketCount * 2)
        var bucketIndex = 0
        var read: Int64 = 0
        let channels = Int(format.channelCount)

        while read < total {
            try Task.checkCancellation()
            let want = AVAudioFrameCount(min(Int64(chunkFrames), total - read))
            do { try file.read(into: buffer, frameCount: want) } catch {
                throw AudioError.corrupted(url.lastPathComponent, detail: "Decoding stopped at \(TimeCode.format(frames: read, sampleRate: format.sampleRate)) (\(error.localizedDescription)).")
            }
            let got = Int(buffer.frameLength)
            if got == 0 { break }
            guard let data = buffer.floatChannelData else { break }
            var offset = 0
            while offset < got, bucketIndex < bucketCount {
                let end = min(offset + bucket, got)
                var lo = Float.greatestFiniteMagnitude, hi = -Float.greatestFiniteMagnitude
                for c in 0..<channels {
                    let p = data[c]
                    for i in offset..<end {
                        let v = p[i]
                        if v < lo { lo = v }
                        if v > hi { hi = v }
                    }
                }
                base[2 * bucketIndex] = lo
                base[2 * bucketIndex + 1] = hi
                bucketIndex += 1
                offset = end
            }
            read += Int64(got)
            progress(Double(read) / Double(max(total, 1)))
        }
        if bucketIndex < bucketCount { base.removeSubrange((bucketIndex * 2)...) }
        return WaveformData(sampleRate: format.sampleRate, frameCount: read, levels: WaveformData.buildLevels(base: base))
    }

    @concurrent
    static func readRaw(url: URL, start: Int64, count: Int) async throws -> RawSampleWindow {
        let file = try AVAudioFile(forReading: url)
        let begin = min(max(0, start), file.length)
        let frames = AVAudioFrameCount(min(Int64(count), file.length - begin))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
            return RawSampleWindow(startFrame: begin, samples: [])
        }
        file.framePosition = begin
        try file.read(into: buffer, frameCount: frames)
        let pcm = PCMAudio(buffer: buffer)?.mapped(toChannels: 1)
        return RawSampleWindow(startFrame: begin, samples: pcm?.channels.first ?? [])
    }

    // MARK: Cache

    /// Key = path + size + modification date, so edited files regenerate.
    static func cacheKey(for url: URL) -> String? {
        // A fresh URL avoids Foundation's per-instance resource value cache (stale after edits).
        let url = URL(fileURLWithPath: url.path)
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let date = values.contentModificationDate else { return nil }
        let raw = "v1|\(url.standardizedFileURL.path)|\(size)|\(date.timeIntervalSince1970)|\(WaveformData.baseBucket)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func remember(_ data: WaveformData, key: String) {
        memoryCache[key] = data
        memoryOrder.removeAll { $0 == key }
        memoryOrder.append(key)
        while memoryOrder.count > maxMemoryEntries {
            memoryCache[memoryOrder.removeFirst()] = nil
        }
    }

    private func saveToDisk(_ data: WaveformData, key: String) {
        guard let dir = cacheDirectory, let base = data.levels.first else { return }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var blob = Data()
            var header: [Double] = [data.sampleRate, Double(data.frameCount), Double(base.count)]
            blob.append(Data(bytes: &header, count: MemoryLayout<Double>.size * header.count))
            base.withUnsafeBufferPointer { blob.append(Data(buffer: $0)) }
            try blob.write(to: dir.appendingPathComponent(key + ".wfm"), options: .atomic)
        } catch {
            // The cache is an optimisation only; failures fall back to regeneration.
        }
    }

    private func loadFromDisk(key: String) -> WaveformData? {
        guard let dir = cacheDirectory,
              let blob = try? Data(contentsOf: dir.appendingPathComponent(key + ".wfm")),
              blob.count >= 24 else { return nil }
        var header = [Double](repeating: 0, count: 3)
        _ = header.withUnsafeMutableBytes { blob.copyBytes(to: $0, from: 0..<24) }
        guard header[2].isFinite, header[2] >= 0 else { return nil }
        let count = Int(header[2])
        guard blob.count == 24 + count * MemoryLayout<Float>.size else { return nil }
        var base = [Float](repeating: 0, count: count)
        _ = base.withUnsafeMutableBytes { blob.copyBytes(to: $0, from: 24..<blob.count) }
        return WaveformData(sampleRate: header[0], frameCount: Int64(header[1]), levels: WaveformData.buildLevels(base: base))
    }
}
