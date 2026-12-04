import Foundation
import Testing
@testable import AssistantFeature

@Suite("Custom AI providers")
struct CustomProviderTests {
    private let endpoint = CloudEndpoint(format: .chatCompletions, baseURL: URL(string: "https://llm.example.com/v1")!)
    private let image = AssistantAttachment(id: UUID(), kind: .image, name: "p.jpg", data: Data([1, 2, 3]), mimeType: "image/jpeg", thumbnail: nil)

    private func model() -> AssistantModel {
        AssistantModel(provider: .custom("abc"), slug: "llama-x", name: "Llama X")
    }

    private func body(_ conversation: CloudConversation, _ credential: AssistantProviderStore.Credential) throws -> JSONValue {
        let request = try conversation.request(credential)
        return try #require(request.httpBody.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) })
    }

    // MARK: Identity and persistence

    @Test("raw values round-trip, and stored built-in values decode unchanged")
    func rawValues() throws {
        for provider in AssistantProvider.builtIn + [.custom("1F2E")] {
            #expect(AssistantProvider(rawValue: provider.rawValue) == provider)
            let data = try JSONEncoder().encode(provider)
            #expect(try JSONDecoder().decode(AssistantProvider.self, from: data) == provider)
        }
        #expect(try JSONDecoder().decode(AssistantProvider.self, from: Data(#""anthropic""#.utf8)) == .anthropic)
        #expect(try JSONEncoder().encode(AssistantProvider.custom("x")) == Data(#""custom.x""#.utf8))
        #expect(AssistantProvider(rawValue: "custom.") == nil)
        #expect(AssistantProvider(rawValue: "gemini") == nil)
        // The persisted model catalog keeps its old shape.
        let catalog: [AssistantProvider: [AssistantModel]] = [.openAI: []]
        let decoded = try JSONDecoder().decode([AssistantProvider: [AssistantModel]].self, from: JSONEncoder().encode(catalog))
        #expect(decoded.keys.first == .openAI)
    }

    @Test("consent is recorded per custom provider")
    func consent() throws {
        let defaults = try #require(UserDefaults(suiteName: "CustomProviderTests.consent.\(UUID())"))
        let consent = AssistantCloudConsent(defaults: defaults)
        consent.grant(.custom("a"))
        #expect(consent.hasConsent(for: .custom("a")))
        #expect(!consent.hasConsent(for: .custom("b")))
    }

    // MARK: Base URL

    @Test("base URLs are normalized from what people paste")
    func normalizesURL() throws {
        #expect(try CustomProviderConfig.normalizedBaseURL("api.example.com/v1/").absoluteString == "https://api.example.com/v1")
        #expect(try CustomProviderConfig.normalizedBaseURL(" https://openrouter.ai/api/v1/chat/completions ").absoluteString == "https://openrouter.ai/api/v1")
        #expect(try CustomProviderConfig.normalizedBaseURL("http://localhost:11434/v1").absoluteString == "http://localhost:11434/v1")
        #expect(try CustomProviderConfig.normalizedBaseURL("http://192.168.1.20:1234/v1").host() == "192.168.1.20")
        #expect(throws: CustomProviderConfig.ValidationError.insecureURL) { try CustomProviderConfig.normalizedBaseURL("http://api.example.com/v1") }
        #expect(throws: CustomProviderConfig.ValidationError.insecureURL) { try CustomProviderConfig.normalizedBaseURL("http://8.8.8.8/v1") }
        #expect(throws: CustomProviderConfig.ValidationError.invalidURL) { try CustomProviderConfig.normalizedBaseURL("") }
        #expect(throws: CustomProviderConfig.ValidationError.invalidURL) { try CustomProviderConfig.normalizedBaseURL("ftp://x.com") }
    }

    @Test("model IDs split on commas and lines, deduplicated in order")
    func parsesModels() {
        #expect(CustomProviderConfig.parseModels("a, b\nc,,a ") == ["a", "b", "c"])
    }

    @Test("model lists in OpenAI, OpenRouter and Ollama shapes")
    func modelLists() {
        let provider = AssistantProvider.custom("x")
        let openAI = #"{"data":[{"id":"m1"},{"id":"m2","name":"Model Two"},{"id":"m1"}]}"#
        #expect(AssistantProviderStore.parseModelList(Data(openAI.utf8), provider: provider).map(\.slug) == ["m1", "m2"])
        #expect(AssistantProviderStore.parseModelList(Data(openAI.utf8), provider: provider).last?.name == "Model Two")
        let ollama = #"{"models":[{"name":"llama3.2:latest"}]}"#
        #expect(AssistantProviderStore.parseModelList(Data(ollama.utf8), provider: provider).map(\.slug) == ["llama3.2:latest"])
    }

    // MARK: Chat Completions requests

    @Test("Chat Completions: endpoint, bearer auth, system message, function tools")
    func chatRequest() throws {
        let conversation = CloudConversation(
            model: model(), endpoint: endpoint, instructions: "be kind",
            tools: [CloudTool(name: "findNotes", description: "search", parameters: ["type": "object"], strict: true)],
            history: [CloudHistoryTurn(prompt: "a", attachments: [], reply: "b")], prompt: "hi", attachments: [image]
        )
        let request = try conversation.request(.apiKey("sk-x"))
        #expect(request.url?.absoluteString == "https://llm.example.com/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-x")
        let json = try body(conversation, .apiKey("sk-x"))
        #expect(json["model"]?.string == "llama-x")
        #expect(json["store"] == nil && json["include"] == nil)
        let messages = json["messages"]?.array ?? []
        #expect(messages.map { $0["role"]?.string } == ["system", "user", "assistant", "user"])
        #expect(messages[0]["content"]?.string == "be kind")
        // Text-only turns are plain strings; turns with files are parts.
        #expect(messages[1]["content"]?.string == "a")
        #expect(messages[3]["content"]?.array?.map { $0["type"]?.string } == ["image_url", "text"])
        let tool = try #require(json["tools"]?.array?.first)
        #expect(tool["type"]?.string == "function")
        #expect(tool["function"]?["name"]?.string == "findNotes")
        #expect(tool["function"]?["strict"] == nil)
    }

    @Test("a keyless local server gets no Authorization header")
    func keyless() throws {
        let conversation = CloudConversation(model: model(), endpoint: endpoint, instructions: "", tools: [], history: [], prompt: "hi", attachments: [])
        #expect(try conversation.request(.apiKey("")).value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test("a removed provider's conversation refuses to build a request")
    func orphaned() {
        let conversation = CloudConversation(
            model: AssistantModel(provider: .custom("gone-\(UUID())"), slug: "m", name: "m"),
            instructions: "", tools: [], history: [], prompt: "hi", attachments: []
        )
        #expect(throws: AssistantCloudError.self) { try conversation.request(.apiKey("k")) }
    }

    @Test("custom endpoints in the other formats reuse their wire shapes")
    func otherFormats() throws {
        let anthropic = CloudConversation(
            model: model(), endpoint: CloudEndpoint(format: .anthropicMessages, baseURL: URL(string: "https://compat.example.com/anthropic/v1")!),
            instructions: "", tools: [], history: [], prompt: "hi", attachments: []
        )
        let request = try anthropic.request(.apiKey("k"))
        #expect(request.url?.absoluteString == "https://compat.example.com/anthropic/v1/messages")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "k")
        let responses = CloudConversation(
            model: model(), endpoint: CloudEndpoint(format: .responses, baseURL: URL(string: "https://compat.example.com/v1")!),
            instructions: "", tools: [], history: [], prompt: "hi", attachments: []
        )
        #expect(try responses.request(.apiKey("k")).url?.absoluteString == "https://compat.example.com/v1/responses")
        // Third-party Responses servers aren't asked for encrypted reasoning.
        #expect(try body(responses, .apiKey("k"))["include"] == nil)
    }

    // MARK: Chat Completions streaming

    @Test("streamed text and fragmented tool calls assemble into one round")
    func chatStream() throws {
        var parser = StreamParser(format: .chatCompletions)
        let events: [String] = [
            #"{"choices":[{"index":0,"delta":{"role":"assistant","content":"Let me "}}]}"#,
            #"{"choices":[{"index":0,"delta":{"content":"look."}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_9","type":"function","function":{"name":"findNotes","arguments":""}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"question\":"}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"x\"}"}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}"#,
        ]
        var visible = ""
        for event in events {
            if let text = try parser.consume(try #require(JSONValue.parse(event))) { visible += text }
        }
        #expect(parser.isFinished)
        #expect(visible == "Let me look.")
        #expect(parser.round.calls == [CloudToolCall(id: "call_9", name: "findNotes", arguments: #"{"question":"x"}"#)])
        let replay = try #require(parser.round.items.first)
        #expect(replay["role"]?.string == "assistant")
        #expect(replay["tool_calls"]?.array?.first?["function"]?["name"]?.string == "findNotes")

        // Tool results go back as `tool` messages after that assistant message.
        var conversation = CloudConversation(model: model(), endpoint: endpoint, instructions: "", tools: [], history: [], prompt: "hi", attachments: [])
        conversation.append(parser.round, results: [(parser.round.calls[0], "NO_RESULTS")])
        let messages = try body(conversation, .apiKey("k"))["messages"]?.array ?? []
        #expect(messages.map { $0["role"]?.string } == ["system", "user", "assistant", "tool"])
        #expect(messages[3]["tool_call_id"]?.string == "call_9")
    }

    @Test("[DONE] finishes a stream that sent no finish_reason; missing call ids are filled")
    func doneSentinel() throws {
        var parser = StreamParser(format: .chatCompletions)
        _ = try parser.consume(try #require(JSONValue.parse(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"n","arguments":"{}"}}]}}]}"#)))
        #expect(!parser.isFinished)
        parser.done()
        #expect(parser.isFinished)
        #expect(parser.round.calls.first?.id == "call_0")
    }

    @Test("an in-stream error object throws the provider's message")
    func streamError() throws {
        var parser = StreamParser(format: .chatCompletions)
        #expect(throws: AssistantCloudError.self) {
            _ = try parser.consume(try #require(JSONValue.parse(#"{"error":{"message":"model not found","code":"404"}}"#)))
        }
    }

    // MARK: Capabilities

    @Test("capabilities read from OpenRouter, Mistral, Ollama and LM Studio shapes")
    func parsesCapabilities() throws {
        func parse(_ json: String) throws -> ModelCapabilities {
            ModelCapabilities.parse(try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]))
        }
        let openRouter = try parse(#"{"id":"a","architecture":{"input_modalities":["text","image"]},"supported_parameters":["temperature"]}"#)
        #expect(openRouter == ModelCapabilities(images: true, pdfs: false, tools: false, audio: false))
        let openRouterFile = try parse(#"{"id":"b","architecture":{"input_modalities":["text","image","file"]},"supported_parameters":["tools"]}"#)
        #expect(openRouterFile == ModelCapabilities(images: true, pdfs: true, tools: true, audio: false))
        let openRouterAudio = try parse(#"{"id":"c","architecture":{"input_modalities":["text","image","file","audio"]},"supported_parameters":["tools"]}"#)
        #expect(openRouterAudio == .all)
        #expect(try parse(#"{"id":"m","capabilities":{"completion_chat":true,"function_calling":true,"vision":false}}"#)
                == ModelCapabilities(images: false, pdfs: nil, tools: true))
        #expect(try parse(#"{"capabilities":["completion","vision"]}"#) == ModelCapabilities(images: true, pdfs: nil, tools: false))
        #expect(try parse(#"{"id":"q","type":"vlm"}"#).images == true)
        #expect(try parse(#"{"id":"plain","object":"model","owned_by":"x"}"#).isEmpty)
    }

    @Test("model lists carry capabilities alongside models")
    func catalogCapabilities() {
        let json = #"{"data":[{"id":"v","architecture":{"input_modalities":["text","image"]}},{"id":"t"}]}"#
        let catalog = AssistantProviderStore.parseCatalog(Data(json.utf8), provider: .custom("x"))
        #expect(catalog.map(\.model.slug) == ["v", "t"])
        #expect(catalog[0].capabilities.images == true)
        #expect(catalog[1].capabilities.isEmpty)
    }

    @Test("learned beats listed beats the provider's switches")
    func precedence() {
        let fallback = ModelCapabilities(images: true, pdfs: false, tools: true)
        let listed = ModelCapabilities(images: nil, pdfs: true, tools: nil)
        let learned = ModelCapabilities(images: false)
        #expect(learned.filling(from: listed).filling(from: fallback) == ModelCapabilities(images: false, pdfs: true, tools: true))
    }

    @Test("rejections are matched only for inputs that were sent")
    func rejections() {
        let all: Set<ModelInput> = [.images, .pdfs, .tools]
        #expect(ModelCapabilities.rejectedInput(status: 404, message: "No endpoints found that support image input", sent: all) == .images)
        #expect(ModelCapabilities.rejectedInput(status: 400, message: "registry.ollama.ai/library/gemma does not support tools", sent: all) == .tools)
        #expect(ModelCapabilities.rejectedInput(status: 404, message: "No endpoints found that support tool use", sent: [.tools]) == .tools)
        // Not sent, so not blamed.
        #expect(ModelCapabilities.rejectedInput(status: 400, message: "does not support tools", sent: [.images]) == nil)
        // Not a refusal of an input.
        #expect(ModelCapabilities.rejectedInput(status: 400, message: "max_tokens is too large", sent: all) == nil)
        #expect(ModelCapabilities.rejectedInput(status: 500, message: "image processing does not support this", sent: all) == nil)
        #expect(ModelCapabilities.rejectedInput(status: 429, message: "rate limit", sent: all) == nil)
    }

    @Test("saved providers without switches decode with the defaults")
    func fallbackDecoding() throws {
        let json = #"{"id":"a","name":"X","baseURL":"https://x.com/v1","format":"chatCompletions","manualModels":[]}"#
        let config = try JSONDecoder().decode(CustomProviderConfig.self, from: Data(json.utf8))
        #expect(config.fallback == CustomProviderConfig.defaultFallback)
    }

    @Test("local server roots drop the /v1 suffix")
    func serverRoot() {
        #expect(LocalCapabilityProbe.serverRoot(URL(string: "http://localhost:11434/v1")!)?.absoluteString.hasPrefix("http://localhost:11434") == true)
        #expect(LocalCapabilityProbe.serverRoot(URL(string: "https://openrouter.ai/api")!) == nil)
    }
}
