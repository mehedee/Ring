import Foundation

/// Audio processing presets (spec §6.4).
enum ProcessingPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case originalFidelity
    case iPhoneSpeaker
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .originalFidelity: "Original Fidelity"
        case .iPhoneSpeaker: "iPhone Speaker Optimized"
        case .custom: "Custom"
        }
    }

    var summary: String {
        switch self {
        case .originalFidelity:
            "No EQ, compression, normalization or enhancement. Only trim and fades are applied."
        case .iPhoneSpeaker:
            "Experimental EQ starting point for small phone speakers. Not a measured iPhone calibration."
        case .custom:
            "Manual EQ, gain, loudness normalization and peak limiting."
        }
    }
}

/// One peaking EQ band.
struct EQBand: Sendable, Equatable, Codable, Identifiable {
    var id: Double { frequency }
    var frequency: Double
    var gainDB: Double
    var q: Double = 1.0

    var label: String {
        frequency >= 1000 ? String(format: frequency.truncatingRemainder(dividingBy: 1000) == 0 ? "%.0f kHz" : "%.1f kHz", frequency / 1000)
                          : String(format: "%.0f Hz", frequency)
    }
}

/// Every processing parameter applied between trimming and fades.
struct ProcessingSettings: Sendable, Equatable, Codable {
    static let gainRange: ClosedRange<Double> = -12...12
    static let gainStep: Double = 0.5
    static let eqGainRange: ClosedRange<Double> = -12...12
    static let loudnessRange: ClosedRange<Double> = -20...(-8)

    var preset: ProcessingPreset = .originalFidelity
    var gainDB: Double = 0

    var eqEnabled = false
    var highPassEnabled = false
    var highPassFrequency: Double = 55
    var bands: [EQBand] = ProcessingSettings.flatBands

    var normalizationEnabled = false
    var targetLUFS: Double = -12
    var truePeakCeilingDB: Double = -1

    var limiterEnabled = false
    var limiterCeilingDB: Double = -1

    /// The fixed band layout used by every preset.
    static let bandFrequencies: [Double] = [80, 180, 250, 400, 1000, 2500, 4000, 16000]

    static var flatBands: [EQBand] { bandFrequencies.map { EQBand(frequency: $0, gainDB: 0) } }

    static func preset(_ preset: ProcessingPreset) -> ProcessingSettings {
        switch preset {
        case .originalFidelity:
            return ProcessingSettings()
        case .iPhoneSpeaker:
            var s = ProcessingSettings()
            s.preset = .iPhoneSpeaker
            s.eqEnabled = true
            s.highPassEnabled = true
            s.highPassFrequency = 55
            let gains: [Double: Double] = [80: -2, 180: 1.5, 250: 2, 400: 1, 1000: 0, 2500: 1, 4000: 1, 16000: -1]
            s.bands = bandFrequencies.map { EQBand(frequency: $0, gainDB: gains[$0] ?? 0) }
            return s
        case .custom:
            var s = ProcessingSettings()
            s.preset = .custom
            return s
        }
    }

    /// `true` when the signal path applies nothing beyond trim and fades.
    var isBypass: Bool {
        gainDB == 0 && !hasActiveEQ && !normalizationEnabled && !limiterEnabled
    }

    var hasActiveEQ: Bool {
        eqEnabled && (highPassEnabled || bands.contains { $0.gainDB != 0 })
    }

    static func roundedGain(_ value: Double) -> Double {
        let stepped = (value / gainStep).rounded() * gainStep
        return min(max(stepped, gainRange.lowerBound), gainRange.upperBound)
    }
}
