import AVFoundation
import Foundation
@testable import Ringtone_Studio

/// Generates test audio at runtime (nothing binary is committed) and locates the user's MP3s.
enum Fixtures {
    /// Per-process scratch directory, removed by `cleanup()`.
    static let directory: URL = {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("RingtoneStudioTests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func newDirectory(_ name: String = UUID().uuidString) throws -> URL {
        let url = directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Signals

    /// Deterministic test signal: 220 Hz + 3 kHz sine mix with a slow amplitude envelope,
    /// different per channel so channel mapping errors are visible.
    static func signal(seconds: Double, sampleRate: Double, channels: Int, amplitude: Float = 0.5) -> PCMAudio {
        let frames = Int(seconds * sampleRate)
        let data: [[Float]] = (0..<channels).map { c in
            (0..<frames).map { i in
                let t = Double(i) / sampleRate
                let env = 0.75 + 0.25 * sin(2 * .pi * 0.5 * t)
                let s = 0.7 * sin(2 * .pi * (220 + 110 * Double(c)) * t) + 0.3 * sin(2 * .pi * 3000 * t)
                return amplitude * Float(env * s)
            }
        }
        return PCMAudio(channels: data, sampleRate: sampleRate)
    }

    static func sine(frequency: Double, amplitude: Double, seconds: Double, sampleRate: Double, channels: Int, phase: Double = 0) -> PCMAudio {
        let frames = Int(seconds * sampleRate)
        let samples = (0..<frames).map { Float(amplitude * sin(2 * .pi * frequency * Double($0) / sampleRate + phase)) }
        return PCMAudio(channels: Array(repeating: samples, count: channels), sampleRate: sampleRate)
    }

    // MARK: Files

    /// Writes PCM as integer WAV/AIFF with the given bit depth.
    @discardableResult
    static func writePCM(_ audio: PCMAudio, name: String, bitDepth: Int = 16, aiff: Bool = false, in dir: URL? = nil) throws -> URL {
        let url = (dir ?? directory).appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: audio.sampleRate,
            AVNumberOfChannelsKey: audio.channelCount,
            AVLinearPCMBitDepthKey: bitDepth,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: aiff,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = audio.makeBuffer() else { throw AudioError.encodingFailed("buffer") }
        try file.write(from: buffer)
        return url
    }

    /// Converts a file with Apple's afconvert (argument array, no shell).
    @discardableResult
    static func afconvert(_ input: URL, to name: String, arguments: [String]) throws -> URL {
        let output = directory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: output)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        process.arguments = arguments + [input.path, output.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw AudioError.encodingFailed("afconvert \(arguments) failed") }
        return output
    }

    static func corruptedFile(name: String, bytes: Int = 50_000) throws -> URL {
        let url = directory.appendingPathComponent(name)
        var generator = SystemRandomNumberGenerator()
        let data = Data((0..<bytes).map { _ in UInt8.random(in: 0...255, using: &generator) })
        try data.write(to: url)
        return url
    }

    // MARK: User MP3s (read-only)

    static var mp3Directory: URL {
        if let env = ProcessInfo.processInfo.environment["RS_FIXTURE_MP3_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    static let referenceName = "PsychodelicVision VIP.mp3"
    static let shortName = "John Wick Bgm Ringtone ｜ John Wick 4 ｜ 2M Music.mp3"
    static let mediumName = "Naruto Shippuden OST II - Hyouhaku + Kokuten.mp3"

    static func userMP3(_ name: String) -> URL? {
        let url = mp3Directory.appendingPathComponent(name)
        return FileManager.default.isReadableFile(atPath: url.path) ? url : nil
    }

    static var hasReferenceMP3: Bool { userMP3(referenceName) != nil }
    static var hasAllUserMP3s: Bool { [referenceName, shortName, mediumName].allSatisfy { userMP3($0) != nil } }
}

extension PCMAudio {
    func slice(_ range: Range<Int>) -> PCMAudio {
        PCMAudio(channels: channels.map { Array($0[range]) }, sampleRate: sampleRate)
    }
}
