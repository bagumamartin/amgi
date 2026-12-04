import AmgiAppCore
import Foundation

/// What a request can carry beyond plain text.
enum ModelInput: String, Codable, CaseIterable, Sendable {
    case images
    case pdfs
    case tools
    case audio

    /// Shown when a model turned the input down.
    var leftOutNote: String {
        switch self {
        case .images: L10n.text("This model doesn't take images, so they were left out.")
        case .pdfs: L10n.text("This model doesn't take PDFs, so they were left out.")
        case .tools: L10n.text("This model can't use tools, so it answered without reading or changing your collection.")
        case .audio: L10n.text("This model doesn't take audio, so card audio was left out.")
        }
    }
}

/// What one model accepts. `nil` means the service didn't say.
struct ModelCapabilities: Codable, Hashable, Sendable {
    var images: Bool?
    var pdfs: Bool?
    var tools: Bool?
    var audio: Bool?

    subscript(input: ModelInput) -> Bool? {
        get {
            switch input {
            case .images: images
            case .pdfs: pdfs
            case .tools: tools
            case .audio: audio
            }
        }
        set {
            switch input {
            case .images: images = newValue
            case .pdfs: pdfs = newValue
            case .tools: tools = newValue
            case .audio: audio = newValue
            }
        }
    }

    var isEmpty: Bool { images == nil && pdfs == nil && tools == nil && audio == nil }

    /// Fills what this leaves unknown from `fallback`.
    func filling(from fallback: ModelCapabilities) -> ModelCapabilities {
        ModelCapabilities(
            images: images ?? fallback.images, pdfs: pdfs ?? fallback.pdfs,
            tools: tools ?? fallback.tools, audio: audio ?? fallback.audio
        )
    }

    static let all = ModelCapabilities(images: true, pdfs: true, tools: true, audio: true)
    static let none = ModelCapabilities(images: false, pdfs: false, tools: false, audio: false)

    // MARK: Reading what services publish

    /// There is no standard for this in OpenAI-compatible `/models`; these
    /// are the shapes services actually use:
    /// - OpenRouter: `architecture.input_modalities` (`image`, `file`) and
    ///   `supported_parameters` (`tools`).
    /// - xAI and others: top-level `input_modalities` / `modalities`.
    /// - Mistral: `capabilities: { vision, function_calling }`.
    /// - LM Studio's native list: `type: "vlm"` and `capabilities: ["tool_use"]`.
    /// - Ollama's `/api/show`: `capabilities: ["vision", "tools"]`.
    static func parse(_ entry: [String: Any]) -> ModelCapabilities {
        var result = ModelCapabilities()
        let modalities = ((entry["architecture"] as? [String: Any])?["input_modalities"] as? [String])
            ?? (entry["input_modalities"] as? [String])
            ?? (entry["modalities"] as? [String])
        if let modalities = modalities?.map({ $0.lowercased() }) {
            result.images = modalities.contains("image")
            result.pdfs = modalities.contains("file") || modalities.contains("pdf") || modalities.contains("document")
            result.audio = modalities.contains("audio")
        }
        if let parameters = entry["supported_parameters"] as? [String] {
            result.tools = parameters.contains("tools")
        }
        if let flags = entry["capabilities"] as? [String: Any] {
            if let vision = flags["vision"] as? Bool { result.images = vision }
            if let tools = flags["function_calling"] as? Bool { result.tools = tools }
        } else if let list = (entry["capabilities"] as? [String])?.map({ $0.lowercased() }) {
            // Ollama lists what it has; a list without "vision" is a no.
            result.images = list.contains("vision")
            result.tools = list.contains("tools") || list.contains("tool_use")
        }
        if let type = (entry["type"] as? String)?.lowercased(), type == "vlm" || type == "llm" {
            result.images = result.images ?? (type == "vlm")
        }
        return result
    }

    // MARK: Learning from rejections

    /// Which input a 4xx turned down, if its message says so plainly.
    /// Only inputs the request carried count, so an unrelated 400 never
    /// marks a model down. Matches OpenRouter's "No endpoints found that
    /// support image input / tool use", Ollama's "does not support tools",
    /// vLLM's and llama.cpp's multimodal refusals.
    static func rejectedInput(status: Int, message: String?, sent: Set<ModelInput>) -> ModelInput? {
        guard [400, 404, 415, 422].contains(status), let text = message?.lowercased(), !text.isEmpty else { return nil }
        let refuses = ["not support", "doesn't support", "does not support", "unsupported", "no endpoints found", "not supported",
                       "not a multimodal", "not enabled", "only supports text", "cannot", "can't", "invalid"]
        guard refuses.contains(where: text.contains) else { return nil }
        let mentions: [(ModelInput, [String])] = [
            (.audio, ["audio", "input_audio"]),
            (.images, ["image", "vision", "multimodal", "image_url"]),
            (.pdfs, ["pdf", "file", "document"]),
            (.tools, ["tool", "function"]),
        ]
        return mentions.first { input, words in sent.contains(input) && words.contains(where: text.contains) }?.0
    }
}

/// Native capability probes for local servers, whose OpenAI-compatible
/// lists carry nothing. Only tried against hosts on this device or the
/// LAN, and every failure just leaves the model unknown.
enum LocalCapabilityProbe {
    /// `http://localhost:11434/v1` → `http://localhost:11434`.
    static func serverRoot(_ base: URL) -> URL? {
        guard base.lastPathComponent == "v1" else { return nil }
        return base.deletingLastPathComponent()
    }

    static func probe(_ base: URL, models: [String]) async -> [String: ModelCapabilities] {
        guard let host = base.host(), CustomProviderConfig.isLocal(host), let root = serverRoot(base) else { return [:] }
        if let lmStudio = await lmStudio(root), !lmStudio.isEmpty { return lmStudio }
        return await ollama(root, models: models)
    }

    /// LM Studio: one `GET /api/v0/models` lists every model's `type`.
    private static func lmStudio(_ root: URL) async -> [String: ModelCapabilities]? {
        var request = URLRequest(url: root.appending(path: "api/v0/models"))
        request.timeoutInterval = 5
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entries = json["data"] as? [[String: Any]] else { return nil }
        var result: [String: ModelCapabilities] = [:]
        for entry in entries {
            guard let id = entry["id"] as? String else { continue }
            let capabilities = ModelCapabilities.parse(entry)
            if !capabilities.isEmpty { result[id] = capabilities }
        }
        return result
    }

    /// Ollama: `POST /api/show` per model, a few at a time.
    private static func ollama(_ root: URL, models: [String]) async -> [String: ModelCapabilities] {
        await withTaskGroup(of: (String, ModelCapabilities?).self) { group in
            for model in models.prefix(40) {
                group.addTask {
                    var request = URLRequest(url: root.appending(path: "api/show"))
                    request.httpMethod = "POST"
                    request.timeoutInterval = 5
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model])
                    guard let (data, response) = try? await URLSession.shared.data(for: request),
                          (response as? HTTPURLResponse)?.statusCode == 200,
                          let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                          json["capabilities"] != nil else { return (model, nil) }
                    return (model, ModelCapabilities.parse(json))
                }
            }
            var result: [String: ModelCapabilities] = [:]
            for await (model, capabilities) in group {
                if let capabilities, !capabilities.isEmpty { result[model] = capabilities }
            }
            return result
        }
    }
}
