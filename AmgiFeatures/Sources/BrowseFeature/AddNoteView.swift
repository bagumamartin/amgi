package import SwiftUI
import AmgiUI
package import AnkiKit
import AmgiTheme

/// Add Note container: owns the modal chrome (navigation, toolbar, dismissal)
/// and drives an `AddNoteModel` for deck/notetype loading and the note write.
/// The form itself is `AddNoteContent`, bound to the model.
package struct AddNoteView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: AddNoteModel
    @State private var editingSession = NoteFieldEditingSession()
    @State private var showAddedConfirmation = false
    @State private var parkedAddDraft: NoteComposerDraft?
    @State private var showParkedDraftPrompt = false
    private let initialDraft: AddNoteDraft?
    private let composerDraft: NoteComposerDraft?
    @State private var sessionDraftID: UUID
    let onSave: () -> Void

    package init(
        preselectedDeckId: DeckID? = nil,
        initialDraft: AddNoteDraft? = nil,
        onSave: @escaping () -> Void
    ) {
        self.init(
            preselectedDeckId: preselectedDeckId,
            initialDraft: initialDraft,
            composerDraft: nil,
            onSave: onSave
        )
    }

    init(
        preselectedDeckId: DeckID? = nil,
        initialDraft: AddNoteDraft? = nil,
        composerDraft: NoteComposerDraft?,
        onSave: @escaping () -> Void
    ) {
        let resolved = preselectedDeckId
            ?? composerDraft?.deckID.map { DeckID($0) }
            ?? initialDraft?.deckID.map { DeckID($0) }
        _model = State(initialValue: AddNoteModel(preselectedDeckId: resolved, initialDraft: initialDraft))
        self.initialDraft = initialDraft
        self.composerDraft = composerDraft
        _sessionDraftID = State(initialValue: composerDraft?.id ?? UUID())
        self.onSave = onSave
    }

    package var body: some View {
        NavigationStack {
            AddNoteContent(model: model)
                .navigationTitle("Add Note")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .modifier(NoteFieldFormatChrome(session: editingSession))
                .modifier(NoteFieldMediaBridge(session: editingSession))
                .overlay { addedToast }
                .task { await bootstrap() }
                .onChange(of: model.fieldValues) { _, values in
                    editingSession.clozeFields = values
                    persistAddDraft()
                }
                .onChange(of: model.isClozeNotetype) { _, isCloze in
                    editingSession.showsClozeTools = isCloze
                }
                .onChange(of: model.tags) { _, _ in persistAddDraft() }
                .onChange(of: model.selectedDeckId) { _, _ in persistAddDraft() }
                .onChange(of: model.selectedNotetypeId) { _, _ in persistAddDraft() }
                #if os(macOS)
                .onExitCommand { requestDismiss() }
                #endif
                .confirmationDialog(
                    "Unfinished note",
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
                    Text("You have a draft for this deck. Resume it, or start a new note — the draft stays in Drafts until you add it or delete it.")
                }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { cancelNote() }
                .keyboardShortcut(.cancelAction)
                .disabled(!model.hasFieldContent || model.isSaving)
        }
        ToolbarItem(placement: .confirmationAction) {
            if showsDone {
                Button("Done") { requestDismiss() }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Add") {
                    Task {
                        if await model.save() {
                            NoteComposerDraftStore.deleteAdd(id: sessionDraftID)
                            sessionDraftID = UUID()
                            onSave()
                            model.resetForNextNote()
                            withAnimation(AmgiMotion.momentum) { showAddedConfirmation = true }
                            try? await Task.sleep(for: .seconds(1.5))
                            withAnimation(AmgiMotion.standard) { showAddedConfirmation = false }
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isSaving || !model.hasFieldContent)
            }
        }
    }

    /// After a note is added and before anything new is typed, the confirm
    /// button reads "Done" and dismisses; typing the next note brings "Add"
    /// back.
    private var showsDone: Bool {
        model.addedCount > 0 && !model.hasFieldContent && !model.isSaving
    }

    /// Cancel discards what was typed (and its draft) and closes the sheet.
    private func cancelNote() {
        NoteComposerDraftStore.deleteAdd(id: sessionDraftID)
        sessionDraftID = UUID()
        model.resetForNextNote()
        requestDismiss()
    }

    private func persistAddDraft() {
        if model.hasFieldContent {
            var draft = model.makeDraft()
            draft.id = sessionDraftID
            draft.updatedAt = Date()
            NoteComposerDraftStore.saveAdd(draft)
        } else {
            NoteComposerDraftStore.deleteAdd(id: sessionDraftID)
        }
    }

    private func requestDismiss() {
        dismiss()
    }

    private func bootstrap() async {
        await model.loadData()
        if let composerDraft {
            model.applyDraft(composerDraft)
            sessionDraftID = composerDraft.id
        } else if initialDraft == nil, model.wasOpenedOnADeck,
                  let existing = NoteComposerDraftStore.addDrafts(inDeckIDs: [model.selectedDeckId.rawValue]).first {
            parkedAddDraft = existing
            sessionDraftID = UUID()
            showParkedDraftPrompt = true
        }
        editingSession.showsClozeTools = model.isClozeNotetype
        editingSession.clozeFields = model.fieldValues
    }

    private func resumeParkedDraft() {
        guard let parkedAddDraft else { return }
        sessionDraftID = parkedAddDraft.id
        model.applyDraft(parkedAddDraft)
        editingSession.clozeFields = model.fieldValues
        self.parkedAddDraft = nil
    }

    private func startNewLeavingParkedDraft() {
        parkedAddDraft = nil
        sessionDraftID = UUID()
        model.resetForNextNote()
    }

    @ViewBuilder
    private var addedToast: some View {
        if showAddedConfirmation {
            VStack {
                Spacer()
                Text("Added")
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

// MARK: - AddNoteContent

struct AddNoteContent: View {
    @Environment(\.palette) private var palette
    @Bindable var model: AddNoteModel

    var body: some View {
        Form {
            Section("Deck") {
                Picker("Deck", selection: $model.selectedDeckId) {
                    ForEach(model.decks) { deck in
                        Text(deck.name).tag(deck.id)
                    }
                }
            }

            Section("Note Type") {
                Picker("Type", selection: $model.selectedNotetypeId) {
                    ForEach(model.notetypeNames, id: \.id) { entry in
                        Text(entry.name).tag(entry.id)
                    }
                }
                .onChange(of: model.selectedNotetypeId) {
                    Task { await model.loadFields() }
                }
            }

            Section("Fields") {
                ForEach(Array(model.fieldNames.enumerated()), id: \.offset) { index, name in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(name)
                                .amgiFont(.caption)
                                .foregroundStyle(palette.textSecondary)
                            Spacer(minLength: 4)
                            Button {
                                model.setSticky(!(index < model.stickyFields.count ? model.stickyFields[index] : false), at: index)
                            } label: {
                                Image(systemName: (index < model.stickyFields.count && model.stickyFields[index]) ? "pin.fill" : "pin")
                                    .amgiFont(.caption)
                                    .foregroundStyle((index < model.stickyFields.count && model.stickyFields[index]) ? palette.accent : palette.textTertiary)
                            }
                            .buttonStyle(.plain)
                            .help("Pin field (kept for the next note)")
                            .accessibilityLabel("Pin \(name) for next note")
                        }
                        RichNoteFieldEditor(
                            htmlText: $model[fieldAt: index],
                            fieldIndex: index,
                            focusGeneration: model.fieldFocusGeneration
                        )
                    }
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
                TextField("Tags", text: $model.tags, prompt: Text("space-separated"))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }

            if let errorMessage = model.errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(palette.danger)
                        .amgiFont(.caption)
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
    }
}

#if DEBUG
#Preview {
    let model = AddNoteModel()
    model.decks = [.sample, .filtered]
    model.selectedDeckId = DeckInfo.sample.id
    model.notetypeNames = [(NotetypeID(1), "Basic"), (NotetypeID(2), "Cloze")]
    model.selectedNotetypeId = NotetypeID(1)
    model.fieldNames = ["Front", "Back"]
    model.fieldValues = ["안녕하세요", "Hello"]
    model.tags = "vocab korean"
    return NavigationStack {
        AddNoteContent(model: model)
            .navigationTitle("Add Note")
            .navigationBarTitleDisplayMode(.inline)
    }
}
#endif
