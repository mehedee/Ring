import Foundation

/// User-facing errors raised by the audio services.
enum AudioError: LocalizedError, Equatable {
    case fileNotFound(String)
    case unreadable(String)
    case emptyFile(String)
    case unsupportedFormat(String)
    case corrupted(String, detail: String)
    case drmProtected(String)
    case tooShort(String, seconds: Double)
    case decodingFailed(String)
    case encoderUnavailable(String)
    case unsupportedEncoderSetting(String)
    case encodingFailed(String)
    case destinationNotWritable(String)
    case fileExists(String)
    case invalidFileName
    case validationFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let name): "“\(name)” could not be found."
        case .unreadable(let name): "“\(name)” could not be read. Check that you have permission to open it."
        case .emptyFile(let name): "“\(name)” is empty."
        case .unsupportedFormat(let name): "“\(name)” is not an audio format supported by macOS."
        case .corrupted(let name, let detail): "“\(name)” appears to be damaged or incomplete. \(detail)"
        case .drmProtected(let name): "“\(name)” is DRM-protected and cannot be used to create a ringtone."
        case .tooShort(let name, let seconds):
            "“\(name)” is only \(String(format: "%.2f", seconds)) s long. A ringtone must be at least 1 second."
        case .decodingFailed(let detail): "The audio could not be decoded. \(detail)"
        case .encoderUnavailable(let detail): "The Apple AAC encoder is unavailable. \(detail)"
        case .unsupportedEncoderSetting(let detail): "The AAC encoder does not support this setting. \(detail)"
        case .encodingFailed(let detail): "AAC encoding failed. \(detail)"
        case .destinationNotWritable(let path): "The folder “\(path)” is not writable."
        case .fileExists(let name): "“\(name)” already exists. Choose a different name; existing files are never overwritten."
        case .invalidFileName: "Enter a valid file name."
        case .validationFailed(let detail): "The exported file failed validation. \(detail)"
        case .cancelled: "The operation was cancelled."
        }
    }
}

extension OSStatus {
    /// Four-character code when printable, otherwise the decimal value.
    var fourCharDescription: String {
        let n = UInt32(bitPattern: self)
        let bytes = [UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]
        if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
            return "'" + String(decoding: bytes, as: UTF8.self) + "' (\(self))"
        }
        return "\(self)"
    }
}
