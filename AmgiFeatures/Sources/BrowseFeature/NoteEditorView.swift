package import SwiftUI
import AmgiAppShared
import AmgiUI
package import AnkiKit
import AmgiTheme

/// Edit Note container: owns the toolbar and the transient "Saved" toast, and
/// drives a `NoteEditorModel` for the notetype lookup + note write. The form
/// is `NoteEditorContent`, bound to the model.
package struct NoteEditorView: View {
    @State private var model: NoteEditorModel
    @State private var editingSession = NoteFieldEditingSession()
    let onSave: () -> Void
    /// When set, Cancel reverts in-place instead of dismissing a sheet.
    var onCancel: (() -> Void)?
    /// Inspector Close, shown trailing-most and uncombined with Save.
    var onClose: (() -> Void)?
    /// When set, uses inspector chrome (Cancel/Save/Close) instead of sheet dismiss.
    var principalTitle: String?
    /// Browse supplies this so the duplicate warning can reveal the matching
    /// rows in the surrounding browser. Other hosts fall back to the shared
    /// Browse launcher.
    var onShowDuplicates: (([NoteID]) -> Void)?
    private let resumeDraft: Bool

    @State private var showSavedConfirmation = false
    @State private var showParkedDraftPrompt = false
    /// Set once a save lands; while nothing has changed since, the sheet's
    /// Save button reads "Done" and dismisses.
    @State private var hasSaved = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    package init(
        note: NoteRecord,
        deckID: DeckID? = nil,
        resumeDraft: Bool = false,
        principalTitle: String? = nil,
        onCancel: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil,
        onShowDuplicates: (([NoteID]) -> Void)? = nil,
        onSave: @escaping () -> Void
    ) {
        _model = State(initialValue: NoteEditorModel(note: note, deckID: deckID))
        self.resumeDraft = resumeDraft
        self.principalTitle = principalTitle
        self.onCancel = onCancel
        self.onClose = onClose
        self.onShowDuplicates = onShowDuplicates
        self.onSave = onSave
    }

    package var body: some View {
        NoteEditorContent(
            model: model,
            onShowDuplicates: onShowDuplicates
        )
            .navigationBarTitleDisplayMode(.inline)
            .modifier(NoteEditorTitle(title: principalTitle == nil ? "Edit Note" : nil))
            .toolbar { editorToolbar }
            .modifier(NoteFieldFormatChrome(session: editingSession))
            .modifier(NoteFieldMediaBridge(session: editingSession))
            .overlay { savedToast }
            .task { await bootstrap() }
            .onChange(of: model.fieldValues) { _, values in
                editingSession.clozeFields = values
                persistEditDraft()
            }
            .onChange(of: model.tags) { _, _ in
                persistEditDraft()
            }
            .onChange(of: model.isClozeNotetype) { _, isCloze in
                editingSession.showsClozeTools = isCloze
            }
            #if os(macOS)
            .onExitCommand { cancel() }
            #endif
            .confirmationDialog(
                "Unfinished edit",
                isPresented: $showParkedDraftPrompt,
                titleVisibility: .visible
            ) {
                Button("Resume") {
                    resumeParkedDraft()
                }
                Button("Start New") {
                    startNewLeavingParkedDraft()
                }
            } message: {
                Text("You have a draft for this card. Resume it, or start from the saved card — the draft stays in Drafts until you save or delete it.")
            }
    }

    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        ToolbarItem(placement: cancelPlacement) {
            Button("Cancel") { cancel() }
                .keyboardShortcut(.cancelAction)
                .disabled(!model.hasUnsavedChanges || model.isSaving)
        }
        ToolbarItem(placement: savePlacement) {
            if showsDone {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Save") {
                    Task { await saveEdits() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isSaving || !model.hasUnsavedChanges)
            }
        }
        // The inspector close "x" is iOS-only: on macOS it rendered as a
        // stray top-left button next to Cancel/Save in the detail toolbar.
        #if os(iOS)
        if inspectorChrome, onClose != nil {
            closeToolbarItem
        }
        #endif
    }

    private var inspectorChrome: Bool { principalTitle != nil }

    /// Sheet only: the inspector has no sheet to dismiss.
    private var showsDone: Bool {
        !inspectorChrome && hasSaved && !model.hasUnsavedChanges && !model.isSaving
    }

    private var cancelPlacement: ToolbarItemPlacement {
        #if os(iOS)
        inspectorChrome ? .topBarLeading : .cancellationAction
        #else
        .cancellationAction
        #endif
    }

    private var savePlacement: ToolbarItemPlacement {
        #if os(iOS)
        inspectorChrome ? .topBarTrailing : .confirmationAction
        #else
        .confirmationAction
        #endif
    }

    #if os(iOS)
    @ToolbarContentBuilder
    private var closeToolbarItem: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .topBarTrailing) {
                closeButton
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                closeButton
            }
        }
    }

    private var closeButton: some View {
        Button {
            onClose?()
        } label: {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(palette.textSecondary)
        }
        .buttonStyle(.plain)
        .help("Close")
        .accessibilityLabel("Close details")
    }
    #endif

    private func cancel() {
        model.revertToCommitted()
        NoteComposerDraftStore.clearEdit(noteID: model.noteID.rawValue)
        if let onCancel {
            onCancel()
        } else {
            dismiss()
        }
    }

    private func saveEdits() async {
        guard await model.save() else { return }
        NoteComposerDraftStore.clearEdit(noteID: model.noteID.rawValue)
        hasSaved = true
        if inspectorChrome {
            onSave()
            return
        }
        withAnimation(AmgiMotion.momentum) { showSavedConfirmation = true }
        try? await Task.sleep(for: .seconds(1.5))
        withAnimation(AmgiMotion.standard) { showSavedConfirmation = false }
        onSave()
    }

    private func bootstrap() async {
        await model.loadNote()
        if resumeDraft {
            resumeParkedDraft()
        } else if NoteComposerDraftStore.loadEdit(noteID: model.noteID.rawValue) != nil {
            showParkedDraftPrompt = true
        }
        editingSession.showsClozeTools = model.isClozeNotetype
        editingSession.clozeFields = model.fieldValues
    }

    private func persistEditDraft() {
        guard model.hasUnsavedChanges else { return }
        NoteComposerDraftStore.saveEdit(model.makeDraft())
    }

    private func resumeParkedDraft() {
        model.applyParkedDraftIfAny()
        editingSession.clozeFields = model.fieldValues
    }

    private func startNewLeavingParkedDraft() {
        model.revertToCommitted()
        editingSession.clozeFields = model.fieldValues
    }

    @ViewBuilder
    private var savedToast: some View {
        if showSavedConfirmation {
            VStack {
                Spacer()
                Text("Saved")
                    .amgiFont(.bodyEmphasis)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .amgiMaterial(.light, in: Capsule())
                    .padding(.bottom, 32)
            }
            .transition(AmgiMotion.slide(from: .bottom))
        }
    }
}

private struct NoteEditorTitle: ViewModifier {
    let title: String?

    func body(content: Content) -> some View {
        if let title {
            content.navigationTitle(title)
        } else {
            content
        }
    }
}

struct NoteEditorContent: View {
    @Environment(\.palette) private var palette
    @Bindable var model: NoteEditorModel
    /// Optional host action for the duplicate warning. A nil callback uses
    /// the shared Browse launcher so the affordance remains actionable.
    var onShowDuplicates: (([NoteID]) -> Void)? = nil
    /// Manual overrides; otherwise the notetype's `collapsed` flag rules.
    @State private var manuallyExpanded: Set<Int> = []
    @State private var manuallyCollapsed: Set<Int> = []
    @State private var tagEntry = ""

    var body: some View {
        Form {
            if let warning = model.duplicateWarning {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.warning)
                        Text(warning)
                            .amgiFont(.caption)
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Button("Show Duplicates") {
                            if let onShowDuplicates {
                                onShowDuplicates(model.duplicateNoteIDs)
                            } else if let query = model.duplicateQuery {
                                BrowseLauncher.shared.launch(query: query)
                            }
                        }
                        .buttonStyle(.borderless)
                        .disabled(model.duplicateNoteIDs.isEmpty)
                        .accessibilityLabel("Show duplicate notes")
                        .accessibilityHint("Reveals the matching notes in Browse")
                    }
                }
            }
            Section("Fields") {
                ForEach(Array(model.fieldNames.enumerated()), id: \.offset) { index, name in
                    fieldRow(index: index, name: name)
                }
            }

            Section("Tags") {
                let parsed = model.tags.split(separator: " ").map(String.init).filter { !$0.isEmpty }
                if !parsed.isEmpty {
                    TagPillsView(tags: parsed) { removed in
                        model.tags = parsed.filter { $0 != removed }.joined(separator: " ")
                    }
                    .padding(.bottom, 2)
                }
                HStack(spacing: 10) {
                    TextField("Add a tag", text: $tagEntry)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.done)
                        .onSubmit { addTag(tagEntry) }
                        .onChange(of: tagEntry) { _, value in
                            Task { await model.refreshTagCompletions(matching: value) }
                        }
                    Button("Add") { addTag(tagEntry) }
                        .buttonStyle(.bordered)
                        .disabled(tagEntry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if parsed.isEmpty {
                    Text("Tags help group related notes and make them easier to find.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                if !model.tagCompletions.isEmpty, !tagEntry.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(model.tagCompletions.prefix(10), id: \.self) { completion in
                                Button(displayTagName(completion)) {
                                    addTag(completion)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help(completion)
                            }
                        }
                    }
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .task(id: model.fieldValues.first) {
            await model.refreshDuplicateWarning()
        }
    }

    @ViewBuilder
    private func fieldRow(index: Int, name: String) -> some View {
        let field = index < model.fieldConfigs.count ? model.fieldConfigs[index] : nil
        let defaultCollapsed = field?.config.collapsed ?? false
        let isCollapsed: Bool = manuallyExpanded.contains(index)
            ? false
            : (manuallyCollapsed.contains(index) ? true : defaultCollapsed)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name)
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
                Spacer(minLength: 4)
                Button(isCollapsed ? "Expand" : "Collapse") {
                    if isCollapsed {
                        manuallyCollapsed.remove(index)
                        manuallyExpanded.insert(index)
                    } else {
                        manuallyExpanded.remove(index)
                        manuallyCollapsed.insert(index)
                    }
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
            if !isCollapsed {
                RichNoteFieldEditor(
                    htmlText: $model[fieldAt: index],
                    fieldIndex: index
                )
            } else {
                Text(fieldPreview(model[fieldAt: index]))
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textTertiary)
                    .lineLimit(1)
            }
        }
    }

    private func fieldPreview(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func addTag(_ value: String) {
        let tag = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty, !tag.contains(where: { $0.isWhitespace }) else { return }
        var tags = model.tags.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tags.contains(tag) else {
            tagEntry = ""
            return
        }
        tags.append(tag)
        model.tags = tags.joined(separator: " ")
        tagEntry = ""
    }
}

#if DEBUG
#Preview {
    let model = NoteEditorModel(note: NoteRecord(
        id: NoteID(1), guid: "g1", mid: NotetypeID(1), mod: 0, flds: "", sfld: "", csum: 0
    ))
    model.fieldNames = ["Front", "Back"]
    model.fieldValues = ["안녕하세요", "Hello"]
    model.tags = "vocab korean"
    return NavigationStack {
        NoteEditorContent(model: model)
            .navigationTitle("Edit Note")
            .navigationBarTitleDisplayMode(.inline)
    }
}
#endif
