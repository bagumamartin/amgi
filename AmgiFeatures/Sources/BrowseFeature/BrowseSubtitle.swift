import Foundation
import AnkiKit

func composeNoteSubtitle(notetypeName: String?, tags: String) -> String? {
    let visibleTags = tags
        .split(whereSeparator: { $0.isWhitespace })
        .map(String.init)
        .filter { $0.caseInsensitiveCompare("marked") != .orderedSame }
        .map(displayTagName)
    let parts = [notetypeName].compactMap { name in
        guard let name, !name.isEmpty else { return nil }
        return name
    } + visibleTags
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

func displayTagName(_ tag: String) -> String {
    let leaf = tag.components(separatedBy: "::").last ?? tag
    return leaf.replacingOccurrences(of: "-", with: " ")
}

/// Block-level tags: their boundaries must survive HTML→plain-text
/// conversion. Each match becomes a line break, which the joiner below
/// renders as the " · " separator — dropping these tags instead glued
/// adjacent blocks together ("Lanatoside BClass/group: …").
private let htmlBlockBoundaryPattern =
    "</?(?:br|div|p|li|ul|ol|tr|td|th|h[1-6]|blockquote|pre|hr|table|section|article|header|footer|figure)\\b[^>]*>"

/// One HTML fragment as single-line plain text: block boundaries become
/// " · ", inline tags are removed, whitespace runs collapse.
func plainTextFromHTMLFragment(_ html: String) -> String {
    let withBreaks = html.replacingOccurrences(
        of: htmlBlockBoundaryPattern,
        with: "\n",
        options: [.regularExpression, .caseInsensitive]
    )
    // Tags and Anki's `[sound:…]` references carry no readable text.
    let withoutTags = withBreaks.replacingOccurrences(
        of: "<[^>]+>|\\[sound:[^\\]]*\\]", with: "", options: .regularExpression)
    return decodingCommonHTMLEntities(withoutTags)
        .split(whereSeparator: \.isNewline)
        .map {
            $0.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        .filter { !$0.isEmpty }
        .joined(separator: " · ")
}

/// The entities field editors actually emit; anything rarer stays as typed.
private func decodingCommonHTMLEntities(_ text: String) -> String {
    guard text.contains("&") else { return text }
    return text
        .replacingOccurrences(of: "&nbsp;", with: " ")
        .replacingOccurrences(of: "&lt;", with: "<")
        .replacingOccurrences(of: "&gt;", with: ">")
        .replacingOccurrences(of: "&quot;", with: "\"")
        .replacingOccurrences(of: "&#39;", with: "'")
        .replacingOccurrences(of: "&amp;", with: "&")
}

func browsePlainTextTitle(for note: NoteRecord, fallback: String? = nil) -> String {
    let candidates = [note.sfld] + note.flds.components(separatedBy: "\u{1f}")
    for candidate in candidates {
        let clean = plainTextFromHTMLFragment(candidate)
        if !clean.isEmpty { return clean }
    }
    if note.flds.contains("<img") { return "Image note" }
    if note.flds.contains("[sound:") { return "Audio note" }
    return fallback ?? "Untitled note"
}
