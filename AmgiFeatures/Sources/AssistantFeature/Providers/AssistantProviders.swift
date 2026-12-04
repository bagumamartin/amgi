import AmgiAppCore
import Foundation
import Observation

/// Where a reply is generated.
///
/// Encoded as its raw value (`"anthropic"`, `"custom.<id>"`), so stored
/// selections, model catalogs and consent records written before custom
/// providers existed decode unchanged.
enum AssistantProvider: Hashable, Identifiable, Sendable, Codable, RawRepresentable {
    /// Apple's on-device model. Private, free, text only.
    case apple
    /// The user's ChatGPT plan, through Sign in with ChatGPT.
    case chatGPT
    /// An OpenAI Platform API key.
    case openAI
    /// An Anthropic API key.
    case anthropic
    /// A provider the user added: a ``CustomProviderConfig`` by its id.
    case custom(String)

    /// The fixed providers, in menu order. Custom ones come from the store.
    static let builtIn: [AssistantProvider] = [.apple, .chatGPT, .openAI, .anthropic]

    private static let customPrefix = "custom."

    init?(rawValue: String) {
        switch rawValue {
        case "apple": self = .apple
        case "chatGPT": self = .chatGPT
        case "openAI": self = .openAI
        case "anthropic": self = .anthropic
        default:
            guard rawValue.hasPrefix(Self.customPrefix), rawValue.count > Self.customPrefix.count else { return nil }
            self = .custom(String(rawValue.dropFirst(Self.customPrefix.count)))
        }
    }

    var rawValue: String {
        switch self {
        case .apple: "apple"
        case .chatGPT: "chatGPT"
        case .openAI: "openAI"
        case .anthropic: "anthropic"
        case .custom(let id): Self.customPrefix + id
        }
    }

    /// Spelled out rather than synthesized, so the encoding is the raw
    /// string and never the associated-value enum form.
    init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let value = Self(rawValue: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown provider \(raw)"))
        }
        self = value
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var id: String { rawValue }
    var isCloud: Bool { self != .apple }
    var isCustom: Bool { if case .custom = self { true } else { false } }

    var title: String {
        switch self {
        case .apple: L10n.text("Apple Intelligence")
        case .chatGPT: "ChatGPT"
        case .openAI: L10n.text("OpenAI API")
        case .anthropic: "Claude"
        case .custom(let id): CustomProviderConfig.saved(id)?.name ?? L10n.text("Custom provider")
        }
    }

    /// Asset-free mark for menus and rows.
    var systemImage: String {
        switch self {
        case .apple: "apple.intelligence"
        case .chatGPT: "bubble.left.and.text.bubble.right"
        case .openAI: "key"
        case .anthropic: "asterisk"
        case .custom: "server.rack"
        }
    }
}

struct AssistantModel: Codable, Hashable, Identifiable, Sendable {
    let provider: AssistantProvider
    /// The slug the API takes as `model`.
    let slug: String
    let name: String
    var id: String { "\(provider.rawValue):\(slug)" }

    static let onDevice = AssistantModel(provider: .apple, slug: "system", name: L10n.text("Apple Intelligence"))
}

/// Connected AI providers, their models, and the model chats use. Secrets
/// live in the keychain; this holds only what the UI shows.
@MainActor @Observable
final class AssistantProviderStore {
    static let shared = AssistantProviderStore()

    private(set) var selection: AssistantModel
    private(set) var models: [AssistantProvider: [AssistantModel]]
    private(set) var connected: Set<AssistantProvider> = []
    /// Providers the user added, in the order they were added.
    private(set) var customProviders: [CustomProviderConfig] = []
    /// Providers whose cloud consent is recorded (App Store 5.1.2(i)).
    /// Mirror of ``AssistantCloudConsent`` so the UI observes changes.
    private(set) var cloudConsents: Set<AssistantProvider> = []
    private let cloudConsentStore = AssistantCloudConsent.shared
    private(set) var chatGPTEmail: String?
    private(set) var loading: Set<AssistantProvider> = []
    /// What custom providers' models accept, by ``AssistantModel/id``:
    /// what the service listed, and what a rejection taught. Built-in
    /// providers take everything and are never recorded here.
    private(set) var listedCapabilities: [String: ModelCapabilities]
    private(set) var learnedCapabilities: [String: ModelCapabilities]
    var lastError: [AssistantProvider: String] = [:]
    /// The one-time welcome after the first ChatGPT sign-in.
    var showsPlanWelcome = false

    private static let selectionKey = "assistant.model.selection"
    private static let modelsKey = "assistant.model.catalog"
    private static let listedKey = "assistant.model.listedCapabilities"
    private static let learnedKey = "assistant.model.learnedCapabilities"

    private init() {
        let defaults = UserDefaults.standard
        selection = defaults.data(forKey: Self.selectionKey).flatMap { try? JSONDecoder().decode(AssistantModel.self, from: $0) } ?? .onDevice
        models = defaults.data(forKey: Self.modelsKey).flatMap { try? JSONDecoder().decode([AssistantProvider: [AssistantModel]].self, from: $0) } ?? [:]
        listedCapabilities = defaults.data(forKey: Self.listedKey).flatMap { try? JSONDecoder().decode([String: ModelCapabilities].self, from: $0) } ?? [:]
        learnedCapabilities = defaults.data(forKey: Self.learnedKey).flatMap { try? JSONDecoder().decode([String: ModelCapabilities].self, from: $0) } ?? [:]
        reloadConnections()
    }

    /// The model a new turn runs on: the user's pick while its provider is
    /// still connected, else Apple's.
    var effectiveModel: AssistantModel {
        selection.provider == .apple || connected.contains(selection.provider) ? selection : .onDevice
    }

    var hasCloudProvider: Bool { !connected.isEmpty }

    /// Every connected cloud provider in menu order: built-ins, then custom.
    var connectedCloudProviders: [AssistantProvider] {
        (AssistantProvider.builtIn + customProviders.map(\.provider)).filter { $0.isCloud && connected.contains($0) }
    }

    // MARK: Capabilities

    /// What `model` accepts. Apple's takes text only; OpenAI and Anthropic
    /// take everything. A custom provider's model: a rejection it gave
    /// first, then what its service listed, then the provider's switches.
    func capabilities(for model: AssistantModel) -> ModelCapabilities {
        switch model.provider {
        case .apple: return .none
        // Audio is the one input not every first-party model takes: it is
        // tried, and a rejection is remembered per model. Anthropic's
        // Messages API has no audio input at all.
        case .chatGPT, .openAI: return (learnedCapabilities[model.id] ?? ModelCapabilities()).filling(from: .all)
        case .anthropic: return ModelCapabilities(images: true, pdfs: true, tools: true, audio: false)
        case .custom(let id):
            let fallback = customProviders.first { $0.id == id }?.fallback ?? CustomProviderConfig.defaultFallback
            let learned = learnedCapabilities[model.id] ?? ModelCapabilities()
            let listed = listedCapabilities[model.id] ?? ModelCapabilities()
            return learned.filling(from: listed).filling(from: fallback)
        }
    }

    func accepts(_ input: ModelInput, on model: AssistantModel) -> Bool {
        capabilities(for: model)[input] ?? false
    }

    /// Whether the service itself said so (shown as "listed by …" in the UI).
    func isListed(_ input: ModelInput, on model: AssistantModel) -> Bool {
        learnedCapabilities[model.id]?[input] != nil || listedCapabilities[model.id]?[input] != nil
    }

    /// A model turned this input down: never send it to that model again,
    /// until the user refreshes the provider's models.
    func learn(_ model: AssistantModel, rejects input: ModelInput) {
        guard model.provider.isCustom || input == .audio else { return }
        learnedCapabilities[model.id, default: ModelCapabilities()][input] = false
        persistCapabilities()
    }

    private func replaceCapabilities(for provider: AssistantProvider, listed: [String: ModelCapabilities]) {
        let prefix = provider.rawValue + ":"
        listedCapabilities = listedCapabilities.filter { !$0.key.hasPrefix(prefix) }.merging(listed) { $1 }
        learnedCapabilities = learnedCapabilities.filter { !$0.key.hasPrefix(prefix) }
        persistCapabilities()
    }

    private func persistCapabilities() {
        UserDefaults.standard.set(try? JSONEncoder().encode(listedCapabilities), forKey: Self.listedKey)
        UserDefaults.standard.set(try? JSONEncoder().encode(learnedCapabilities), forKey: Self.learnedKey)
    }

    func isConnected(_ provider: AssistantProvider) -> Bool { provider == .apple || connected.contains(provider) }

    func select(_ model: AssistantModel) {
        selection = model
        UserDefaults.standard.set(try? JSONEncoder().encode(model), forKey: Self.selectionKey)
    }

    func reloadConnections() {
        var next: Set<AssistantProvider> = []
        let chatGPT = ChatGPTAuth.storedCredentials
        if chatGPT != nil { next.insert(.chatGPT) }
        chatGPTEmail = chatGPT?.email
        if AssistantKeychain.string(Self.keyAccount(.openAI)) != nil { next.insert(.openAI) }
        if AssistantKeychain.string(Self.keyAccount(.anthropic)) != nil { next.insert(.anthropic) }
        // A custom provider is connected once saved: a local server may
        // need no key at all.
        customProviders = CustomProviderConfig.all()
        next.formUnion(customProviders.map(\.provider))
        connected = next
        let all = AssistantProvider.builtIn + customProviders.map(\.provider)
        cloudConsents = Set(all.filter { cloudConsentStore.hasConsent(for: $0) })
    }

    // MARK: Cloud consent (App Store 5.1.2(i))

    func hasCloudConsent(_ provider: AssistantProvider) -> Bool { cloudConsents.contains(provider) }

    /// Records consent persistently; the engine's gate reads the same store.
    func grantCloudConsent(_ provider: AssistantProvider) {
        cloudConsentStore.grant(provider)
        cloudConsents.insert(provider)
    }

    /// Resets consent for the provider; the next cloud turn asks again.
    func revokeCloudConsent(_ provider: AssistantProvider) {
        cloudConsentStore.revoke(provider)
        cloudConsents.remove(provider)
    }

    // MARK: Connect

    func signInWithChatGPT() async {
        lastError[.chatGPT] = nil
        loading.insert(.chatGPT)
        defer { loading.remove(.chatGPT) }
        do {
            _ = try await ChatGPTAuth.shared.signIn()
            reloadConnections()
            if !UserDefaults.standard.bool(forKey: "assistant.chatgpt.planWelcomed") {
                UserDefaults.standard.set(true, forKey: "assistant.chatgpt.planWelcomed")
                showsPlanWelcome = true
            }
            await refreshModels(.chatGPT, selectFirst: true)
        } catch is CancellationError {
            // Closed the sheet.
        } catch {
            lastError[.chatGPT] = Self.describe(error)
        }
    }

    /// Checks the key by listing models before keeping it.
    func connect(_ provider: AssistantProvider, apiKey: String) async -> Bool {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard provider == .openAI || provider == .anthropic, !key.isEmpty else { return false }
        lastError[provider] = nil
        loading.insert(provider)
        defer { loading.remove(provider) }
        do {
            let list = try await Self.fetchModels(provider, credential: .apiKey(key))
            guard AssistantKeychain.set(key, for: Self.keyAccount(provider)) else {
                lastError[provider] = L10n.text("Couldn't save the key to the keychain.")
                return false
            }
            store(list, for: provider)
            reloadConnections()
            if let first = list.first, selection.provider == .apple { select(first) }
            return true
        } catch {
            lastError[provider] = Self.describe(error)
            return false
        }
    }

    /// Adds or updates a custom provider. Lists the service's models with
    /// the key first; a service without a usable `/models` is accepted when
    /// the user typed model IDs. `apiKey` nil keeps a saved key on edit.
    func saveCustom(_ config: CustomProviderConfig, apiKey: String?) async -> Bool {
        let provider = config.provider
        lastError[provider] = nil
        loading.insert(provider)
        defer { loading.remove(provider) }
        let typedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = typedKey ?? AssistantKeychain.string(Self.keyAccount(provider)) ?? ""
        let list: [AssistantModel]
        let listed: [String: ModelCapabilities]
        do {
            (list, listed) = try await Self.customCatalog(config, credential: .apiKey(key))
        } catch {
            lastError[provider] = Self.describe(error)
            return false
        }
        if typedKey != nil {
            guard AssistantKeychain.set(key.isEmpty ? nil : key, for: Self.keyAccount(provider)) else {
                lastError[provider] = L10n.text("Couldn't save the key to the keychain.")
                return false
            }
        }
        var saved = CustomProviderConfig.all()
        if let index = saved.firstIndex(where: { $0.id == config.id }) { saved[index] = config } else { saved.append(config) }
        CustomProviderConfig.save(saved)
        store(list, for: provider)
        replaceCapabilities(for: provider, listed: listed)
        reloadConnections()
        if let first = list.first, selection.provider == .apple || (selection.provider == provider && !list.contains(selection)) {
            select(first)
        }
        return true
    }

    func hasSavedKey(_ provider: AssistantProvider) -> Bool {
        AssistantKeychain.string(Self.keyAccount(provider)) != nil
    }

    func disconnect(_ provider: AssistantProvider) async {
        switch provider {
        case .apple: return
        case .chatGPT: await ChatGPTAuth.shared.signOut()
        case .openAI, .anthropic: AssistantKeychain.set(nil as String?, for: Self.keyAccount(provider))
        case .custom(let id):
            AssistantKeychain.set(nil as String?, for: Self.keyAccount(provider))
            CustomProviderConfig.save(CustomProviderConfig.all().filter { $0.id != id })
            // A removed provider's consent must not carry over to one
            // added later; the id never repeats, but clear it anyway.
            revokeCloudConsent(provider)
            replaceCapabilities(for: provider, listed: [:])
            lastError[provider] = nil
        }
        models[provider] = nil
        persistModels()
        reloadConnections()
        if selection.provider == provider { select(.onDevice) }
    }

    func refreshModels(_ provider: AssistantProvider, selectFirst: Bool = false) async {
        guard provider.isCloud, connected.contains(provider) else { return }
        loading.insert(provider)
        defer { loading.remove(provider) }
        do {
            let list: [AssistantModel]
            if case .custom(let id) = provider, let config = customProviders.first(where: { $0.id == id }) {
                let catalog = try await Self.customCatalog(config, credential: try await credential(for: provider))
                list = catalog.models
                // A refresh is also how a wrongly learned limit gets undone.
                replaceCapabilities(for: provider, listed: catalog.capabilities)
            } else {
                list = try await Self.fetchModels(provider, credential: try await credential(for: provider))
            }
            store(list, for: provider)
            if selectFirst || (selection.provider == provider && !list.contains(selection)), let first = list.first {
                select(first)
            }
            lastError[provider] = nil
        } catch {
            lastError[provider] = Self.describe(error)
            if case ChatGPTAuthError.notSignedIn = error { reloadConnections() }
        }
    }

    private func store(_ list: [AssistantModel], for provider: AssistantProvider) {
        models[provider] = list
        persistModels()
    }

    private func persistModels() {
        UserDefaults.standard.set(try? JSONEncoder().encode(models), forKey: Self.modelsKey)
    }

    // MARK: Credentials

    enum Credential: Sendable {
        case apiKey(String)
        case bearer(String)
    }

    func credential(for provider: AssistantProvider) async throws -> Credential {
        switch provider {
        case .apple: throw AssistantCloudError.notConnected(provider)
        case .chatGPT: return .bearer(try await ChatGPTAuth.shared.accessToken())
        case .openAI, .anthropic:
            guard let key = AssistantKeychain.string(Self.keyAccount(provider)) else { throw AssistantCloudError.notConnected(provider) }
            return .apiKey(key)
        case .custom:
            guard connected.contains(provider) else { throw AssistantCloudError.notConnected(provider) }
            // Keyless is valid (Ollama, LM Studio); the request then sends
            // no auth header.
            return .apiKey(AssistantKeychain.string(Self.keyAccount(provider)) ?? "")
        }
    }

    private static func keyAccount(_ provider: AssistantProvider) -> String { "apikey.\(provider.rawValue)" }

    // MARK: Model lists

    private static func fetchModels(_ provider: AssistantProvider, credential: Credential) async throws -> [AssistantModel] {
        if case .custom(let id) = provider {
            guard let config = CustomProviderConfig.saved(id) else { throw AssistantCloudError.notConnected(provider) }
            return try await customCatalog(config, credential: credential).models
        }
        var request: URLRequest
        switch provider {
        case .anthropic:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models?limit=100")!)
            if case .apiKey(let key) = credential { request.setValue(key, forHTTPHeaderField: "x-api-key") }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        default:
            request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
            switch credential {
            case .apiKey(let key), .bearer(let key): request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AssistantCloudError.http(status, CloudErrorText.message(in: data)) }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]

        // Sign in with ChatGPT: `models` in the server's order, listable ones.
        if let entries = json["models"] as? [[String: Any]] {
            return entries.compactMap { entry -> AssistantModel? in
                guard let slug = entry["slug"] as? String ?? entry["id"] as? String else { return nil }
                if let visibility = entry["visibility"] as? String, visibility != "list" { return nil }
                return AssistantModel(provider: provider, slug: slug, name: entry["display_name"] as? String ?? slug)
            }
        }
        let entries = json["data"] as? [[String: Any]] ?? []
        if provider == .anthropic {
            return entries.compactMap { entry in
                (entry["id"] as? String).map { AssistantModel(provider: provider, slug: $0, name: entry["display_name"] as? String ?? $0) }
            }
        }
        // A Platform key lists every model the org can call: keep chat models,
        // newest first.
        let excluded = ["audio", "realtime", "tts", "transcribe", "image", "embedding", "moderation", "search", "instruct", "dall-e", "whisper", "davinci", "babbage", "codex", "computer-use"]
        let chat = entries.compactMap { entry -> (String, Double)? in
            guard let id = entry["id"] as? String, id.hasPrefix("gpt-") || id.hasPrefix("o"),
                  !excluded.contains(where: id.contains) else { return nil }
            return (id, entry["created"] as? Double ?? 0)
        }
        return chat.sorted { $0.1 > $1.1 }.map { AssistantModel(provider: provider, slug: $0.0, name: Self.prettyName($0.0)) }
    }

    /// A custom provider's models: the IDs the user typed first, then what
    /// `GET {base}/models` lists (OpenAI's `data[].id`, Anthropic's
    /// `display_name`, Ollama's `models[].name`). A failed or empty list is
    /// fine when the user typed IDs; otherwise its error is the answer.
    static func customCatalog(
        _ config: CustomProviderConfig, credential: Credential
    ) async throws -> (models: [AssistantModel], capabilities: [String: ModelCapabilities]) {
        let provider = config.provider
        let manual = config.manualModels.map { AssistantModel(provider: provider, slug: $0, name: $0) }
        var request = URLRequest(url: config.endpoint.modelsURL)
        request.timeoutInterval = 20
        CloudConversation.authorize(&request, format: config.format, credential: credential)
        var listed: [(model: AssistantModel, capabilities: ModelCapabilities)] = []
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw AssistantCloudError.http(status, CloudErrorText.message(in: data)) }
            listed = parseCatalog(data, provider: provider)
        } catch {
            if manual.isEmpty { throw error }
        }
        let manualSlugs = Set(manual.map(\.slug))
        let all = manual + listed.map(\.model).filter { !manualSlugs.contains($0.slug) }
        guard !all.isEmpty else {
            throw AssistantCloudError.provider(code: nil, message: L10n.text("The service listed no models. Add the model IDs you want to use."))
        }
        var capabilities: [String: ModelCapabilities] = [:]
        for entry in listed where !entry.capabilities.isEmpty { capabilities[entry.model.id] = entry.capabilities }
        // Local servers say nothing in the compatible list; ask natively.
        let unknown = all.filter { capabilities[$0.id] == nil }.map(\.slug)
        if !unknown.isEmpty {
            for (slug, probed) in await LocalCapabilityProbe.probe(config.baseURL, models: unknown) {
                capabilities[AssistantModel(provider: provider, slug: slug, name: slug).id] = probed
            }
        }
        return (all, capabilities)
    }

    nonisolated static func parseModelList(_ data: Data, provider: AssistantProvider) -> [AssistantModel] {
        parseCatalog(data, provider: provider).map(\.model)
    }

    nonisolated static func parseCatalog(_ data: Data, provider: AssistantProvider) -> [(model: AssistantModel, capabilities: ModelCapabilities)] {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let entries = (json["data"] as? [[String: Any]]) ?? (json["models"] as? [[String: Any]]) ?? []
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard let slug = (entry["id"] as? String) ?? (entry["name"] as? String) ?? (entry["model"] as? String),
                  !slug.isEmpty, seen.insert(slug).inserted else { return nil }
            let name = (entry["display_name"] as? String) ?? (entry["name"] as? String).flatMap { $0 == slug ? nil : $0 } ?? slug
            return (AssistantModel(provider: provider, slug: slug, name: name), ModelCapabilities.parse(entry))
        }
    }

    /// "gpt-5.1-mini" → "GPT-5.1 Mini".
    private static func prettyName(_ slug: String) -> String {
        var parts = slug.split(separator: "-").map(String.init)
        guard !parts.isEmpty else { return slug }
        var head = parts.removeFirst()
        if head == "gpt", !parts.isEmpty { head = "GPT-" + parts.removeFirst() }
        return ([head] + parts.map { $0.prefix(1).uppercased() + $0.dropFirst() }).joined(separator: " ")
    }

    static func describe(_ error: any Error) -> String {
        (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
