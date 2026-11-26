import AmgiAppCore
import Foundation

/// The wire protocol a provider speaks. Almost every third-party service
/// (OpenRouter, Groq, Mistral, DeepSeek, Together, xAI, Gemini's compat
/// endpoint, Ollama, LM Studio, vLLM…) offers OpenAI's Chat Completions
/// shape, so that is the default for a custom provider.
enum CloudWireFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    /// `POST {base}/chat/completions`, `GET {base}/models`, Bearer auth.
    case chatCompletions
    /// OpenAI's newer `POST {base}/responses`, Bearer auth.
    case responses
    /// Anthropic's `POST {base}/messages`, `x-api-key` auth.
    case anthropicMessages

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chatCompletions: L10n.text("OpenAI-compatible (Chat Completions)")
        case .responses: L10n.text("OpenAI Responses")
        case .anthropicMessages: L10n.text("Anthropic-compatible (Messages)")
        }
    }
}

/// Where and how one request goes: resolved from the provider when a
/// conversation is built, so the request code never looks anything up.
struct CloudEndpoint: Sendable, Hashable {
    let format: CloudWireFormat
    /// The API root, without a trailing slash: `https://api.openai.com/v1`.
    let baseURL: URL

    var inferenceURL: URL {
        switch format {
        case .chatCompletions: baseURL.appending(path: "chat/completions")
        case .responses: baseURL.appending(path: "responses")
        case .anthropicMessages: baseURL.appending(path: "messages")
        }
    }

    var modelsURL: URL { baseURL.appending(path: "models") }

    static let openAI = CloudEndpoint(format: .responses, baseURL: URL(string: "https://api.openai.com/v1")!)
    static let anthropic = CloudEndpoint(format: .anthropicMessages, baseURL: URL(string: "https://api.anthropic.com/v1")!)

    /// The built-in providers' fixed endpoints, or a custom provider's
    /// saved one. A custom provider that was removed resolves to nil.
    static func resolve(_ provider: AssistantProvider) -> CloudEndpoint? {
        switch provider {
        case .apple: nil
        case .chatGPT, .openAI: .openAI
        case .anthropic: .anthropic
        case .custom(let id): CustomProviderConfig.saved(id).map(\.endpoint)
        }
    }
}

/// A provider the user added by hand: any service that speaks one of the
/// ``CloudWireFormat``s. The key, if any, lives in the keychain; this holds
/// only what the UI shows and where requests go.
struct CustomProviderConfig: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var baseURL: URL
    var format: CloudWireFormat
    /// Model IDs typed by the user, for services without a `/models` list
    /// or to pin a few. Merged ahead of whatever the service lists.
    var manualModels: [String]
    /// What a model accepts when the service doesn't say: the switches in
    /// the provider form. Images and tools default on (most chat models
    /// today), PDFs off (few compatible servers take a `file` part).
    var fallback: ModelCapabilities

    static let defaultFallback = ModelCapabilities(images: true, pdfs: false, tools: true)

    init(
        id: String = UUID().uuidString, name: String, baseURL: URL, format: CloudWireFormat = .chatCompletions,
        manualModels: [String] = [], fallback: ModelCapabilities = Self.defaultFallback
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.format = format
        self.manualModels = manualModels
        self.fallback = fallback
    }

    private enum CodingKeys: String, CodingKey { case id, name, baseURL, format, manualModels, fallback }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        baseURL = try container.decode(URL.self, forKey: .baseURL)
        format = try container.decodeIfPresent(CloudWireFormat.self, forKey: .format) ?? .chatCompletions
        manualModels = try container.decodeIfPresent([String].self, forKey: .manualModels) ?? []
        fallback = (try container.decodeIfPresent(ModelCapabilities.self, forKey: .fallback) ?? ModelCapabilities())
            .filling(from: Self.defaultFallback)
    }

    var provider: AssistantProvider { .custom(id) }
    var endpoint: CloudEndpoint { CloudEndpoint(format: format, baseURL: baseURL) }

    // MARK: Validation

    enum ValidationError: LocalizedError, Equatable {
        case missingName
        case invalidURL
        case insecureURL

        var errorDescription: String? {
            switch self {
            case .missingName: L10n.text("Give the provider a name.")
            case .invalidURL: L10n.text("Enter the API's base URL, like https://api.example.com/v1.")
            case .insecureURL: L10n.text("Use https. Plain http is allowed only for a server on this device or your local network.")
            }
        }
    }

    /// Normalizes what the user typed: trims, adds `https://` when no scheme
    /// is given, drops a trailing slash and a pasted `/chat/completions`,
    /// `/responses`, `/messages` or `/models` suffix.
    static func normalizedBaseURL(_ input: String) throws -> URL {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ValidationError.invalidURL }
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        for suffix in ["/chat/completions", "/responses", "/messages", "/models"] where text.lowercased().hasSuffix(suffix) {
            text.removeLast(suffix.count)
            break
        }
        guard let components = URLComponents(string: text), let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty, components.query == nil,
              let url = components.url else { throw ValidationError.invalidURL }
        switch scheme {
        case "https": return url
        case "http" where isLocal(host): return url
        case "http": throw ValidationError.insecureURL
        default: throw ValidationError.invalidURL
        }
    }

    /// Loopback, `.local` and private-range hosts: Ollama, LM Studio, a box
    /// on the LAN. Matches what App Transport Security's local-networking
    /// exception lets through.
    static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
        if host.contains(":") {
            // IPv6: loopback, link-local, unique-local.
            return host == "::1" || host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd")
        }
        // An unqualified name ("mybox") only resolves on the local network.
        if !host.contains(".") { return true }
        let octets = host.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): return true
        case (172, let b): return (16...31).contains(b)
        default: return false
        }
    }

    /// "a, b\nc" → ["a", "b", "c"], deduplicated in order.
    static func parseModels(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    // MARK: Persistence

    static let defaultsKey = "assistant.customProviders"

    /// Every saved custom provider, in the order they were added. Readable
    /// from any thread: error text and request building look names up.
    static func all(_ defaults: UserDefaults = .standard) -> [CustomProviderConfig] {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode([CustomProviderConfig].self, from: $0) } ?? []
    }

    static func saved(_ id: String, _ defaults: UserDefaults = .standard) -> CustomProviderConfig? {
        all(defaults).first { $0.id == id }
    }

    static func save(_ list: [CustomProviderConfig], _ defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(list), forKey: defaultsKey)
    }
}

/// Starting points for the add sheet. Only prefill: every field stays
/// editable, and nothing here is special-cased anywhere else.
struct CustomProviderPreset: Identifiable, Hashable, Sendable {
    let name: String
    let baseURL: String
    var format: CloudWireFormat = .chatCompletions
    var needsKey = true
    var keysURL: String?
    var id: String { name }

    static let all: [CustomProviderPreset] = [
        .init(name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1", keysURL: "https://openrouter.ai/keys"),
        .init(name: "Google Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", keysURL: "https://aistudio.google.com/apikey"),
        .init(name: "Mistral", baseURL: "https://api.mistral.ai/v1", keysURL: "https://console.mistral.ai/api-keys"),
        .init(name: "Groq", baseURL: "https://api.groq.com/openai/v1", keysURL: "https://console.groq.com/keys"),
        .init(name: "DeepSeek", baseURL: "https://api.deepseek.com/v1", keysURL: "https://platform.deepseek.com/api_keys"),
        .init(name: "xAI", baseURL: "https://api.x.ai/v1", keysURL: "https://console.x.ai"),
        .init(name: "Together AI", baseURL: "https://api.together.xyz/v1", keysURL: "https://api.together.ai/settings/api-keys"),
        .init(name: "Ollama", baseURL: "http://localhost:11434/v1", needsKey: false),
        .init(name: "LM Studio", baseURL: "http://localhost:1234/v1", needsKey: false),
    ]
}
