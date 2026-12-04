import AmgiAppCore
import CoreTransferable
import Foundation
import ImageIO
import AVFoundation
import UniformTypeIdentifiers

/// A photo or PDF sent with one message. Cloud models only: Apple's
/// on-device model takes text.
struct AssistantAttachment: Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case image, pdf, audio }

    let id: UUID
    let kind: Kind
    let name: String
    let data: Data
    let mimeType: String
    /// A small JPEG for the chip.
    let thumbnail: Data?

    var dataURL: String { "data:\(mimeType);base64,\(data.base64EncodedString())" }

    /// Per message, matching Anthropic's cap on inline images.
    static let limit = 5
    static let maxPDFBytes = 24 * 1024 * 1024

    /// Images are re-encoded as JPEG no larger than providers read anyway, so
    /// a 48 MP photo doesn't upload 15 MB for no gain.
    static func image(_ data: Data, name: String) throws -> AssistantAttachment {
        guard let jpeg = downscaledJPEG(data, maxPixel: 1568, quality: 0.82) else {
            throw AssistantAttachmentError.unreadable(name)
        }
        return AssistantAttachment(
            id: UUID(), kind: .image, name: name, data: jpeg, mimeType: "image/jpeg",
            thumbnail: downscaledJPEG(data, maxPixel: 160, quality: 0.7)
        )
    }

    static let maxAudioBytes = 20 * 1024 * 1024

    /// The `format` audio inputs name: providers take mp3 and wav only.
    var audioFormat: String { mimeType == "audio/mpeg" ? "mp3" : "wav" }

    /// Card audio, as mp3 kept as-is or anything AVFoundation decodes
    /// (m4a, aac, aiff, caf, a video's sound track) re-encoded as WAV.
    /// Ogg/Opus has no system decoder and is refused.
    static func audio(at url: URL, name: String) throws -> AssistantAttachment {
        let ext = url.pathExtension.lowercased()
        if ext == "mp3" || ext == "wav" {
            let data = try Data(contentsOf: url)
            guard data.count <= maxAudioBytes else { throw AssistantAttachmentError.tooLarge(name) }
            return AssistantAttachment(
                id: UUID(), kind: .audio, name: name, data: data,
                mimeType: ext == "mp3" ? "audio/mpeg" : "audio/wav", thumbnail: nil
            )
        }
        let data = try wavData(from: url, name: name)
        guard data.count <= maxAudioBytes else { throw AssistantAttachmentError.tooLarge(name) }
        return AssistantAttachment(id: UUID(), kind: .audio, name: name, data: data, mimeType: "audio/wav", thumbnail: nil)
    }

    /// 16 kHz mono 16-bit PCM: plenty for speech, small enough to send.
    private static func wavData(from url: URL, name: String) throws -> Data {
        guard let input = try? AVAudioFile(forReading: url) else { throw AssistantAttachmentError.unreadable(name) }
        let outputURL = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: outputURL) }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: input.processingFormat, to: target)
        else { throw AssistantAttachmentError.unreadable(name) }
        // Scoped so the writer is released — and the file closed — before
        // it is read back.
        do {
        let output = try AVAudioFile(forWriting: outputURL, settings: target.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        let chunk: AVAudioFrameCount = 8192
        while true {
            guard let source = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: chunk) else { break }
            try input.read(into: source, frameCount: chunk)
            if source.frameLength == 0 { break }
            let ratio = target.sampleRate / input.processingFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(source.frameLength) * ratio) + 32
            guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { break }
            var fed = false
            var error: NSError?
            converter.convert(to: converted, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return source
            }
            if let error { throw error }
            if converted.frameLength > 0 { try output.write(from: converted) }
        }
        }
        return try Data(contentsOf: outputURL)
    }

    static func pdf(_ data: Data, name: String) throws -> AssistantAttachment {
        guard data.count <= maxPDFBytes else { throw AssistantAttachmentError.tooLarge(name) }
        guard data.starts(with: Data("%PDF".utf8)) else { throw AssistantAttachmentError.unreadable(name) }
        return AssistantAttachment(id: UUID(), kind: .pdf, name: name, data: data, mimeType: "application/pdf", thumbnail: nil)
    }

    /// From a file the user picked: PDFs as documents, anything else that
    /// decodes as an image as a photo.
    static func file(at url: URL) throws -> AssistantAttachment {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let name = url.lastPathComponent
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true { return try pdf(data, name: name) }
        return try image(data, name: name)
    }

    private static func downscaledJPEG(_ data: Data, maxPixel: Int, quality: Double) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

enum AssistantAttachmentError: LocalizedError {
    case unreadable(String)
    case tooLarge(String)
    case limit

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): L10n.text("\(name) couldn't be read as a photo or PDF.")
        case .tooLarge(let name): L10n.text("\(name) is larger than 24 MB.")
        case .limit: L10n.text("You can attach up to \(AssistantAttachment.limit) files per message.")
        }
    }
}
