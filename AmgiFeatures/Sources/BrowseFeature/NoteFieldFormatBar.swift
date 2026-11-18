import SwiftUI
import AmgiTheme
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum NoteFieldToolbarMetrics {
    /// Taller than the capsule so the glass reads as floating (FUTO Notes).
    static let barHeight: CGFloat = 56
    static let capsuleHeight: CGFloat = 40
    static let buttonHeight: CGFloat = 36
    #if os(macOS)
    static let buttonWidth: CGFloat = 36
    static let iconSize: CGFloat = 17
    static let separatorPad: CGFloat = 4
    static let contentPad: CGFloat = 10
    #else
    // Sized so the most-used groups (undo/redo, inline styles incl.
    // sup/sub, lists) show on an iPhone 15 Pro Max (430pt) before the
    // strip has to scroll.
    static let buttonWidth: CGFloat = 27
    static let iconSize: CGFloat = 14
    static let separatorPad: CGFloat = 2
    static let contentPad: CGFloat = 4
    #endif
    static let capsuleGap: CGFloat = 6
    static let separatorHeight: CGFloat = 20
    static let statusWidth: CGFloat = 76
    // Ribbon (macOS always; iPad while a hardware keyboard is connected):
    // two rows of controls per labelled group, no horizontal scrolling.
    static let ribbonButtonWidth: CGFloat = 34
    static let ribbonButtonHeight: CGFloat = 26
    static let ribbonItemGap: CGFloat = 2
    static let ribbonRowGap: CGFloat = 2
    static let ribbonGroupPad: CGFloat = 6
    static let ribbonDividerPad: CGFloat = 3
    static let ribbonPadH: CGFloat = 8
    static let ribbonPadV: CGFloat = 4
    static let ribbonCaptionHeight: CGFloat = 13
    static let ribbonCollapsedWidth: CGFloat = 44
    /// List buttons carry their style menu as a caret beside the glyph.
    static let caretWidth: CGFloat = 12
    static let ribbonHeight: CGFloat =
        ribbonButtonHeight * 2 + ribbonRowGap + ribbonCaptionHeight + ribbonPadV * 2
}

/// One toolbar control, shared by the scrolling strip and the ribbon's
/// groups — same actions, labels, and selected/enabled state either way.
private struct BarItem: Identifiable {
    let id: String
    let kind: Kind

    enum Kind {
        /// `toggles`: an on/off style (bold, `</>`), shown with a checkmark
        /// when it lands in a collapsed group's menu.
        case action(icon: String, action: NoteFieldFormatAction, enabled: Bool, selected: Bool, toggles: Bool, label: String)
        /// Main tap toggles the default list kind; the chevron opens the
        /// variant menu (Disc/Circle/Square, 1,2,3 / a,b,c / …).
        case listToggle(icon: String, defaultKind: NoteFieldHTML.ListKind, styleTitle: String, variants: [(NoteFieldHTML.ListKind, String)], selected: Bool, label: String)
        case menu(icon: String, enabled: Bool, selected: Bool, label: String, entries: [BarEntry])
        case toggle(icon: String, isOn: Bool, label: String, onToggle: () -> Void)
        case status(text: String)
        case separator
    }
}

/// A row inside a toolbar item's `Menu`. Exclusive settings (alignment,
/// colours, list style, image size) are `choice` pickers so the current
/// value carries the system checkmark; on/off styles are `toggle`s.
private enum BarEntry: Identifiable {
    case action(id: String, label: String, icon: String?, detail: String? = nil, action: NoteFieldFormatAction)
    case toggle(id: String, label: String, icon: String?, isOn: Bool, onToggle: () -> Void)
    case choice(id: String, title: String?, options: [BarChoice], selected: String?, choose: (String) -> Void)
    case section(id: String, title: String?, entries: [BarEntry])
    case submenu(id: String, label: String, icon: String?, entries: [BarEntry])
    /// A read-only status line (cursor line/col) in a collapsed group's menu.
    case status(id: String, text: String)

    var id: String {
        switch self {
        case .action(let id, _, _, _, _): id
        case .toggle(let id, _, _, _, _): id
        case .choice(let id, _, _, _, _): id
        case .section(let id, _, _): id
        case .submenu(let id, _, _, _): id
        case .status(let id, _): id
        }
    }
}

/// One option of a `BarEntry.choice`: an SF Symbol, a colour swatch, or text.
private struct BarChoice: Identifiable {
    let id: String
    let label: String
    var icon: String?
    var swatchHex: String?
}

struct NoteFieldFormatBar: View {
    var showsDismiss: Bool = true
    var chrome: NoteFieldChromeState = .init()
    var paletteOverride: Palette? = nil
    var perform: (NoteFieldFormatAction) -> Void
    /// HTML-source auto-close state (session-backed by the host chrome).
    var autoCloseEnabled = true
    var onToggleAutoClose: (() -> Void)?

    @Environment(\.palette) private var environmentPalette
    @Environment(\.noteFieldEditingSession) private var session
    private var palette: Palette { paletteOverride ?? environmentPalette }

    private var buttonWidth: CGFloat { NoteFieldToolbarMetrics.buttonWidth }

    /// Word-style ribbon on macOS always, and on iPad while a hardware
    /// keyboard is connected; everywhere else keeps the scrolling strip.
    private var usesRibbon: Bool {
        #if os(macOS)
        true
        #else
        session?.hasHardwareKeyboard == true && UIDevice.current.userInterfaceIdiom == .pad
        #endif
    }

    /// Only iPhone gets the bar's own hide-keyboard circle: the iPad software
    /// keyboard has a dismiss key, and with a hardware keyboard there is no
    /// on-screen keyboard to hide.
    private var showsDismissButton: Bool {
        #if os(iOS)
        showsDismiss && UIDevice.current.userInterfaceIdiom == .phone
        #else
        showsDismiss
        #endif
    }

    var body: some View {
        HStack(spacing: NoteFieldToolbarMetrics.capsuleGap) {
            if usesRibbon {
                ribbon
            } else {
                strip
            }
            if showsDismissButton {
                dismissButton
            }
        }
        .padding(.horizontal, NoteFieldToolbarMetrics.capsuleGap)
    }

    /// Hide-keyboard sits in its own glass circle beside the bar, never
    /// inside the scrolling strip, so it's always one tap away.
    private var dismissButton: some View {
        Button {
            perform(.dismiss)
        } label: {
            Image(systemName: "keyboard.chevron.compact.down")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(palette.textSecondary)
                .frame(
                    width: NoteFieldToolbarMetrics.capsuleHeight,
                    height: NoteFieldToolbarMetrics.capsuleHeight
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Hide keyboard")
        .clipShape(.circle)
        .amgiMaterial(.regular, in: Circle(), interactive: true)
    }

    /// The single-row scrolling capsule (iPhone; iPad without a hardware
    /// keyboard; the text view's input accessory).
    private var strip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(barItems) { item in
                    itemView(
                        item,
                        controlWidth: buttonWidth,
                        controlHeight: NoteFieldToolbarMetrics.buttonHeight
                    )
                }
            }
            .padding(.horizontal, NoteFieldToolbarMetrics.contentPad)
        }
        .frame(height: NoteFieldToolbarMetrics.capsuleHeight)
        .clipShape(.capsule)
        .amgiMaterial(.regular, in: Capsule(), interactive: true)
        .frame(height: NoteFieldToolbarMetrics.barHeight)
    }

    // MARK: - Item model

    private func act(
        _ key: String,
        _ icon: String,
        _ action: NoteFieldFormatAction,
        enabled: Bool = true,
        selected: Bool = false,
        toggles: Bool = false,
        label: String
    ) -> BarItem {
        BarItem(id: key, kind: .action(
            icon: icon, action: action, enabled: enabled, selected: selected, toggles: toggles, label: label
        ))
    }

    private func sep(_ key: String) -> BarItem {
        BarItem(id: key, kind: .separator)
    }

    // One builder per control, shared by the scrolling strip and the ribbon
    // groups so both render the exact same items (actions, labels, state).
    private var undoItem: BarItem { act("undo", "arrow.uturn.backward", .undo, enabled: chrome.canUndo, label: "Undo") }
    private var redoItem: BarItem { act("redo", "arrow.uturn.forward", .redo, enabled: chrome.canRedo, label: "Redo") }
    private var boldItem: BarItem { act("bold", "bold", .bold, selected: chrome.style.bold, toggles: true, label: "Bold") }
    private var italicItem: BarItem { act("italic", "italic", .italic, selected: chrome.style.italic, toggles: true, label: "Italic") }
    private var underlineItem: BarItem { act("underline", "underline", .underline, selected: chrome.style.underline, toggles: true, label: "Underline") }
    private var strikeItem: BarItem { act("strike", "strikethrough", .strike, selected: chrome.style.strike, toggles: true, label: "Strikethrough") }
    private var superscriptItem: BarItem { act("superscript", "textformat.superscript", .superscript, selected: chrome.style.superscript, toggles: true, label: "Superscript") }
    private var subscriptItem: BarItem { act("subscript", "textformat.subscript", .subscript, selected: chrome.style.subscript, toggles: true, label: "Subscript") }
    private var clearItem: BarItem { act("clear", "eraser", .clear, label: "Clear formatting") }
    private var indentItem: BarItem { act("indent", "increase.indent", .indent, enabled: !chrome.isHTMLSource, label: "Increase indent") }
    private var outdentItem: BarItem { act("outdent", "decrease.indent", .outdent, enabled: chrome.indent > 0 && !chrome.isHTMLSource, label: "Decrease indent") }
    private var photoItem: BarItem { act("photo", "photo.on.rectangle.angled", .photoLibrary, label: "Choose from library") }
    private var attachItem: BarItem { act("attach", "paperclip", .attach, label: "Attach file") }
    private var micItem: BarItem { act("mic", "mic", .recordAudio, label: "Record audio") }
    private var sourceItem: BarItem { act("source", "chevron.left.forwardslash.chevron.right", .toggleHTMLSource, selected: chrome.isHTMLSource, toggles: true, label: "HTML source") }

    private var bulletItem: BarItem {
        BarItem(id: "bullet", kind: .listToggle(
            icon: "list.bullet",
            defaultKind: .bullet,
            styleTitle: "Bullet Style",
            variants: [(.bullet, "Disc"), (.circle, "Circle"), (.square, "Square")],
            selected: chrome.listKind.isBullet,
            label: "Bulleted list"
        ))
    }

    private var numberedItem: BarItem {
        BarItem(id: "numbered", kind: .listToggle(
            icon: "list.number",
            defaultKind: .numbered,
            styleTitle: "Numbering",
            variants: [
                (.numbered, "1, 2, 3"), (.lowerAlpha, "a, b, c"), (.upperAlpha, "A, B, C"),
                (.lowerRoman, "i, ii, iii"), (.upperRoman, "I, II, III"),
            ],
            selected: chrome.listKind.isNumbered,
            label: "Numbered list"
        ))
    }

    private var clozeItems: [BarItem] {
        [
            act("cloze", "rectangle.dashed", .cloze, label: "Cloze"),
            act("clozeSame", "plus.rectangle.on.rectangle", .clozeSame, label: "Cloze same number"),
        ]
    }

    private var alignItem: BarItem {
        let options = [
            BarChoice(id: "left", label: "Left", icon: "text.alignleft"),
            BarChoice(id: "center", label: "Center", icon: "text.aligncenter"),
            BarChoice(id: "right", label: "Right", icon: "text.alignright"),
        ]
        let current: String = switch chrome.alignment {
        case .center: "center"
        case .right: "right"
        case .left, .unspecified: "left"
        }
        return BarItem(id: "align", kind: .menu(
            icon: options.first { $0.id == current }?.icon ?? "text.alignleft",
            enabled: !chrome.isHTMLSource, selected: false, label: "Alignment",
            entries: [
                .choice(id: "align-choice", title: "Alignment", options: options, selected: current) { id in
                    switch id {
                    case "center": perform(.align(.center))
                    case "right": perform(.align(.right))
                    default: perform(.align(.left))
                    }
                },
            ]
        ))
    }

    private var textColorItem: BarItem {
        BarItem(id: "textColor", kind: .menu(
            icon: "paintpalette", enabled: true, selected: chrome.style.textColorHex != nil, label: "Text color",
            entries: [colorChoice(isHighlight: false)]
        ))
    }

    private var highlightItem: BarItem {
        BarItem(id: "highlight", kind: .menu(
            icon: "highlighter", enabled: true, selected: chrome.style.highlightHex != nil, label: "Highlight",
            entries: [colorChoice(isHighlight: true)]
        ))
    }

    private var mathItem: BarItem {
        BarItem(id: "math", kind: .menu(
            icon: "function", enabled: true, selected: false, label: "Math",
            entries: [
                .section(id: "math-jax", title: "MathJax", entries: [
                    .action(id: "math-inline", label: "Inline", icon: "function", detail: "\\( … \\)", action: .math),
                    .action(id: "math-block", label: "Display", icon: "text.justify", detail: "\\[ … \\]", action: .mathBlock),
                ]),
                .section(id: "math-latex", title: "LaTeX", entries: [
                    .action(id: "math-ce", label: "Chemistry", icon: "atom", detail: "\\ce{ … }", action: .mathLatex(environment: "ce")),
                    .action(id: "math-eq", label: "Equation", icon: "equal", detail: "equation environment", action: .mathLatex(environment: "equation")),
                ]),
            ]
        ))
    }

    private var cameraItem: BarItem {
        #if os(macOS)
        return act("camera", "photo.badge.plus", .camera, label: "Choose image")
        #else
        return act("camera", "camera", .camera, label: "Take photo")
        #endif
    }

    private var imageSizeItem: BarItem {
        let sizes = [("320", "Small"), ("640", "Medium"), ("960", "Large")]
        let current = chrome.selectedImage.map { $0.widthAttr ?? "original" }
        return BarItem(id: "imageSize", kind: .menu(
            icon: "photo.artframe",
            enabled: chrome.selectedImage != nil && !chrome.isHTMLSource,
            selected: chrome.selectedImage != nil,
            label: imageSizeLabel,
            entries: [
                .choice(
                    id: "img-choice",
                    title: "Image Width",
                    options: sizes.map { BarChoice(id: $0.0, label: "\($0.1) · \($0.0) px") }
                        + [BarChoice(id: "original", label: "Original Size")],
                    selected: current
                ) { id in perform(.imageSize(id == "original" ? nil : id)) },
            ]
        ))
    }

    private var autocloseItem: BarItem {
        BarItem(id: "autoclose", kind: .toggle(
            icon: autoCloseEnabled
                ? "chevron.left.forwardslash.chevron.right.circle.fill"
                : "chevron.left.forwardslash.chevron.right.circle",
            isOn: autoCloseEnabled,
            label: "Automatic closing tags, currently \(autoCloseEnabled ? "on" : "off")",
            onToggle: { onToggleAutoClose?() }
        ))
    }

    private var cursorItem: BarItem {
        BarItem(id: "cursor", kind: .status(text: cursorText))
    }

    /// The scrolling strip (unchanged layout): one row, swipe for the rest.
    private var barItems: [BarItem] {
        var items: [BarItem] = [
            undoItem, redoItem, sep("sep-undo"),
            boldItem, italicItem, underlineItem, strikeItem, superscriptItem, subscriptItem,
            sep("sep-inline"),
            bulletItem, numberedItem,
        ]
        if chrome.showsCloze {
            items += clozeItems
        }
        items += [
            sep("sep-lists"),
            indentItem, outdentItem, alignItem,
            sep("sep-block"),
            textColorItem, highlightItem, clearItem, mathItem,
            sep("sep-media"),
            cameraItem,
            photoItem, attachItem, micItem, imageSizeItem, sourceItem,
        ]
        if chrome.isHTMLSource {
            items += [sep("sep-source"), autocloseItem, cursorItem]
        }
        return items
    }

    private var cursorText: String {
        if let line = chrome.sourceCursorLine, let col = chrome.sourceCursorColumn {
            return "Ln \(line), Col \(col)"
        }
        return ""
    }

    // MARK: - Ribbon groups

    /// A labelled cluster of controls in the ribbon (Word Home-tab style).
    private struct RibbonGroup: Identifiable {
        let id: String
        let caption: String
        /// Icon on the collapsed dropdown button when the group doesn't fit.
        let icon: String
        /// Always two row slots so every group's caption sits on one baseline.
        let rows: [[BarItem]]

        init(id: String, caption: String, icon: String, rows: [[BarItem]]) {
            self.id = id
            self.caption = caption
            self.icon = icon
            self.rows = rows + Array(repeating: [], count: max(0, 2 - rows.count))
        }
    }

    /// Right-most / least-used groups collapse first when the ribbon is
    /// narrower than the sum of the full group widths.
    private let ribbonCollapseOrder = ["insert", "source", "paragraph", "font", "history"]

    private var ribbonGroups: [RibbonGroup] {
        var insertTop: [BarItem] = []
        if chrome.showsCloze {
            insertTop += clozeItems
        }
        insertTop.append(mathItem)
        if chrome.selectedImage != nil {
            insertTop.append(imageSizeItem)
        }
        var sourceTop: [BarItem] = [sourceItem]
        if chrome.isHTMLSource {
            sourceTop.append(autocloseItem)
        }
        return [
            RibbonGroup(
                id: "history", caption: "History", icon: "arrow.uturn.backward",
                rows: [[undoItem], [redoItem]]
            ),
            RibbonGroup(
                id: "font", caption: "Font", icon: "textformat",
                rows: [
                    [boldItem, italicItem, underlineItem, strikeItem],
                    [superscriptItem, subscriptItem, textColorItem, highlightItem, clearItem],
                ]
            ),
            RibbonGroup(
                id: "paragraph", caption: "Paragraph", icon: "text.alignleft",
                rows: [
                    [bulletItem, numberedItem],
                    [outdentItem, indentItem, alignItem],
                ]
            ),
            RibbonGroup(
                id: "insert", caption: "Insert", icon: "plus",
                rows: [insertTop, [cameraItem, photoItem, micItem, attachItem]]
            ),
            RibbonGroup(
                id: "source", caption: "Source",
                icon: "chevron.left.forwardslash.chevron.right",
                rows: [sourceTop, chrome.isHTMLSource ? [cursorItem] : []]
            ),
        ]
    }

    // MARK: - Ribbon

    /// Two rows of grouped controls, Word Home-tab style, spanning the full
    /// width of its container: groups keep their natural size and the spare
    /// width is shared out around the dividers. When the width is too small
    /// for a group laid out in full, that group collapses into a single
    /// dropdown `Menu` (right-most first) — never clipped, never scrolled.
    private var ribbon: some View {
        GeometryReader { geometry in
            let groups = ribbonGroups
            let collapsed = collapsedGroups(
                for: groups,
                availableWidth: geometry.size.width - 2 * NoteFieldToolbarMetrics.ribbonPadH
            )
            HStack(spacing: 0) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    if index > 0 {
                        Spacer(minLength: NoteFieldToolbarMetrics.ribbonDividerPad)
                        Rectangle()
                            .fill(palette.separator)
                            .frame(
                                width: 1,
                                height: NoteFieldToolbarMetrics.ribbonHeight
                                    - 2 * NoteFieldToolbarMetrics.ribbonPadV
                            )
                        Spacer(minLength: NoteFieldToolbarMetrics.ribbonDividerPad)
                    }
                    ribbonGroupView(group, collapsed: collapsed.contains(group.id))
                }
            }
            .padding(.horizontal, NoteFieldToolbarMetrics.ribbonPadH)
            .padding(.vertical, NoteFieldToolbarMetrics.ribbonPadV)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .frame(height: NoteFieldToolbarMetrics.ribbonHeight)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .amgiMaterial(
            .regular,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous),
            interactive: true
        )
    }

    private func ribbonGroupView(_ group: RibbonGroup, collapsed: Bool) -> some View {
        VStack(alignment: .leading, spacing: NoteFieldToolbarMetrics.ribbonRowGap) {
            if collapsed {
                Menu {
                    ForEach(menuEntries(for: group)) { entry in
                        entryView(entry)
                    }
                } label: {
                    VStack(spacing: 1) {
                        Image(systemName: group.icon)
                            .font(.system(size: NoteFieldToolbarMetrics.iconSize, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(palette.textSecondary)
                    }
                    .frame(
                        width: NoteFieldToolbarMetrics.ribbonCollapsedWidth,
                        height: 2 * NoteFieldToolbarMetrics.ribbonButtonHeight
                            + NoteFieldToolbarMetrics.ribbonRowGap
                    )
                    .contentShape(Rectangle())
                }
                .plainMenu()
                .accessibilityLabel("\(group.caption) menu")
            } else {
                ForEach(Array(group.rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: NoteFieldToolbarMetrics.ribbonItemGap) {
                        ForEach(row) { item in
                            itemView(
                                item,
                                controlWidth: NoteFieldToolbarMetrics.ribbonButtonWidth,
                                controlHeight: NoteFieldToolbarMetrics.ribbonButtonHeight
                            )
                        }
                    }
                    .frame(height: NoteFieldToolbarMetrics.ribbonButtonHeight)
                }
            }
            Text(group.caption)
                .font(.caption2)
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, NoteFieldToolbarMetrics.ribbonGroupPad)
    }

    /// The collapsed group's `Menu` lists the same commands as its full
    /// layout, one section per ribbon row, each with its icon and state.
    private func menuEntries(for group: RibbonGroup) -> [BarEntry] {
        group.rows.enumerated().compactMap { index, row in
            let entries = row.compactMap(menuEntry(for:))
            return entries.isEmpty ? nil : .section(id: "\(group.id)-\(index)", title: nil, entries: entries)
        }
    }

    private func menuEntry(for item: BarItem) -> BarEntry? {
        switch item.kind {
        case .action(let icon, let action, let enabled, let selected, let toggles, let label):
            guard enabled else { return nil }
            if toggles {
                return .toggle(id: item.id, label: label, icon: icon, isOn: selected) { perform(action) }
            }
            return .action(id: item.id, label: label, icon: icon, action: action)
        case .listToggle(let icon, _, _, _, _, let label):
            return .submenu(id: item.id, label: label, icon: icon, entries: listEntries(for: item))
        case .menu(let icon, let enabled, _, let label, let entries):
            return enabled ? .submenu(id: item.id, label: label, icon: icon, entries: entries) : nil
        case .toggle(let icon, let isOn, let label, let onToggle):
            return .toggle(id: item.id, label: label, icon: icon, isOn: isOn, onToggle: onToggle)
        case .status(let text):
            return text.isEmpty ? nil : .status(id: item.id, text: text)
        case .separator:
            return nil
        }
    }

    /// A list button's menu: its style picker, with the current style
    /// checked while that kind of list is active, then "Remove list".
    private func listEntries(for item: BarItem) -> [BarEntry] {
        guard case .listToggle(_, _, let styleTitle, let variants, let selected, _) = item.kind else { return [] }
        var entries: [BarEntry] = [
            .choice(
                id: "\(item.id)-style",
                title: styleTitle,
                options: variants.map { BarChoice(id: "\($0.0.rawValue)", label: $0.1) },
                selected: selected ? "\(chrome.listKind.rawValue)" : nil
            ) { id in
                if let raw = Int(id), let kind = NoteFieldHTML.ListKind(rawValue: raw) { perform(.list(kind)) }
            },
        ]
        if selected {
            entries.append(.action(id: "\(item.id)-remove", label: "Remove List", icon: "xmark", action: .list(chrome.listKind)))
        }
        return entries
    }

    // MARK: - Ribbon width measurement

    /// Groups that must collapse so the ribbon fits `availableWidth`,
    /// right-most / least-used first (Insert, Source, Paragraph, …).
    private func collapsedGroups(for groups: [RibbonGroup], availableWidth: CGFloat) -> Set<String> {
        var collapsed: Set<String> = []
        var total = ribbonContentWidth(groups, collapsed: collapsed)
        for id in ribbonCollapseOrder where groups.contains(where: { $0.id == id }) {
            if total <= availableWidth { break }
            collapsed.insert(id)
            total = ribbonContentWidth(groups, collapsed: collapsed)
        }
        return collapsed
    }

    private func ribbonItemWidth(_ item: BarItem) -> CGFloat {
        switch item.kind {
        case .separator:
            return 1 + 2 * NoteFieldToolbarMetrics.separatorPad
        case .status:
            return NoteFieldToolbarMetrics.statusWidth
        case .listToggle, .menu:
            return NoteFieldToolbarMetrics.ribbonButtonWidth + NoteFieldToolbarMetrics.caretWidth
        default:
            return NoteFieldToolbarMetrics.ribbonButtonWidth
        }
    }

    /// Measured caption width (caption2) so a wide caption like "Paragraph"
    /// still gets its full group width in the collapse budget.
    private func ribbonCaptionWidth(_ caption: String) -> CGFloat {
        #if canImport(UIKit)
        let font = UIFont.preferredFont(forTextStyle: .caption2)
        #else
        let font = NSFont.systemFont(ofSize: 11)
        #endif
        return ceil((caption as NSString).size(withAttributes: [.font: font]).width) + 4
    }

    private func ribbonGroupWidth(_ group: RibbonGroup, collapsed: Bool) -> CGFloat {
        let content: CGFloat
        if collapsed {
            content = NoteFieldToolbarMetrics.ribbonCollapsedWidth
        } else {
            content = group.rows.map { row in
                row.reduce(0) { $0 + ribbonItemWidth($1) }
                    + CGFloat(max(0, row.count - 1)) * NoteFieldToolbarMetrics.ribbonItemGap
            }.max() ?? 0
        }
        return max(content, ribbonCaptionWidth(group.caption))
            + 2 * NoteFieldToolbarMetrics.ribbonGroupPad
    }

    private func ribbonContentWidth(_ groups: [RibbonGroup], collapsed: Set<String>) -> CGFloat {
        groups.reduce(0) { $0 + ribbonGroupWidth($1, collapsed: collapsed.contains($1.id)) }
            + CGFloat(max(0, groups.count - 1)) * (1 + 2 * NoteFieldToolbarMetrics.ribbonDividerPad)
    }

    // MARK: - Rendering

    private func itemView(_ item: BarItem, controlWidth: CGFloat, controlHeight: CGFloat) -> some View {
        Group {
            switch item.kind {
            case .separator:
                separator
            case .action(let icon, let action, let enabled, let selected, _, let label):
                iconButton(icon, action: action, enabled: enabled, selected: selected, label: label, width: controlWidth, height: controlHeight)
            case .listToggle(let icon, let defaultKind, _, _, let selected, let label):
                listToggleButton(item, icon: icon, defaultKind: defaultKind, selected: selected, label: label, width: controlWidth, height: controlHeight)
            case .menu(let icon, let enabled, let selected, let label, let entries):
                menuButton(icon: icon, enabled: enabled, selected: selected, label: label, entries: entries, width: controlWidth, height: controlHeight)
            case .toggle(let icon, let isOn, let label, let onToggle):
                toggleButton(icon: icon, isOn: isOn, label: label, onToggle: onToggle, width: controlWidth, height: controlHeight)
            case .status(let text):
                Text(text)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(palette.textSecondary)
                    .monospacedDigit()
                    .frame(width: NoteFieldToolbarMetrics.statusWidth, height: controlHeight)
                    .accessibilityLabel(text)
            }
        }
    }

    private var separator: some View {
        Rectangle()
            .fill(palette.separator)
            .frame(width: 1, height: NoteFieldToolbarMetrics.separatorHeight)
            .padding(.horizontal, NoteFieldToolbarMetrics.separatorPad)
    }

    private func glyph(_ systemName: String, selected: Bool) -> some View {
        Image(systemName: systemName)
            .font(.system(size: NoteFieldToolbarMetrics.iconSize, weight: .medium))
            .foregroundStyle(selected ? palette.accent : palette.textPrimary)
            .background {
                if selected {
                    Capsule().fill(palette.accent.opacity(0.16))
                }
            }
    }

    private func iconButton(
        _ systemName: String,
        action: NoteFieldFormatAction,
        enabled: Bool = true,
        selected: Bool = false,
        label: String,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        Button {
            perform(action)
        } label: {
            glyph(systemName, selected: selected)
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Main button toggles the default list kind; the chevron at the
    /// trailing edge opens the variant menu (same split for numbered).
    private func listToggleButton(
        _ item: BarItem,
        icon: String,
        defaultKind: NoteFieldHTML.ListKind,
        selected: Bool,
        label: String,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        HStack(spacing: 0) {
            Button {
                perform(.list(defaultKind))
            } label: {
                glyph(icon, selected: selected)
                    .frame(width: width, height: height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityAddTraits(selected ? .isSelected : [])
            Menu {
                ForEach(listEntries(for: item)) { entry in
                    entryView(entry)
                }
            } label: {
                caret
                    .frame(width: NoteFieldToolbarMetrics.caretWidth, height: height)
                    .contentShape(Rectangle())
            }
            .plainMenu()
            .accessibilityLabel("\(label) options")
        }
    }

    /// The small disclosure mark on menu-backed controls.
    private var caret: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 7, weight: .bold))
            .foregroundStyle(palette.textSecondary)
    }

    private func menuButton(
        icon: String,
        enabled: Bool,
        selected: Bool,
        label: String,
        entries: [BarEntry],
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        Menu {
            ForEach(entries) { entry in
                entryView(entry)
            }
        } label: {
            // Caret beside the glyph, centred on it — the same placement
            // as the list buttons' style menus.
            HStack(spacing: 0) {
                glyph(icon, selected: selected)
                    .frame(width: width, height: height)
                caret
                    .frame(width: NoteFieldToolbarMetrics.caretWidth, height: height)
            }
            .contentShape(Rectangle())
        }
        .plainMenu()
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func toggleButton(
        icon: String,
        isOn: Bool,
        label: String,
        onToggle: @escaping () -> Void,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        Button {
            onToggle()
        } label: {
            glyph(icon, selected: isOn)
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// AnyView because submenus and sections recurse into this function.
    private func entryView(_ entry: BarEntry) -> AnyView {
        switch entry {
        case .action(_, let label, let icon, let detail, let action):
            return AnyView(Button {
                perform(action)
            } label: {
                entryLabel(label, icon: icon)
                if let detail {
                    Text(detail)
                }
            })
        case .toggle(_, let label, let icon, let isOn, let onToggle):
            return AnyView(Toggle(isOn: Binding(get: { isOn }, set: { _ in onToggle() })) {
                entryLabel(label, icon: icon)
            })
        case .choice(_, let title, let options, let selected, let choose):
            return AnyView(Picker(title ?? "", selection: Binding(
                get: { selected ?? "" },
                set: { choose($0) }
            )) {
                ForEach(options) { option in
                    choiceLabel(option).tag(option.id)
                }
            }
            .pickerStyle(.inline))
        case .section(_, let title, let entries):
            let rows = ForEach(entries) { entryView($0) }
            if let title {
                return AnyView(Section(title) { rows })
            }
            return AnyView(Section { rows })
        case .submenu(_, let label, let icon, let entries):
            return AnyView(Menu {
                ForEach(entries) { entryView($0) }
            } label: {
                entryLabel(label, icon: icon)
            })
        case .status(_, let text):
            return AnyView(Section(text) {})
        }
    }

    @ViewBuilder
    private func entryLabel(_ label: String, icon: String?) -> some View {
        if let icon {
            Label(label, systemImage: icon)
        } else {
            Text(label)
        }
    }

    @ViewBuilder
    private func choiceLabel(_ option: BarChoice) -> some View {
        if let hex = option.swatchHex {
            Label {
                Text(option.label)
            } icon: {
                Self.swatch(hex)
            }
        } else {
            entryLabel(option.label, icon: option.icon)
        }
    }

    /// A filled colour dot. Menus render symbol images as templates, so the
    /// swatch is drawn into a bitmap and shown with its own colour.
    private static func swatch(_ hex: String) -> Image {
        let size = CGSize(width: 14, height: 14)
        let rgb = UInt32(hex.dropFirst(), radix: 16) ?? 0
        let (r, g, b) = (
            CGFloat((rgb >> 16) & 0xFF) / 255, CGFloat((rgb >> 8) & 0xFF) / 255, CGFloat(rgb & 0xFF) / 255
        )
        #if canImport(UIKit)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            UIColor(red: r, green: g, blue: b, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)).fill()
        }
        return Image(uiImage: image).renderingMode(.original)
        #else
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(red: r, green: g, blue: b, alpha: 1).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        return Image(nsImage: image).renderingMode(.original)
        #endif
    }

    private var imageSizeLabel: String {
        if let image = chrome.selectedImage {
            if let width = image.widthAttr {
                return "Image width \(width)px — tap to resize"
            }
            return "Original image size — tap to resize"
        }
        return "Image size (tap an image first)"
    }

    /// Desktop-style text/highlight palette. "Automatic"/"None" clears
    /// back to the label colour (nil hex) so clearing never leaves a stale
    /// span behind.
    private func colorChoice(isHighlight: Bool) -> BarEntry {
        let colors: [(String, String)] = [
            ("Red", "#ff0000"),
            ("Orange", "#ffa500"),
            ("Yellow", "#ffff00"),
            ("Green", "#008000"),
            ("Blue", "#0000ff"),
            ("Purple", "#800080"),
            ("Gray", "#808080"),
            ("Black", "#000000"),
        ]
        let current = (isHighlight ? chrome.style.highlightHex : chrome.style.textColorHex)?.lowercased()
        let options = [BarChoice(id: "", label: isHighlight ? "None" : "Automatic", icon: "circle.slash")]
            + colors.map { BarChoice(id: $0.1, label: $0.0, swatchHex: $0.1) }
        return .choice(
            id: isHighlight ? "hl-choice" : "fg-choice",
            title: isHighlight ? "Highlight" : "Text Color",
            options: options,
            selected: current ?? ""
        ) { hex in
            let value = hex.isEmpty ? nil : hex
            perform(isHighlight ? .highlight(value) : .textColor(value))
        }
    }
}

#if os(iOS)

/// Keyboard accessory using `UIInputView`'s system keyboard backdrop, matching
/// FUTO Notes: floating glass capsules, no opaque plank, no home-indicator gap.
final class NoteFieldFormatAccessory: UIInputView {
    // Always the strip: a hardware keyboard (the ribbon's iPad trigger)
    // hides this accessory and shows the bar in the editor's own chrome.
    private let hosting: UIHostingController<NoteFieldFormatBar>
    private var bar: NoteFieldFormatBar

    init(perform: @escaping (NoteFieldFormatAction) -> Void) {
        bar = NoteFieldFormatBar(perform: perform)
        hosting = UIHostingController(rootView: bar)
        hosting.safeAreaRegions = []
        super.init(
            frame: CGRect(x: 0, y: 0, width: 0, height: NoteFieldToolbarMetrics.barHeight),
            inputViewStyle: .keyboard
        )
        autoresizingMask = [.flexibleWidth]
        allowsSelfSizing = true
        hosting.view.backgroundColor = .clear
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: NoteFieldToolbarMetrics.barHeight)
    }

    func update(chrome: NoteFieldChromeState, palette: Palette) {
        bar.chrome = chrome
        bar.paletteOverride = palette
        hosting.rootView = bar
    }
}

#endif

private extension View {
    /// A `Menu` drawn as its label alone: no bordered pop-up box (macOS),
    /// no system indicator — the toolbar draws its own caret.
    func plainMenu() -> some View {
        menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
    }
}
