import AmgiCardWeb
import Foundation

/// Images belonging to card chips, kept with their original message. Only
/// filenames persist; a resumed chat reloads them from the active media folder.
struct AssistantCardMedia: Equatable, Sendable {
    let sources: [String]
    let images: [AssistantAttachment]
    let warnings: [String]

    func appendingWarnings(to context: String) -> String {
        ([context] + warnings).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func sources(in contexts: [AssistantContext]) -> [String] {
        var seen = Set<String>()
        return contexts.flatMap { $0.imageSources ?? [] }.filter { seen.insert($0).inserted }
    }

    /// Keep image-only fields meaningful to text models, and retain their
    /// references for cloud models to receive the actual pixels.
    static func field(_ html: String) -> (text: String, sources: [String]) {
        let tags = try! NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: [.caseInsensitive])
        let src = try! NSRegularExpression(pattern: #"(?<![\w:-])src\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#, options: [.caseInsensitive])
        let original = html as NSString
        let text = NSMutableString(string: html)
        var sources: [String] = []
        var replacements: [(NSRange, String)] = []
        for tag in tags.matches(in: html, range: NSRange(location: 0, length: original.length)) {
            let fragment = original.substring(with: tag.range)
            let ns = fragment as NSString
            var source: String?
            if let match = src.firstMatch(in: fragment, range: NSRange(location: 0, length: ns.length)) {
                for index in 1..<match.numberOfRanges where match.range(at: index).location != NSNotFound {
                    source = CardText.plainText(ns.substring(with: match.range(at: index)))
                    break
                }
            }
            let marker: String
            if let source, !source.isEmpty, source.count <= 2048, !source.lowercased().hasPrefix("data:") {
                sources.append(source)
                marker = " [Image: \(source)] "
            } else {
                marker = " [Image: embedded or missing source; image bytes unavailable] "
            }
            replacements.append((tag.range, marker))
        }
        for (range, marker) in replacements.reversed() { text.replaceCharacters(in: range, with: marker) }
        return (CardText.plainText(text as String), sources)
    }

    /// Every media file a field refers to, by kind: `<img src>` images,
    /// `[sound:…]` audio (video files included — their sound track is what
    /// a model can take), and PDFs linked or embedded by `href`/`src`/`data`.
    static func mediaReferences(in html: String) -> [(source: String, kind: AssistantAttachment.Kind)] {
        var found: [(String, AssistantAttachment.Kind)] = []
        for source in field(html).sources {
            found.append((source, source.lowercased().hasSuffix(".pdf") ? .pdf : .image))
        }
        let sound = try! NSRegularExpression(pattern: #"\[sound:([^\]]+)\]"#)
        let ns = html as NSString
        for match in sound.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            found.append((ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces), .audio))
        }
        let linked = try! NSRegularExpression(pattern: #"(?:href|src|data)\s*=\s*["']([^"']+\.pdf)["']"#, options: [.caseInsensitive])
        for match in linked.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            found.append((ns.substring(with: match.range(at: 1)), .pdf))
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0.0).inserted }
    }

    /// The kind a bare media filename is sent as, by extension; nil for a
    /// kind no model takes (video, documents, unknown).
    static func kind(ofFilename name: String) -> AssistantAttachment.Kind? {
        switch (name as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "tif", "tiff", "heic", "avif": .image
        case "mp3", "wav", "m4a", "aac", "ogg", "oga", "opus", "flac", "caf", "aiff", "aif": .audio
        case "pdf": .pdf
        default: nil
        }
    }

    /// The local file a field's media reference names, if it is collection
    /// media (never a remote URL or a path outside the media folder).
    static func localFile(_ source: String, mediaRoot: URL?) -> URL? {
        // Fields hold names both raw ("my file.png") and URL-encoded.
        let candidates = [source, source.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)].compactMap { $0 }
        for candidate in candidates {
            guard let url = URL(string: candidate, relativeTo: CardAssetPath.mediaBaseURL)?.absoluteURL,
                  url.host?.lowercased() == "media",
                  let file = CardAssetPath.resolve(url: url, mediaRoot: mediaRoot, bundleRoot: nil) else { continue }
            return file
        }
        return nil
    }

    @concurrent static func load(sources: [String], mediaRoot: URL?, availableSlots: Int) async throws -> Self {
        var images: [AssistantAttachment] = []
        var warnings: [String] = []
        var seen = Set<URL>()
        for source in sources {
            try Task.checkCancellation()
            guard let url = URL(string: source, relativeTo: CardAssetPath.mediaBaseURL)?.absoluteURL,
                  let file = CardAssetPath.resolve(url: url, mediaRoot: mediaRoot, bundleRoot: nil),
                  url.host?.lowercased() == "media" else {
                warnings.append("Card image \(source): not attached; only local collection media can be read.")
                continue
            }
            guard seen.insert(file).inserted else { continue }
            guard images.count < max(0, availableSlots) else {
                warnings.append("Card image \(source): not attached; this message's attachment limit was reached.")
                continue
            }
            do {
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, let size = values.fileSize, size <= AssistantAttachment.maxPDFBytes else {
                    throw AssistantAttachmentError.unreadable(source)
                }
                let data = try Data(contentsOf: file)
                images.append(try AssistantAttachment.image(data, name: source))
            } catch {
                warnings.append("Card image \(source): not attached; the local image is missing or unreadable.")
            }
        }
        return Self(sources: sources, images: images, warnings: warnings)
    }
}
