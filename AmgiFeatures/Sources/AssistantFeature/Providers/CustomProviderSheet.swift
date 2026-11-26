import AmgiAppCore
import AmgiTheme
import AmgiUI
import SwiftUI

/// Adds or edits a provider by base URL: any service that speaks OpenAI's
/// Chat Completions (most of them), OpenAI Responses, or Anthropic
/// Messages. Saving lists the service's models with the key first, so a
/// typo'd URL or key fails here rather than mid-chat.
struct CustomProviderSheet: View {
    let existing: CustomProviderConfig?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    private var store: AssistantProviderStore { .shared }

    @State private var draftID = UUID().uuidString
    @State private var name = ""
    @State private var baseURL = ""
    @State private var format: CloudWireFormat = .chatCompletions
    @State private var apiKey = ""
    @State private var models = ""
    @State private var keysURL: URL?
    @State private var acceptsImages = CustomProviderConfig.defaultFallback.images ?? true
    @State private var acceptsPDFs = CustomProviderConfig.defaultFallback.pdfs ?? false
    @State private var usesTools = CustomProviderConfig.defaultFallback.tools ?? true
    @State private var validation: String?
    @FocusState private var focused: Field?

    private enum Field { case name, url, key, models }

    private var provider: AssistantProvider { .custom(existing?.id ?? draftID) }
    private var isEditing: Bool { existing != nil }
    private var hasSavedKey: Bool { isEditing && store.hasSavedKey(provider) }

    var body: some View {
        NavigationStack {
            Form {
                if !isEditing {
                    Section {
                        Menu {
                            ForEach(CustomProviderPreset.all) { preset in
                                Button(preset.name) { apply(preset) }
                            }
                        } label: {
                            Label("Start from a Preset", systemImage: "list.bullet")
                        }
                    } footer: {
                        Text("Presets only fill in the address. Any service with an OpenAI-compatible API works.")
                    }
                }

                Section("Provider") {
                    TextField("Name", text: $name, prompt: Text("My provider"))
                        .focused($focused, equals: .name)
                    TextField("Base URL", text: $baseURL, prompt: Text("https://api.example.com/v1"))
                        .focused($focused, equals: .url)
                        .textContentType(.URL)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    Picker("API Format", selection: $format) {
                        ForEach(CloudWireFormat.allCases) { Text($0.title).tag($0) }
                    }
                }

                Section {
                    SecureField(hasSavedKey ? "Saved — leave blank to keep" : "API key (optional for local servers)", text: $apiKey)
                        .focused($focused, equals: .key)
                        .textContentType(.password)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                } header: {
                    Text("API Key")
                } footer: {
                    VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                        Text("Stored in this device's keychain and sent only to this address.")
                        if let keysURL { Link("Create a key", destination: keysURL) }
                    }
                }

                Section {
                    TextField("Model IDs", text: $models, prompt: Text("Optional, comma-separated"), axis: .vertical)
                        .focused($focused, equals: .models)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .lineLimit(1...4)
                } header: {
                    Text("Models")
                } footer: {
                    Text("Ijuka lists the service's models automatically. Add IDs here to pin favourites, or when the service has no model list.")
                }

                Section {
                    Toggle("Images", isOn: $acceptsImages)
                    Toggle("PDFs", isOn: $acceptsPDFs)
                    Toggle("Tools", isOn: $usesTools)
                } header: {
                    Text("What Models Accept")
                } footer: {
                    Text("Used when the service doesn't say. OpenRouter, Mistral, Ollama and LM Studio report this per model, and that wins. If a model turns something down, Ijuka stops sending it to that model; Refresh Models resets this.")
                }

                if let message = validation ?? store.lastError[provider] {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(palette.warning)
                    }
                }
            }
            .navigationTitle(isEditing ? "Edit Provider" : "Add a Provider")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if store.loading.contains(provider) {
                        ProgressView()
                    } else {
                        Button("Save", action: save)
                            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || baseURL.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .onAppear(perform: load)
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }

    private func load() {
        guard let existing else { focused = .name; return }
        name = existing.name
        baseURL = existing.baseURL.absoluteString
        format = existing.format
        models = existing.manualModels.joined(separator: ", ")
        acceptsImages = existing.fallback.images ?? true
        acceptsPDFs = existing.fallback.pdfs ?? false
        usesTools = existing.fallback.tools ?? true
    }

    private func apply(_ preset: CustomProviderPreset) {
        name = preset.name
        baseURL = preset.baseURL
        format = preset.format
        keysURL = preset.keysURL.flatMap(URL.init(string:))
        validation = nil
        focused = preset.needsKey ? .key : .models
    }

    private func save() {
        validation = nil
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            validation = CustomProviderConfig.ValidationError.missingName.errorDescription
            return
        }
        let url: URL
        do {
            url = try CustomProviderConfig.normalizedBaseURL(baseURL)
        } catch {
            validation = AssistantProviderStore.describe(error)
            return
        }
        let config = CustomProviderConfig(
            id: existing?.id ?? draftID, name: trimmedName, baseURL: url, format: format,
            manualModels: CustomProviderConfig.parseModels(models),
            fallback: ModelCapabilities(images: acceptsImages, pdfs: acceptsPDFs, tools: usesTools)
        )
        // Blank on edit keeps the saved key; blank on add means keyless.
        let key: String? = apiKey.isEmpty && isEditing ? nil : apiKey
        Task { if await store.saveCustom(config, apiKey: key) { dismiss() } }
    }
}
