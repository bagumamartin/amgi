import SwiftUI
import AmgiTheme
import AmgiUI
import AnkiClients
import Dependencies
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Note field editor: WYSIWYG attributed text over Anki HTML fragments.
/// Format actions go through `NoteFieldEditingSession` so the keyboard
/// accessory, hardware-keyboard nav bar, and Mac strip share one responder.
struct RichNoteFieldEditor: View {
    @Binding var htmlText: String
    var preservesSourceHTML = false
    var fieldIndex: Int = 0
    var focusGeneration: Int = 0

    @Environment(\.noteFieldEditingSession) private var session
    @Environment(\.palette) private var palette
    @State private var localSession = NoteFieldEditingSession()

    private var resolvedSession: NoteFieldEditingSession {
        session ?? localSession
    }

    var body: some View {
        #if os(iOS)
        NoteFieldUIKitHost(
            htmlText: $htmlText,
            preservesSourceHTML: preservesSourceHTML,
            fieldIndex: fieldIndex,
            focusGeneration: focusGeneration,
            session: resolvedSession,
            palette: palette
        )
        #else
        NoteFieldAppKitHost(
            htmlText: $htmlText,
            preservesSourceHTML: preservesSourceHTML,
            fieldIndex: fieldIndex,
            focusGeneration: focusGeneration,
            session: resolvedSession,
            palette: palette
        )
        // A grouped macOS Form never sized the NSScrollView host, which
        // left Front/Back as label-only rows.
        .frame(minHeight: NoteFieldLayout.minHeight)
        #endif
    }
}

#if os(iOS)

private struct NoteFieldUIKitHost: UIViewRepresentable {
    @Binding var htmlText: String
    var preservesSourceHTML: Bool
    var fieldIndex: Int
    var focusGeneration: Int
    var session: NoteFieldEditingSession
    var palette: Palette

    @Dependency(\.mediaClient) private var mediaClient

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(htmlText: $htmlText, session: session, fieldIndex: fieldIndex, palette: palette)
        coordinator.resolveImageURL = { [mediaClient] name in mediaClient.localURL(name) }
        return coordinator
    }

    func makeUIView(context: Context) -> NoteFieldTextView {
        let editor = NoteFieldTextView()
        editor.delegate = context.coordinator
        editor.isEditable = true
        editor.isSelectable = true
        editor.isScrollEnabled = true
        editor.backgroundColor = .clear
        editor.textContainer.lineFragmentPadding = 0
        editor.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        editor.font = NoteFieldHTML.defaultFont()
        editor.textColor = .label
        editor.adjustsFontForContentSizeCategory = true
        editor.allowsEditingTextAttributes = true
        // Suppress the system's own floating text-formatting bar (the iPad
        // EN | B I U S chrome) so only our accessory shows; dictation is a
        // keyboard feature and stays available.
        editor.textFormattingConfiguration = nil
        context.coordinator.attach(textView: editor)
        context.coordinator.gutter = editor.gutter
        context.coordinator.load(htmlText, preservesSourceHTML: preservesSourceHTML)

        let accessory = NoteFieldFormatAccessory { [weak coordinator = context.coordinator] action in
            coordinator?.session.perform(action)
        }
        editor.formatAccessory = accessory
        context.coordinator.accessory = accessory
        editor.accessoryEnabled = !session.hasHardwareKeyboard
        context.coordinator.clearAssistantItems()
        return editor
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: NoteFieldTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let gutterWidth = context.coordinator.isShowingHTMLSource ? NoteFieldTextView.gutterWidth : 0
        let fitting = uiView.sizeThatFits(CGSize(width: max(1, width - gutterWidth), height: .greatestFiniteMagnitude))
        let height = min(max(NoteFieldLayout.minHeight, fitting.height), NoteFieldLayout.maxHeight)
        uiView.isScrollEnabled = fitting.height > NoteFieldLayout.maxHeight
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ uiView: NoteFieldTextView, context: Context) {
        context.coordinator.fieldIndex = fieldIndex
        context.coordinator.session = session
        context.coordinator.palette = palette
        context.coordinator.resolveImageURL = { mediaClient.localURL($0) }
        uiView.accessoryEnabled = !session.hasHardwareKeyboard
        context.coordinator.refreshAccessory()
        uiView.setGutterVisible(context.coordinator.isShowingHTMLSource)

        let source = session.htmlSourceFields.contains(fieldIndex)
        if source != context.coordinator.isShowingHTMLSource {
            context.coordinator.commit()
            context.coordinator.isShowingHTMLSource = source
            context.coordinator.load(htmlText, preservesSourceHTML: source)
            uiView.setGutterVisible(source)
            return
        }

        if context.coordinator.lastAppliedFocusGeneration != focusGeneration {
            context.coordinator.lastAppliedFocusGeneration = focusGeneration
            if fieldIndex == 0, focusGeneration > 0 {
                DispatchQueue.main.async { uiView.becomeFirstResponder() }
            }
        }

        guard htmlText != context.coordinator.lastHTML else { return }
        context.coordinator.load(htmlText, preservesSourceHTML: context.coordinator.isShowingHTMLSource)
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate, NoteFieldFormatResponder {
        @Binding var htmlText: String
        var session: NoteFieldEditingSession
        var fieldIndex: Int
        var palette: Palette
        weak var textView: NoteFieldTextView?
        weak var gutter: UITextView?
        weak var accessory: NoteFieldFormatAccessory?
        /// Set while handling a typed `>` so the resulting change runs
        /// auto-close exactly once (programmatic inserts bypass the delegate).
        private var pendingAutoClose = false
        var lastHTML: String = ""
        var isEditing = false
        var lastAppliedFocusGeneration = 0
        var isShowingHTMLSource = false
        var resolveImageURL: (String) -> URL? = { _ in nil }
        private let baseFont = NoteFieldHTML.defaultFont()

        init(
            htmlText: Binding<String>,
            session: NoteFieldEditingSession,
            fieldIndex: Int,
            palette: Palette
        ) {
            self._htmlText = htmlText
            self.session = session
            self.fieldIndex = fieldIndex
            self.palette = palette
        }

        /// Character index of the tapped image attachment (apply target for
        /// the resize menu). Cleared on taps elsewhere.
        private var selectedImageIndex: Int?
        private var didInstallTap = false

        func attach(textView: NoteFieldTextView) {
            self.textView = textView
            guard !didInstallTap else { return }
            didInstallTap = true
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            // Must not steal the text view's own tap: that recognizer is
            // what becomes first responder and shows the caret/keyboard.
            tap.cancelsTouchesInView = false
            tap.delegate = self
            textView.addGestureRecognizer(tap)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard let textView, !isShowingHTMLSource else {
                selectedImageIndex = nil
                session.selectedImage = nil
                session.refreshChrome()
                return
            }
            // Hit-test through UITextInput, never `textView.layoutManager`:
            // touching that property drops the view to TextKit 1, which
            // stops drawing `NSTextList` bullets for the rest of its life.
            let point = recognizer.location(in: textView)
            guard let position = textView.closestPosition(to: point) else { return }
            let index = textView.offset(from: textView.beginningOfDocument, to: position)
            selectImageIfPresent(at: index, in: textView.attributedText)
        }

        private func selectImageIfPresent(at index: Int, in attributed: NSAttributedString) {
            guard let textView,
                  let info = NoteFieldHTML.imageInfo(in: attributed, at: index)
            else {
                selectedImageIndex = nil
                session.selectedImage = nil
                session.refreshChrome()
                refreshAccessory()
                return
            }
            selectedImageIndex = index
            session.selectedImage = SelectedFieldImage(
                filename: info.filename, widthAttr: info.width, heightAttr: info.height
            )
            textView.selectedRange = NSRange(location: index, length: 1)
            session.refreshChrome()
            refreshAccessory()
        }

        // MARK: - HTML source IDE

        /// Inserts the auto-close tag for a just-typed `>` when enabled.
        private func runAutoCloseIfPending() {
            guard pendingAutoClose, let textView else { return }
            pendingAutoClose = false
            let storage = textView.textStorage
            let cursor = textView.selectedRange.location
            guard cursor > 0, cursor <= storage.length,
                  (storage.string as NSString).character(at: cursor - 1) == 62 /* > */
            else { return }
            guard let close = NoteFieldHTML.autoCloseTag(
                in: storage.string as NSString, gtIndex: cursor - 1
            ) else { return }
            storage.mutableString.insert(close, at: cursor)
            textView.selectedRange = NSRange(location: cursor, length: 0)
        }

        /// Full syntax repaint without registering undo (typing stays one
        /// undoable unit; colors never pollute the undo stack).
        private func applySourceHighlight() {
            guard let textView, isShowingHTMLSource else { return }
            let selected = textView.selectedRange
            let offset = textView.contentOffset
            withUndoRegistrationDisabled(textView.undoManager) {
                NoteFieldHTML.restyle(
                    textView.textStorage,
                    as: NoteFieldHTML.highlightSource(textView.textStorage.string, font: sourceMonoFont)
                )
            }
            textView.selectedRange = NSRange(
                location: min(selected.location, textView.textStorage.length),
                length: 0
            )
            textView.contentOffset = offset
        }

        /// Highlights the open/close tag pair around the cursor (desktop
        /// matching-tags behavior). Cleared by the next full repaint.
        private func paintMatchingTags() {
            guard let textView, isShowingHTMLSource else { return }
            let cursor = textView.selectedRange.location
            guard let pair = NoteFieldHTML.matchingTagPair(
                in: textView.textStorage.string as NSString, cursor: cursor
            ) else { return }
            #if canImport(UIKit)
            let mark = UIColor.systemYellow.withAlphaComponent(0.3)
            #else
            let mark = NSColor.systemYellow.withAlphaComponent(0.3)
            #endif
            withUndoRegistrationDisabled(textView.undoManager) {
                textView.textStorage.addAttribute(.backgroundColor, value: mark, range: pair.open)
                textView.textStorage.addAttribute(.backgroundColor, value: mark, range: pair.close)
            }
        }

        private func updateCursorStatus() {
            guard let textView, isShowingHTMLSource else {
                session.sourceCursor = nil
                return
            }
            let pos = NoteFieldHTML.lineColumn(
                in: textView.textStorage.string as NSString,
                index: textView.selectedRange.location
            )
            session.sourceCursor = (line: pos.line, column: pos.column)
        }

        /// Refreshes highlight + match + gutter + cursor after loads and edits.
        private func updateSourceChrome() {
            isRepainting = true
            applySourceHighlight()
            paintMatchingTags()
            isRepainting = false
            updateCursorStatus()
            updateGutter()
        }

        /// Rebuilds the gutter numbers and pins its offset to the editor.
        /// Exact by construction: source mode never wraps, so paragraphs and
        /// gutter rows are 1:1 (plus the phantom line after a trailing break).
        private func updateGutter() {
            guard let textView, let gutter, isShowingHTMLSource else {
                gutter?.isHidden = true
                return
            }
            gutter.isHidden = false
            let numbers = NoteFieldHTML.lineNumbers(for: textView.textStorage.string)
            gutter.attributedText = NSAttributedString(
                string: numbers,
                attributes: [
                    .font: sourceMonoFont,
                    .foregroundColor: UIColor.tertiaryLabel,
                ]
            )
            // Same font and top inset as the editor, so rows align 1:1.
            var inset = gutter.textContainerInset
            inset.top = textView.textContainerInset.top
            gutter.textContainerInset = inset
            var offset = gutter.contentOffset
            offset.y = textView.contentOffset.y
            gutter.contentOffset = offset
        }

        /// Applies (`width` px) or restores (nil) the tapped image's stored
        /// dimensions, then re-encodes on commit so the tag round-trips.
        private func applyImageSize(_ width: String?) {
            guard let textView, let index = selectedImageIndex else { return }
            NoteFieldEdit.applyImageSize(textView, target: self, width, at: index)
            if let info = NoteFieldHTML.imageInfo(in: textView.textStorage, at: index) {
                session.selectedImage = SelectedFieldImage(
                    filename: info.filename, widthAttr: info.width, heightAttr: info.height
                )
            }
            commit()
            session.refreshChrome()
            refreshAccessory()
        }

        private var sourceMonoFont: UIFont {
            UIFont.monospacedSystemFont(ofSize: baseFont.pointSize, weight: .regular)
        }

        func load(_ html: String, preservesSourceHTML: Bool) {
            guard let textView else { return }
            applyWrapping(htmlSource: preservesSourceHTML)
            let attributed: NSAttributedString
            if preservesSourceHTML {
                attributed = NoteFieldHTML.highlightSource(html, font: sourceMonoFont)
            } else {
                attributed = NoteFieldHTML.attributedString(from: html, font: baseFont)
            }
            textView.textStorage.setAttributedString(attributed)
            // Reset typing attributes to the end of the loaded content so a
            // cleared field (Add Note after a styled note) doesn't keep the
            // previous note's inline styles active.
            loadTypingAttributes(sourceMode: preservesSourceHTML)
            lastHTML = html
            if preservesSourceHTML {
                updateSourceChrome()
            } else {
                session.sourceCursor = nil
                hydrateImages()
            }
        }

        private func loadTypingAttributes(sourceMode: Bool) {
            guard let textView else { return }
            if sourceMode {
                textView.typingAttributes = [
                    .font: sourceMonoFont,
                    .foregroundColor: UIColor.label,
                ]
                return
            }
            let storage = textView.textStorage
            guard storage.length > 0 else {
                textView.typingAttributes = NoteFieldHTML.attributes(for: .init(), font: baseFont)
                return
            }
            let end = storage.length - 1
            let style = NoteFieldHTML.style(from: storage.attributes(at: end, effectiveRange: nil))
            let block = NoteFieldHTML.blockStyle(in: storage, at: end)
            textView.typingAttributes = NoteFieldHTML.attributes(for: style, font: baseFont, block: block)
        }

        /// Source mode never wraps (one paragraph = one gutter row, matching
        /// desktop code editors); rich mode wraps at the view width.
        private func applyWrapping(htmlSource: Bool) {
            guard let textView else { return }
            if htmlSource {
                textView.textContainer.widthTracksTextView = false
                textView.textContainer.size = CGSize(
                    width: CGFloat.greatestFiniteMagnitude,
                    height: CGFloat.greatestFiniteMagnitude
                )
            } else {
                textView.textContainer.widthTracksTextView = true
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            isEditing = true
            session.attach(responder: self, fieldIndex: fieldIndex)
            session.refreshChrome()
            refreshAccessory()
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            isEditing = false
            session.detach(responder: self)
            commit()
        }

        /// While true, storage mutations come from our own syntax repaint,
        /// not the user — delegate re-entry short-circuits.
        private var isRepainting = false

        func textViewDidChange(_ textView: UITextView) {
            guard !isRepainting else { return }
            if isShowingHTMLSource {
                runAutoCloseIfPending()
                isRepainting = true
                applySourceHighlight()
                paintMatchingTags()
                isRepainting = false
                updateCursorStatus()
                updateGutter()
            }
            commit()
            session.refreshChrome()
            refreshAccessory()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            // Keyboard-driven cursor moves off the tapped image drop the
            // resize target; taps manage it explicitly via handleTap.
            if let idx = selectedImageIndex,
               !NSLocationInRange(idx, textView.selectedRange) {
                selectedImageIndex = nil
                session.selectedImage = nil
            }
            if isShowingHTMLSource, !isRepainting {
                // Repaint the base first so the previous cursor's match
                // marks don't accumulate.
                isRepainting = true
                applySourceHighlight()
                paintMatchingTags()
                isRepainting = false
                updateCursorStatus()
            }
            session.refreshChrome()
            refreshAccessory()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard isShowingHTMLSource,
                  let textView, scrollView === textView,
                  let gutter else { return }
            var offset = gutter.contentOffset
            offset.y = textView.contentOffset.y
            gutter.contentOffset = offset
        }

        var canUndo: Bool { textView?.undoManager?.canUndo ?? false }
        var canRedo: Bool { textView?.undoManager?.canRedo ?? false }
        var currentStyle: NoteFieldHTML.Style {
            guard let textView else { return .init() }
            let selection = textView.selectedRange
            // A non-empty selection reports the style across the selection;
            // a collapsed caret reports the typing attributes (which undo
            // restores, so chrome never goes stale after undo/redo).
            if selection.length > 0, textView.textStorage.length > 0 {
                return NoteFieldHTML.style(forSelectionIn: textView.textStorage, range: selection)
            }
            return NoteFieldHTML.style(from: textView.typingAttributes)
        }

        var currentListKind: NoteFieldHTML.ListKind {
            guard let textView else { return .none }
            let location = max(0, min(textView.selectedRange.location, max(0, textView.attributedText.length - 1)))
            return NoteFieldHTML.listKind(in: textView.attributedText, at: location)
        }

        var currentAlignment: NoteFieldHTML.Alignment {
            guard let textView else { return .unspecified }
            if textView.attributedText.length == 0 {
                return NoteFieldHTML.blockStyle(from: textView.typingAttributes).alignment
            }
            let location = max(0, min(textView.selectedRange.location, max(0, textView.attributedText.length - 1)))
            return NoteFieldHTML.blockStyle(in: textView.attributedText, at: location).alignment
        }

        var currentIndent: Int {
            guard let textView else { return 0 }
            if textView.attributedText.length == 0 {
                return NoteFieldHTML.blockStyle(from: textView.typingAttributes).indent
            }
            let location = max(0, min(textView.selectedRange.location, max(0, textView.attributedText.length - 1)))
            return NoteFieldHTML.blockStyle(in: textView.attributedText, at: location).indent
        }

        var isHTMLSource: Bool {
            session.htmlSourceFields.contains(fieldIndex)
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if isHTMLSource {
                // Arm auto-close for a freshly typed `>` (single-char insert).
                if text == ">", range.length == 0, session.htmlAutoCloseTags {
                    pendingAutoClose = true
                }
                return true
            }
            guard text == "\n" else { return true }
            // List-aware return as one undo step; when the paragraph is not a
            // list item the system inserts the newline itself.
            return !NoteFieldEdit.handleReturn(textView, target: self, range: range, font: baseFont)
        }

        func perform(_ action: NoteFieldFormatAction) {
            guard let textView else { return }
            NoteFieldEdit.perform(
                action,
                surface: textView,
                target: self,
                font: baseFont,
                isHTMLSource: isShowingHTMLSource,
                clozeOrdinal: { [weak self] increment in
                    self?.session.nextClozeOrdinal(increment: increment) ?? 1
                },
                selectedImageIndex: selectedImageIndex,
                forward: { [weak self] media in self?.session.perform(media) },
                dismiss: { [weak textView] in textView?.resignFirstResponder() }
            )
            switch action {
            case .toggleHTMLSource:
                commit()
                if session.htmlSourceFields.contains(fieldIndex) {
                    session.htmlSourceFields.remove(fieldIndex)
                } else {
                    session.htmlSourceFields.insert(fieldIndex)
                }
                isShowingHTMLSource = isHTMLSource
                load(htmlText, preservesSourceHTML: isHTMLSource)
            case .camera, .photoLibrary, .attach, .recordAudio: break
            default: commit()
            }
            session.refreshChrome()
            refreshAccessory()
        }

        func insertImage(filename: String) {
            guard let textView else { return }
            NoteFieldEdit.insertImage(textView, target: self, filename: filename, font: baseFont)
            commit()
            session.refreshChrome()
            refreshAccessory()
            hydrateImages()
        }

        func hydrateImages() {
            guard !isShowingHTMLSource, let textView else { return }
            let storage = textView.textStorage
            var filenames: [String] = []
            storage.enumerateAttribute(
                .attachment,
                in: NSRange(location: 0, length: storage.length)
            ) { value, _, _ in
                guard let attachment = value as? NoteFieldImageAttachment else { return }
                filenames.append(attachment.filename)
            }
            for filename in filenames {
                guard let url = resolveImageURL(filename) else { continue }
                if let cached = DownsampledImageLoader.cached(url: url, maxPixelSize: 1400) {
                    applyLoadedImage(cached, filename: filename)
                    continue
                }
                Task { [weak self] in
                    let image = await DownsampledImageLoader.load(url: url, maxPixelSize: 1400)
                    await MainActor.run {
                        self?.applyLoadedImage(image, filename: filename)
                    }
                }
            }
        }

        func applyLoadedImage(_ image: UIImage?, filename: String) {
            guard let image, let textView else { return }
            let framed = NoteFieldHTML.framedImage(image)
            let storage = textView.textStorage
            // Relayout via an attribute edit, not `layoutManager` (see
            // `handleTap`: that property would downgrade to TextKit 1).
            storage.beginEditing()
            storage.enumerateAttribute(
                .attachment,
                in: NSRange(location: 0, length: storage.length)
            ) { value, range, _ in
                guard let attachment = value as? NoteFieldImageAttachment,
                      attachment.filename == filename else { return }
                attachment.image = framed
                storage.edited(.editedAttributes, range: range, changeInLength: 0)
            }
            storage.endEditing()
            textView.invalidateIntrinsicContentSize()
        }

        /// With a hardware keyboard the full format bar shows in the editor's
        /// own chrome (`showsNavigationFormatBar`), so the shortcut bar keeps
        /// only the system's input-mode and dictation items — formatting
        /// buttons there would duplicate it.
        func clearAssistantItems() {
            guard let textView else { return }
            textView.inputAssistantItem.leadingBarButtonGroups = []
            textView.inputAssistantItem.trailingBarButtonGroups = []
        }

        fileprivate func refreshAccessory() {
            accessory?.update(chrome: session.chrome, palette: palette)
            textView?.accessoryEnabled = !session.hasHardwareKeyboard
        }

        fileprivate func commit() {
            guard let textView else { return }
            let encoded = isHTMLSource ? (textView.text ?? "") : NoteFieldHTML.encode(textView.attributedText)
            lastHTML = encoded
            htmlText = encoded
        }

        func insertSound(filename: String) {
            guard let textView else { return }
            NoteFieldEdit.wrapPlain(textView, target: self, prefix: "[sound:\(filename)]", suffix: "", font: baseFont)
            commit()
            session.refreshChrome()
            refreshAccessory()
        }

    }
}

/// `inputAccessoryView` is overridable so a hardware keyboard can hide the
/// stranded bottom bar without tearing down the hosted SwiftUI accessory.
///
/// The HTML-source gutter is pinned to `frameLayoutGuide` so this view —
/// not a wrapper `UIView` — remains the `UIViewRepresentable` root.
/// SwiftUI Form/List only promotes `UITextView`/`UITextField` roots to
/// text inputs; a plain container swallows taps and never shows a keyboard.
final class NoteFieldTextView: UITextView {
    static let gutterWidth: CGFloat = 44

    var formatAccessory: UIView?
    var accessoryEnabled = true {
        didSet {
            if oldValue != accessoryEnabled {
                reloadInputViews()
            }
        }
    }

    let gutter = UITextView()
    private var gutterWidthConstraint: NSLayoutConstraint!
    /// One label per visible list marker, reused across layout passes.
    private var markerLabels: [UILabel] = []

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configureGutter()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(storageDidEdit),
            name: NSTextStorage.didProcessEditingNotification,
            object: textStorage
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutListMarkers()
    }

    @objc private func storageDidEdit() {
        setNeedsLayout()
    }

    /// List markers are drawn here, not by TextKit: TextKit 2 styles an
    /// `NSTextList` marker with the paragraph's first character, so an
    /// underlined, struck or superscript first word underlined, struck or
    /// shrank the bullet. Like HTML (and Word, Pages, Docs), the marker is
    /// always plain body type — the same rule NoteFieldMacTextView follows.
    private func layoutListMarkers() {
        let markers = NoteFieldHTML.listMarkers(in: textStorage)
        var used = 0
        if let layoutManager = textLayoutManager,
           let contentManager = layoutManager.textContentManager {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NoteFieldHTML.defaultFont(),
                .foregroundColor: UIColor.label,
            ]
            let start = contentManager.documentRange.location
            for (location, marker) in markers {
                guard let textLocation = contentManager.location(start, offsetBy: location) else { continue }
                layoutManager.ensureLayout(for: NSTextRange(location: textLocation))
                guard let fragment = layoutManager.textLayoutFragment(for: textLocation),
                      let line = fragment.textLineFragments.first else { continue }
                let label = used < markerLabels.count ? markerLabels[used] : makeMarkerLabel()
                used += 1
                label.attributedText = NSAttributedString(string: marker, attributes: attrs)
                label.sizeToFit()
                let block = NoteFieldHTML.blockStyle(in: textStorage, at: location)
                let headIndent = NoteFieldHTML.indentStep * CGFloat(max(1, block.indent + 1))
                let lineRect = line.typographicBounds.offsetBy(
                    dx: fragment.layoutFragmentFrame.minX,
                    dy: fragment.layoutFragmentFrame.minY
                )
                label.frame.origin = CGPoint(
                    x: textContainerInset.left + textContainer.lineFragmentPadding
                        + headIndent - label.bounds.width - 3,
                    y: textContainerInset.top + lineRect.minY
                        + (lineRect.height - label.bounds.height) / 2
                )
                label.isHidden = false
            }
        }
        for label in markerLabels[used...] { label.isHidden = true }
    }

    private func makeMarkerLabel() -> UILabel {
        let label = UILabel()
        label.isUserInteractionEnabled = false
        addSubview(label)
        markerLabels.append(label)
        return label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var inputAccessoryView: UIView? {
        get { accessoryEnabled ? formatAccessory : nil }
        set { formatAccessory = newValue }
    }

    func setGutterVisible(_ visible: Bool) {
        gutter.isHidden = !visible
        gutterWidthConstraint.constant = visible ? Self.gutterWidth : 0
        textContainerInset = UIEdgeInsets(
            top: 4,
            left: visible ? Self.gutterWidth : 0,
            bottom: 4,
            right: 0
        )
        bringSubviewToFront(gutter)
    }

    private func configureGutter() {
        gutter.isEditable = false
        gutter.isSelectable = false
        // Scrolling stays enabled internally (user interaction off) so the
        // coordinator can pin the offset to the editor programmatically.
        gutter.isScrollEnabled = true
        gutter.isUserInteractionEnabled = false
        gutter.showsVerticalScrollIndicator = false
        gutter.showsHorizontalScrollIndicator = false
        gutter.backgroundColor = .clear
        gutter.textContainer.lineFragmentPadding = 0
        gutter.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 6)
        gutter.textAlignment = .right
        gutter.translatesAutoresizingMaskIntoConstraints = false
        gutter.isHidden = true
        addSubview(gutter)
        gutterWidthConstraint = gutter.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            gutter.leadingAnchor.constraint(equalTo: frameLayoutGuide.leadingAnchor),
            gutter.topAnchor.constraint(equalTo: frameLayoutGuide.topAnchor),
            gutter.bottomAnchor.constraint(equalTo: frameLayoutGuide.bottomAnchor),
            gutterWidthConstraint,
        ])
    }
}

#else

/// Native vertical ruler drawing 1-based line numbers for the HTML-source
/// editor. Scrolling stays correct by construction (rulers track their scroll
/// view), and wrapped continuation fragments draw blank so numbers stay
/// glued to paragraph starts — desktop code-editor parity.
final class SourceLineNumberRuler: NSRulerView {
    weak var sourceView: NSTextView?

    init(scrollView: NSScrollView, sourceView: NSTextView) {
        self.sourceView = sourceView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        ruleThickness = 44
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        rect.fill()
        guard let textView = sourceView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer,
              let storage = textView.textStorage else { return }
        let font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        let ns = storage.string as NSString
        let full = NSRange(location: 0, length: ns.length)
        // Visible glyph range in container coordinates.
        var visible = textView.visibleRect
        visible.origin.x -= textView.textContainerOrigin.x
        visible.origin.y -= textView.textContainerOrigin.y
        let glyphVisible = ns.length == 0
            ? NSRange(location: 0, length: 0)
            : layoutManager.glyphRange(forBoundingRect: visible, in: textContainer)
        let charVisible = layoutManager.characterRange(
            forGlyphRange: glyphVisible, actualGlyphRange: nil
        )
        // 1-based number of the first visible paragraph.
        var lineNo = ns.substring(to: min(charVisible.location, ns.length))
            .components(separatedBy: "\n").count
        ns.enumerateSubstrings(in: charVisible, options: .byParagraphs) { [self] _, _, enclosing, _ in
            let glyphs = layoutManager.glyphRange(
                forCharacterRange: enclosing, actualCharacterRange: nil
            )
            var drewNumber = false
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, _, _ in
                var point = NSPoint(
                    x: 0,
                    y: fragment.minY + textView.textContainerOrigin.y
                )
                point = self.convert(point, from: textView)
                guard rect.intersects(NSRect(x: rect.minX, y: point.y - 2, width: rect.width, height: 18)) else { return }
                if !drewNumber {
                    let label = "\(lineNo)" as NSString
                    let width = label.size(withAttributes: attrs).width
                    label.draw(
                        at: NSPoint(x: rect.maxX - width - 6, y: point.y + 2),
                        withAttributes: attrs
                    )
                    drewNumber = true
                }
            }
            lineNo += 1
        }
        // Phantom line after a trailing newline.
        if ns.length > 0, ns.character(at: ns.length - 1) == 10 /* \n */ {
            var point = NSPoint(x: 0, y: layoutManager.usedRect(for: textContainer).maxY + textView.textContainerOrigin.y)
            point = self.convert(point, from: textView)
            if rect.intersects(NSRect(x: rect.minX, y: point.y - 2, width: rect.width, height: 18)) {
                let label = "\(lineNo)" as NSString
                let width = label.size(withAttributes: attrs).width
                label.draw(
                    at: NSPoint(x: rect.maxX - width - 6, y: point.y + 2),
                    withAttributes: attrs
                )
            }
        }
        _ = full
    }
}

/// NSTextView subclass that draws list markers itself, in plain body type
/// whatever the item's text styling (the iOS host does the same with
/// labels — see NoteFieldTextView.layoutListMarkers).
final class NoteFieldMacTextView: NSTextView {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawListMarkers()
    }

    private func drawListMarkers() {
        guard let layoutManager = layoutManager,
              let container = textContainer,
              let storage = textStorage else { return }
        let markers = NoteFieldHTML.listMarkers(in: storage)
        guard !markers.isEmpty else { return }
        let glyphRange = layoutManager.glyphRange(
            forBoundingRect: visibleRect,
            in: container
        )
        let origin = textContainerOrigin
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NoteFieldHTML.defaultFont(),
            .foregroundColor: NSColor.labelColor,
        ]
        let ns = storage.string as NSString
        layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { [self] rect, _, _, lineGlyphs, _ in
            let lineChars = layoutManager.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
            let paragraph = ns.paragraphRange(for: lineChars)
            // The marker rides on the paragraph's first line fragment only.
            guard lineChars.location == paragraph.location,
                  let marker = markers[paragraph.location] else { return }
            let block = NoteFieldHTML.blockStyle(in: storage, at: paragraph.location)
            let levels = max(1, block.indent + 1)
            let headIndent = NoteFieldHTML.indentStep * CGFloat(levels)
            let size = marker.size(withAttributes: attrs)
            let point = NSPoint(
                x: origin.x + rect.origin.x + headIndent - size.width - 3,
                y: origin.y + rect.origin.y + (rect.height - size.height) / 2
            )
            marker.draw(at: point, withAttributes: attrs)
        }
    }
}

private struct NoteFieldAppKitHost: NSViewRepresentable {
    @Binding var htmlText: String
    var preservesSourceHTML: Bool
    var fieldIndex: Int
    var focusGeneration: Int
    var session: NoteFieldEditingSession
    var palette: Palette

    @Dependency(\.mediaClient) private var mediaClient

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(htmlText: $htmlText, session: session, fieldIndex: fieldIndex)
        coordinator.resolveImageURL = { [mediaClient] name in mediaClient.localURL(name) }
        return coordinator
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder

        // An explicit TextKit 1 stack. `init(frame:textContainer: nil)` gives a
        // text view with no storage, layout manager or container: loaded
        // fields came up empty and a click never placed a caret. Everything
        // below (list markers, sizing, image hit-testing) uses the layout
        // manager, so TextKit 1 it is.
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(
            containerSize: NSSize(width: scrollView.contentSize.width, height: .greatestFiniteMagnitude)
        )
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        let textView = NoteFieldMacTextView(frame: scrollView.contentView.bounds, textContainer: container)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        scrollView.documentView = textView
        textView.delegate = context.coordinator
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = true
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = NoteFieldHTML.defaultFont()
        textView.textColor = NSColor.labelColor
        textView.textContainerInset = NSSize(width: 0, height: 4)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        let ruler = SourceLineNumberRuler(scrollView: scrollView, sourceView: textView)
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = preservesSourceHTML
        scrollView.rulersVisible = preservesSourceHTML
        context.coordinator.attach(textView: textView)
        context.coordinator.load(htmlText, preservesSourceHTML: preservesSourceHTML)
        return scrollView
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0,
              let textView = nsView.documentView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return nil }
        // Always clamp the container to the proposed width, source mode
        // included: an unbounded container in a self-sizing SwiftUI host
        // reports an infinite intrinsic width and loops -[NSWindow layoutIfNeeded].
        textContainer.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        let fitting = used.height + textView.textContainerInset.height * 2
        let height = min(max(NoteFieldLayout.minHeight, fitting), NoteFieldLayout.maxHeight)
        return CGSize(width: width, height: height)
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else { return }
        context.coordinator.fieldIndex = fieldIndex
        context.coordinator.session = session
        _ = palette
        context.coordinator.attach(textView: textView)

        let source = session.htmlSourceFields.contains(fieldIndex)
        if source != context.coordinator.isShowingHTMLSource {
            context.coordinator.commit()
            context.coordinator.isShowingHTMLSource = source
            context.coordinator.load(htmlText, preservesSourceHTML: source)
            return
        }

        if context.coordinator.lastAppliedFocusGeneration != focusGeneration {
            context.coordinator.lastAppliedFocusGeneration = focusGeneration
            if fieldIndex == 0, focusGeneration > 0 {
                DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
            }
        }

        context.coordinator.resolveImageURL = { mediaClient.localURL($0) }
        guard htmlText != context.coordinator.lastHTML else { return }
        context.coordinator.load(htmlText, preservesSourceHTML: context.coordinator.isShowingHTMLSource)
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NoteFieldFormatResponder {
        @Binding var htmlText: String
        var session: NoteFieldEditingSession
        var fieldIndex: Int
        weak var textView: NSTextView?
        var lastHTML: String = ""
        var isEditing = false
        var lastAppliedFocusGeneration = 0
        var isShowingHTMLSource = false
        var resolveImageURL: (String) -> URL? = { _ in nil }
        private let baseFont = NoteFieldHTML.defaultFont()

        init(htmlText: Binding<String>, session: NoteFieldEditingSession, fieldIndex: Int) {
            self._htmlText = htmlText
            self.session = session
            self.fieldIndex = fieldIndex
        }

        private var selectedImageIndex: Int?
        private var didInstallClick = false

        func attach(textView: NSTextView) {
            self.textView = textView
            guard !didInstallClick else { return }
            didInstallClick = true
            let click = NSClickGestureRecognizer(target: self, action: #selector(handleClick(_:)))
            click.delaysPrimaryMouseButtonEvents = false
            textView.addGestureRecognizer(click)
        }

        @objc private func handleClick(_ recognizer: NSClickGestureRecognizer) {
            guard let textView, !isShowingHTMLSource,
                  let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer
            else {
                selectedImageIndex = nil
                session.selectedImage = nil
                session.refreshChrome()
                return
            }
            let point = recognizer.location(in: textView)
            var fraction: CGFloat = 0
            let glyph = layoutManager.glyphIndex(
                for: point, in: textContainer,
                fractionOfDistanceThroughGlyph: &fraction
            )
            let index = layoutManager.characterIndexForGlyph(at: glyph)
            guard let storage = textView.textStorage,
                  let info = NoteFieldHTML.imageInfo(in: storage, at: index)
            else {
                selectedImageIndex = nil
                session.selectedImage = nil
                session.refreshChrome()
                return
            }
            selectedImageIndex = index
            session.selectedImage = SelectedFieldImage(
                filename: info.filename, widthAttr: info.width, heightAttr: info.height
            )
            textView.setSelectedRange(NSRange(location: index, length: 1))
            session.refreshChrome()
        }

        private func applyImageSize(_ width: String?) {
            guard let textView, let index = selectedImageIndex else { return }
            NoteFieldEdit.applyImageSize(textView, target: self, width, at: index)
            if let info = NoteFieldHTML.imageInfo(in: textView.textStorage ?? NSTextStorage(), at: index) {
                session.selectedImage = SelectedFieldImage(
                    filename: info.filename, widthAttr: info.width, heightAttr: info.height
                )
            }
            commit()
            session.refreshChrome()
        }

        private var pendingAutoClose = false

        private var sourceMonoFont: NSFont {
            NSFont.monospacedSystemFont(ofSize: baseFont.pointSize, weight: .regular)
        }

        func load(_ html: String, preservesSourceHTML: Bool) {
            guard let textView else { return }
            applyWrapping()
            toggleRuler(preservesSourceHTML)
            if preservesSourceHTML {
                let source = NoteFieldHTML.normalizeMathJax(html)
                textView.textStorage?.setAttributedString(
                    NoteFieldHTML.highlightSource(source, font: sourceMonoFont)
                )
            } else {
                textView.textStorage?.setAttributedString(
                    NoteFieldHTML.attributedString(from: html, font: baseFont)
                )
            }
            // Reset typing attributes to the end of the loaded content so a
            // cleared field (Add Note after a styled note) doesn't keep the
            // previous note's inline styles active.
            loadTypingAttributes(sourceMode: preservesSourceHTML)
            lastHTML = html
            if preservesSourceHTML {
                updateSourceChrome()
            } else {
                session.sourceCursor = nil
                hydrateImages()
            }
        }

        private func loadTypingAttributes(sourceMode: Bool) {
            guard let textView, let storage = textView.textStorage else { return }
            if sourceMode {
                textView.typingAttributes = [
                    .font: sourceMonoFont,
                    .foregroundColor: NSColor.labelColor,
                ]
                return
            }
            guard storage.length > 0 else {
                textView.typingAttributes = NoteFieldHTML.attributes(for: .init(), font: baseFont)
                return
            }
            let end = storage.length - 1
            let style = NoteFieldHTML.style(from: storage.attributes(at: end, effectiveRange: nil))
            let block = NoteFieldHTML.blockStyle(in: storage, at: end)
            textView.typingAttributes = NoteFieldHTML.attributes(for: style, font: baseFont, block: block)
        }

        /// Both modes wrap at the field width. Source mode used to set a
        /// greatestFiniteMagnitude container width with horizontal resizing,
        /// which made the self-sizing SwiftUI host report an unbounded
        /// intrinsic width and sent the window into a layout loop.
        private func applyWrapping() {
            guard let textView, let container = textView.textContainer else { return }
            textView.isHorizontallyResizable = false
            container.widthTracksTextView = true
            textView.enclosingScrollView?.hasHorizontalScroller = false
        }

        private func toggleRuler(_ visible: Bool) {
            guard let scrollView = textView?.enclosingScrollView else { return }
            scrollView.hasVerticalRuler = visible
            scrollView.rulersVisible = visible
            scrollView.verticalRulerView?.needsDisplay = true
        }

        // MARK: - HTML source IDE

        private func runAutoCloseIfPending() {
            guard pendingAutoClose,
                  let storage = textView?.textStorage,
                  let textView else { return }
            pendingAutoClose = false
            let cursor = textView.selectedRange().location
            let ns = storage.string as NSString
            guard cursor > 0, cursor <= ns.length,
                  ns.character(at: cursor - 1) == 62 /* > */,
                  let close = NoteFieldHTML.autoCloseTag(in: ns, gtIndex: cursor - 1)
            else { return }
            storage.mutableString.insert(close, at: cursor)
            textView.setSelectedRange(NSRange(location: cursor, length: 0))
        }

        private func applySourceHighlight() {
            guard let textView, let storage = textView.textStorage,
                  isShowingHTMLSource else { return }
            let selected = textView.selectedRange()
            withUndoRegistrationDisabled(textView.undoManager) {
                NoteFieldHTML.restyle(
                    storage,
                    as: NoteFieldHTML.highlightSource(storage.string, font: sourceMonoFont)
                )
            }
            let clamped = min(selected.location, storage.length)
            textView.setSelectedRange(NSRange(location: clamped, length: 0))
        }

        private func paintMatchingTags() {
            guard let textView, let storage = textView.textStorage,
                  isShowingHTMLSource else { return }
            guard let pair = NoteFieldHTML.matchingTagPair(
                in: storage.string as NSString,
                cursor: textView.selectedRange().location
            ) else { return }
            let mark = NSColor.systemYellow.withAlphaComponent(0.3)
            withUndoRegistrationDisabled(textView.undoManager) {
                storage.addAttribute(.backgroundColor, value: mark, range: pair.open)
                storage.addAttribute(.backgroundColor, value: mark, range: pair.close)
            }
        }

        private func updateCursorStatus() {
            guard let textView, let storage = textView.textStorage,
                  isShowingHTMLSource else {
                session.sourceCursor = nil
                return
            }
            let pos = NoteFieldHTML.lineColumn(
                in: storage.string as NSString,
                index: textView.selectedRange().location
            )
            session.sourceCursor = (line: pos.line, column: pos.column)
        }

        private func updateSourceChrome() {
            isRepainting = true
            applySourceHighlight()
            paintMatchingTags()
            isRepainting = false
            updateCursorStatus()
            textView?.enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }

        func textDidBeginEditing(_ notification: Notification) {
            isEditing = true
            session.attach(responder: self, fieldIndex: fieldIndex)
        }

        func textDidEndEditing(_ notification: Notification) {
            isEditing = false
            session.detach(responder: self)
            commit()
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextInRanges affectedRanges: [NSValue],
            replacementStrings: [String]?
        ) -> Bool {
            if isShowingHTMLSource,
               affectedRanges.count == 1,
               replacementStrings?.count == 1,
               replacementStrings?[0] == ">",
               affectedRanges[0].rangeValue.length == 0,
               session.htmlAutoCloseTags {
                pendingAutoClose = true
            }
            return true
        }

        private var isRepainting = false

        func textDidChange(_ notification: Notification) {
            guard !isRepainting else { return }
            if isShowingHTMLSource {
                runAutoCloseIfPending()
                isRepainting = true
                applySourceHighlight()
                paintMatchingTags()
                isRepainting = false
                updateCursorStatus()
                textView?.enclosingScrollView?.verticalRulerView?.needsDisplay = true
            }
            commit()
            session.refreshChrome()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            if let idx = selectedImageIndex,
               let range = (notification.object as? NSTextView)?.selectedRange(),
               !NSLocationInRange(idx, range) {
                selectedImageIndex = nil
                session.selectedImage = nil
            }
            if isShowingHTMLSource, !isRepainting {
                isRepainting = true
                applySourceHighlight()
                paintMatchingTags()
                isRepainting = false
                updateCursorStatus()
            }
            session.refreshChrome()
        }

        var canUndo: Bool { textView?.undoManager?.canUndo ?? false }
        var canRedo: Bool { textView?.undoManager?.canRedo ?? false }
        var currentStyle: NoteFieldHTML.Style {
            guard let textView else { return .init() }
            let selection = textView.selectedRange()
            // A non-empty selection reports the style across the selection;
            // a collapsed caret reports the typing attributes (which undo
            // restores, so chrome never goes stale after undo/redo).
            if selection.length > 0, let storage = textView.textStorage, storage.length > 0 {
                return NoteFieldHTML.style(forSelectionIn: storage, range: selection)
            }
            return NoteFieldHTML.style(from: textView.typingAttributes)
        }

        var currentListKind: NoteFieldHTML.ListKind {
            guard let textView, let storage = textView.textStorage, storage.length > 0 else { return .none }
            let location = max(0, min(textView.selectedRange().location, storage.length - 1))
            return NoteFieldHTML.listKind(in: storage, at: location)
        }

        var currentAlignment: NoteFieldHTML.Alignment {
            guard let textView, let storage = textView.textStorage, storage.length > 0 else { return .unspecified }
            let location = max(0, min(textView.selectedRange().location, storage.length - 1))
            return NoteFieldHTML.blockStyle(in: storage, at: location).alignment
        }

        var currentIndent: Int {
            guard let textView, let storage = textView.textStorage, storage.length > 0 else { return 0 }
            let location = max(0, min(textView.selectedRange().location, storage.length - 1))
            return NoteFieldHTML.blockStyle(in: storage, at: location).indent
        }

        var isHTMLSource: Bool {
            session.htmlSourceFields.contains(fieldIndex)
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            guard !isHTMLSource, replacementString == "\n" else { return true }
            // List-aware return as one undo step; when the paragraph is not a
            // list item the system inserts the newline itself.
            return !NoteFieldEdit.handleReturn(textView, target: self, range: range, font: baseFont)
        }

        func perform(_ action: NoteFieldFormatAction) {
            guard let textView else { return }
            NoteFieldEdit.perform(
                action,
                surface: textView,
                target: self,
                font: baseFont,
                isHTMLSource: isShowingHTMLSource,
                clozeOrdinal: { [weak self] increment in
                    self?.session.nextClozeOrdinal(increment: increment) ?? 1
                },
                selectedImageIndex: selectedImageIndex,
                forward: { [weak self] media in self?.session.perform(media) },
                dismiss: { [weak textView] in textView?.window?.makeFirstResponder(nil) }
            )
            switch action {
            case .toggleHTMLSource:
                commit()
                if session.htmlSourceFields.contains(fieldIndex) {
                    session.htmlSourceFields.remove(fieldIndex)
                } else {
                    session.htmlSourceFields.insert(fieldIndex)
                }
                isShowingHTMLSource = isHTMLSource
                load(htmlText, preservesSourceHTML: isHTMLSource)
            case .camera, .photoLibrary, .attach, .recordAudio: break
            default: commit()
            }
            session.refreshChrome()
        }

        func insertImage(filename: String) {
            guard let textView else { return }
            NoteFieldEdit.insertImage(textView, target: self, filename: filename, font: baseFont)
            commit()
            session.refreshChrome()
            hydrateImages()
        }

        func hydrateImages() {
            guard !isShowingHTMLSource, let textView, let storage = textView.textStorage else { return }
            var filenames: [String] = []
            storage.enumerateAttribute(
                .attachment,
                in: NSRange(location: 0, length: storage.length)
            ) { value, _, _ in
                guard let attachment = value as? NoteFieldImageAttachment else { return }
                filenames.append(attachment.filename)
            }
            for filename in filenames {
                guard let url = resolveImageURL(filename) else { continue }
                if let cached = DownsampledImageLoader.cached(url: url, maxPixelSize: 1400) {
                    applyLoadedImage(cached, filename: filename)
                    continue
                }
                Task { [weak self] in
                    let image = await DownsampledImageLoader.load(url: url, maxPixelSize: 1400)
                    await MainActor.run {
                        self?.applyLoadedImage(image, filename: filename)
                    }
                }
            }
        }

        func applyLoadedImage(_ image: NSImage?, filename: String) {
            guard let image, let textView, let storage = textView.textStorage,
                  let layoutManager = textView.layoutManager else { return }
            let framed = NoteFieldHTML.framedImage(image)
            storage.enumerateAttribute(
                .attachment,
                in: NSRange(location: 0, length: storage.length)
            ) { value, range, _ in
                guard let attachment = value as? NoteFieldImageAttachment,
                      attachment.filename == filename else { return }
                attachment.image = framed
                // Re-layout the glyph so the loading placeholder's bounds are
                // fully replaced by the real image: no stacked placeholder /
                // cropped copy, and no size jump on the next toolbar click.
                layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
                layoutManager.invalidateDisplay(forCharacterRange: range)
            }
            textView.needsLayout = true
            textView.needsDisplay = true
        }

        func insertSound(filename: String) {
            guard let textView else { return }
            NoteFieldEdit.wrapPlain(textView, target: self, prefix: "[sound:\(filename)]", suffix: "", font: baseFont)
            commit()
            session.refreshChrome()
        }

        fileprivate func commit() {
            guard let textView, let storage = textView.textStorage else { return }
            let encoded = isHTMLSource ? textView.string : NoteFieldHTML.encode(storage)
            lastHTML = encoded
            htmlText = encoded
        }

    }
}

#endif

private enum NoteFieldLayout {
    static let minHeight: CGFloat = 72
    static let maxHeight: CGFloat = 280
}
