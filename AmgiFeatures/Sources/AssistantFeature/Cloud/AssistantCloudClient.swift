import AmgiAppCore
import Foundation

enum AssistantCloudError: LocalizedError {
    case notConnected(AssistantProvider)
    case http(Int, String?)
    case provider(code: String?, message: String)
    case interrupted
    /// No recorded consent for this provider (App Store 5.1.2(i)); thrown
    /// by the consent gate before any request is built or sent.
    case consentRequired(AssistantProvider)

    var errorDescription: String? {
        switch self {
        case .notConnected(let provider):
            return L10n.text("\(provider.title) isn't connected. Connect it in Settings › AI Assistant.")
        case .consentRequired(let provider):
            return L10n.text("\(provider.title) can't receive your messages yet. Allow it once in AI Connections, then send again.")
        case .http(let status, let message):
            switch status {
            case 401: return L10n.text("The provider rejected the credentials. Reconnect it in Settings.")
            case 429: return message ?? L10n.text("The provider's rate limit was reached. Try again shortly.")
            default: return message ?? L10n.text("The provider returned an error (HTTP \(status)).")
            }
        case .provider(let code, let message):
            switch code {
            case "subscription_sharing_usage_limit_exceeded":
                return L10n.text("You've reached your ChatGPT plan's limit for now. Try again later or switch models.")
            case "subscription_sharing_usage_unavailable":
                return L10n.text("Your ChatGPT plan can't be used here right now. Try another model or an API key.")
            default: return message
            }
        case .interrupted:
            return L10n.text("The connection dropped before the reply finished.")
        }
    }
}

enum CloudErrorText {
    static func message(in data: Data) -> String? {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return text?.isEmpty == false ? String(text!.prefix(300)) : nil
        }
        return json["error"]?["message"]?.string ?? json["error"]?.string ?? json["message"]?.string
    }
}

/// A function the model may call, described as JSON Schema. Generated from
/// an ``AssistantToolSpec``; `strict` is set where the schema is strict-mode
/// compatible (OpenAI only — Anthropic's input_schema has no strict flag).
struct CloudTool: Sendable {
    let name: String
    let description: String
    let parameters: JSONValue
    var strict: Bool = false

    init(name: String, description: String, parameters: JSONValue, strict: Bool = false) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.strict = strict
    }
}

struct CloudToolCall: Sendable, Hashable {
    let id: String
    let name: String
    let arguments: String
}

/// A finished exchange from an earlier turn, replayed as plain text plus
/// the files it carried.
struct CloudHistoryTurn: Sendable {
    let prompt: String
    let attachments: [AssistantAttachment]
    let reply: String
    /// The `<context>` blocks attached to this message, replayed with it.
    var context = ""
    var cardImages: [AssistantAttachment] = []
}

/// One request/stream cycle. `items` are the provider's own output, kept to
/// replay on the next round (reasoning, tool calls).
struct CloudRound: Sendable {
    var text = ""
    var calls: [CloudToolCall] = []
    var items: [JSONValue] = []
}

enum CloudStreamEvent: Sendable {
    case text(String)
    case finished(CloudRound)
}

/// A conversation with one cloud model, in that provider's wire format.
/// Built per turn from the chat's history; tool rounds append to it.
struct CloudConversation: Sendable {
    let model: AssistantModel
    /// Where requests go and in which shape. Resolved once, at build time.
    let endpoint: CloudEndpoint
    let instructions: String
    let tools: [CloudTool]
    private(set) var input: [JSONValue] = []
    /// OpenAI: whether to ask for replayable reasoning. Dropped after a
    /// model rejects it.
    var includeReasoning = true

    init(
        model: AssistantModel, endpoint: CloudEndpoint? = nil, instructions: String, tools: [CloudTool], history: [CloudHistoryTurn],
        prompt: String, attachments: [AssistantAttachment], context: String = "", cardImages: [AssistantAttachment] = []
    ) {
        self.model = model
        // A provider removed mid-chat resolves to nil; its request then
        // fails as not connected rather than going anywhere.
        self.endpoint = endpoint ?? CloudEndpoint.resolve(model.provider) ?? .openAI
        self.isOrphaned = endpoint == nil && CloudEndpoint.resolve(model.provider) == nil
        // Third-party Responses servers rarely accept OpenAI's encrypted
        // reasoning include; don't ask them for it.
        self.includeReasoning = !model.provider.isCustom
        self.instructions = instructions
        self.tools = tools
        for turn in history {
            input.append(userMessage(turn.prompt, turn.attachments, context: turn.context, cardImages: turn.cardImages))
            input.append(assistantText(turn.reply))
        }
        input.append(userMessage(prompt, attachments, context: context, cardImages: cardImages))
    }

    private let isOrphaned: Bool
    private var format: CloudWireFormat { endpoint.format }
    private var isAnthropic: Bool { format == .anthropicMessages }
    private var isChat: Bool { format == .chatCompletions }

    // MARK: Messages

    /// Files first, then the attached context as its own text part, then
    /// what the user typed — so the context reads as material the message
    /// is about, not as part of what they said.
    private func userMessage(_ text: String, _ attachments: [AssistantAttachment], context: String = "", cardImages: [AssistantAttachment] = []) -> JSONValue {
        if isChat { return chatUserMessage(text, attachments, context: context, cardImages: cardImages) }
        var parts: [JSONValue] = []
        for attachment in attachments {
            switch (isAnthropic, attachment.kind) {
            case (true, .image):
                parts.append(["type": "image", "source": ["type": "base64", "media_type": .string(attachment.mimeType), "data": .string(attachment.data.base64EncodedString())]])
            case (true, .pdf):
                parts.append(["type": "document", "title": .string(attachment.name), "source": ["type": "base64", "media_type": "application/pdf", "data": .string(attachment.data.base64EncodedString())]])
            case (false, .image):
                parts.append(["type": "input_image", "image_url": .string(attachment.dataURL)])
            case (false, .pdf):
                parts.append(["type": "input_file", "filename": .string(attachment.name), "file_data": .string(attachment.dataURL)])
            case (_, .audio):
                parts.append(contentsOf: mediaParts(attachment, label: nil))
            }
        }
        func textPart(_ value: String) -> JSONValue {
            isAnthropic ? ["type": "text", "text": .string(value)] : ["type": "input_text", "text": .string(value)]
        }
        for image in cardImages {
            parts.append(textPart("Card image: \(image.name). This is the image referenced in the attached card fields."))
            if isAnthropic {
                parts.append(["type": "image", "source": ["type": "base64", "media_type": .string(image.mimeType), "data": .string(image.data.base64EncodedString())]])
            } else {
                parts.append(["type": "input_image", "image_url": .string(image.dataURL)])
            }
        }
        if !context.isEmpty { parts.append(textPart(context)) }
        parts.append(textPart(text))
        return ["role": "user", "content": .array(parts)]
    }

    /// Chat Completions: `image_url` and `file` parts, or a plain string
    /// when the message is text only — some compatible servers accept
    /// nothing else.
    private func chatUserMessage(_ text: String, _ attachments: [AssistantAttachment], context: String, cardImages: [AssistantAttachment]) -> JSONValue {
        var parts: [JSONValue] = []
        func image(_ attachment: AssistantAttachment) -> JSONValue {
            ["type": "image_url", "image_url": ["url": .string(attachment.dataURL)]]
        }
        for attachment in attachments {
            switch attachment.kind {
            case .image: parts.append(image(attachment))
            case .pdf: parts.append(["type": "file", "file": ["filename": .string(attachment.name), "file_data": .string(attachment.dataURL)]])
            case .audio: parts.append(contentsOf: mediaParts(attachment, label: nil))
            }
        }
        for card in cardImages {
            parts.append(["type": "text", "text": .string("Card image: \(card.name). This is the image referenced in the attached card fields.")])
            parts.append(image(card))
        }
        if !context.isEmpty { parts.append(["type": "text", "text": .string(context)]) }
        parts.append(["type": "text", "text": .string(text)])
        if parts.allSatisfy({ $0["type"]?.string == "text" }) {
            return ["role": "user", "content": .string(parts.compactMap { $0["text"]?.string }.joined(separator: "\n\n"))]
        }
        return ["role": "user", "content": .array(parts)]
    }

    private func assistantText(_ text: String) -> JSONValue {
        isAnthropic
            ? ["role": "assistant", "content": [["type": "text", "text": .string(text.isEmpty ? "…" : text)]]]
            : ["role": "assistant", "content": .string(text)]
    }

    /// Records the model's output and what the tools answered. Images a
    /// tool loaded follow the results as user content: no wire format takes
    /// pixels inside a tool result.
    mutating func append(_ round: CloudRound, results: [(CloudToolCall, String)], images: [AssistantAttachment] = []) {
        let imageParts = toolImageParts(images)
        if isChat {
            // The assistant message with its tool_calls, then one `tool`
            // message per result.
            input.append(contentsOf: round.items)
            for (call, output) in results {
                input.append(["role": "tool", "tool_call_id": .string(call.id), "content": .string(output)])
            }
            if !imageParts.isEmpty { input.append(["role": "user", "content": .array(imageParts)]) }
        } else if isAnthropic {
            input.append(["role": "assistant", "content": .array(round.items)])
            // Anthropic wants the tool results first in the same user turn.
            input.append(["role": "user", "content": .array(results.map { call, output in
                ["type": "tool_result", "tool_use_id": .string(call.id), "content": .string(output)]
            } + imageParts)])
        } else {
            input.append(contentsOf: round.items)
            for (call, output) in results {
                input.append(["type": "function_call_output", "call_id": .string(call.id), "output": .string(output)])
            }
            if !imageParts.isEmpty { input.append(["role": "user", "content": .array(imageParts)]) }
        }
    }

    private func toolImageParts(_ media: [AssistantAttachment]) -> [JSONValue] {
        media.flatMap { mediaParts($0, label: "Card \($0.kind.rawValue) \($0.name), loaded by viewCardMedia.") }
    }

    /// One attachment as content parts in this request's wire format, with
    /// an optional text label before it.
    private func mediaParts(_ file: AssistantAttachment, label: String?) -> [JSONValue] {
        var parts: [JSONValue] = []
        if let label {
            parts.append(isChat || isAnthropic
                ? ["type": "text", "text": .string(label)]
                : ["type": "input_text", "text": .string(label)])
        }
        let base64 = file.data.base64EncodedString()
        switch (format, file.kind) {
        case (.chatCompletions, .image):
            parts.append(["type": "image_url", "image_url": ["url": .string(file.dataURL)]])
        case (.chatCompletions, .pdf):
            parts.append(["type": "file", "file": ["filename": .string(file.name), "file_data": .string(file.dataURL)]])
        case (.anthropicMessages, .image):
            parts.append(["type": "image", "source": ["type": "base64", "media_type": .string(file.mimeType), "data": .string(base64)]])
        case (.anthropicMessages, .pdf):
            parts.append(["type": "document", "title": .string(file.name), "source": ["type": "base64", "media_type": "application/pdf", "data": .string(base64)]])
        case (.anthropicMessages, .audio):
            // Messages has no audio input; the label alone says it exists.
            break
        case (_, .audio):
            parts.append(["type": "input_audio", "input_audio": ["data": .string(base64), "format": .string(file.audioFormat)]])
        case (_, .image):
            parts.append(["type": "input_image", "image_url": .string(file.dataURL)])
        case (_, .pdf):
            parts.append(["type": "input_file", "filename": .string(file.name), "file_data": .string(file.dataURL)])
        }
        return parts
    }

    /// Without the reasoning items a model refused on replay.
    mutating func dropReasoning() {
        includeReasoning = false
        input.removeAll { $0["type"]?.string == "reasoning" }
    }

    // MARK: Request

    /// The auth headers each format expects. An empty key sends none —
    /// local servers (Ollama, LM Studio) take unauthenticated requests.
    static func authorize(_ request: inout URLRequest, format: CloudWireFormat, credential: AssistantProviderStore.Credential) {
        switch (format, credential) {
        case (.anthropicMessages, .apiKey(let key)):
            if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-api-key") }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case (.anthropicMessages, .bearer(let token)):
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case (_, .apiKey(let token)), (_, .bearer(let token)):
            if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        }
    }

    func request(_ credential: AssistantProviderStore.Credential) throws -> URLRequest {
        if isOrphaned { throw AssistantCloudError.notConnected(model.provider) }
        var request = URLRequest(url: endpoint.inferenceURL)
        Self.authorize(&request, format: format, credential: credential)
        var body: [String: JSONValue]
        if isChat {
            body = [
                "model": .string(model.slug),
                "messages": .array([["role": "system", "content": .string(instructions)]] + input),
                "stream": true,
            ]
            if !tools.isEmpty {
                // No `strict`: outside OpenAI it is often rejected as unknown.
                body["tools"] = .array(tools.map {
                    ["type": "function", "function": ["name": .string($0.name), "description": .string($0.description), "parameters": $0.parameters]]
                })
            }
        } else if isAnthropic {
            body = [
                "model": .string(model.slug),
                "system": .string(instructions),
                "messages": .array(input),
                "max_tokens": 8192,
                "stream": true,
            ]
            if !tools.isEmpty {
                body["tools"] = .array(tools.map { ["name": .string($0.name), "description": .string($0.description), "input_schema": $0.parameters] })
            }
        } else {
            body = [
                "model": .string(model.slug),
                "instructions": .string(instructions),
                "input": .array(input),
                "stream": true,
                // Required by Sign in with ChatGPT, and keeps chats off
                // OpenAI's servers for API keys too.
                "store": false,
            ]
            if includeReasoning { body["include"] = ["reasoning.encrypted_content"] }
            if !tools.isEmpty {
                body["tools"] = .array(tools.map {
                    ["type": "function", "name": .string($0.name), "description": .string($0.description), "parameters": $0.parameters, "strict": .bool($0.strict)]
                })
                body["parallel_tool_calls"] = false
            }
        }
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONValue.object(body).data()
        return request
    }
}

/// Streams one round off the main actor and hands events back in order.
enum AssistantCloudClient {
    /// The consent gate sits at the network layer too: without a recorded
    /// consent for the provider the stream refuses before any request is
    /// sent, so no caller can bypass it.
    static func stream(
        _ request: URLRequest, provider: AssistantProvider, format: CloudWireFormat? = nil, consent: AssistantCloudConsent = .shared
    ) -> AsyncThrowingStream<CloudStreamEvent, any Error> {
        let format = format ?? CloudEndpoint.resolve(provider)?.format ?? .responses
        return AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    try consent.requireConsent(for: provider)
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        var data = Data()
                        for try await byte in bytes { data.append(byte); if data.count > 64_000 { break } }
                        throw AssistantCloudError.http(status, CloudErrorText.message(in: data))
                    }
                    var parser = StreamParser(format: format)
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { parser.done(); if parser.isFinished { break } else { continue } }
                        guard let event = JSONValue.parse(payload) else { continue }
                        if let text = try parser.consume(event) { continuation.yield(.text(text)) }
                        if parser.isFinished { break }
                    }
                    guard parser.isFinished else { throw AssistantCloudError.interrupted }
                    continuation.yield(.finished(parser.round))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Reads one provider's SSE events into text deltas and a ``CloudRound``.
struct StreamParser {
    let format: CloudWireFormat
    var round = CloudRound()
    var isFinished = false
    // Anthropic content blocks by index, and tool input JSON as it arrives.
    private var blocks: [Int: JSONValue] = [:]
    private var partialInput: [Int: String] = [:]

    // Chat Completions tool calls by index, assembled from fragments.
    private var chatCalls: [Int: (id: String, name: String, arguments: String)] = [:]

    init(format: CloudWireFormat) { self.format = format }

    /// Returns visible text to append, if the event carried any.
    mutating func consume(_ event: JSONValue) throws -> String? {
        switch format {
        case .responses: try consumeOpenAI(event)
        case .anthropicMessages: try consumeAnthropic(event)
        case .chatCompletions: try consumeChat(event)
        }
    }

    /// The `[DONE]` sentinel. Ends a Chat Completions stream (some servers
    /// send it without a finish_reason); the other formats ignore it.
    mutating func done() {
        guard format == .chatCompletions, !isFinished else { return }
        finishChat()
    }

    private mutating func consumeChat(_ event: JSONValue) throws -> String? {
        if let error = event["error"], error != .null {
            throw AssistantCloudError.provider(code: error["code"]?.string ?? error["type"]?.string,
                                               message: error["message"]?.string ?? error.string ?? L10n.text("The model returned an error."))
        }
        guard let choice = event["choices"]?.array?.first else { return nil }
        var visible: String?
        if let delta = choice["delta"] {
            if let text = delta["content"]?.string, !text.isEmpty {
                round.text += text
                visible = text
            }
            for (offset, fragment) in (delta["tool_calls"]?.array ?? []).enumerated() {
                let index = fragment["index"].flatMap(Self.int) ?? offset
                var call = chatCalls[index] ?? (id: "", name: "", arguments: "")
                if let id = fragment["id"]?.string, !id.isEmpty { call.id = id }
                if let name = fragment["function"]?["name"]?.string { call.name += name }
                if let arguments = fragment["function"]?["arguments"]?.string { call.arguments += arguments }
                chatCalls[index] = call
            }
        }
        if choice["finish_reason"]?.string != nil {
            finishChat()
        }
        return visible
    }

    /// Turns the assembled text and calls into the round, plus the one
    /// assistant message that replays them.
    private mutating func finishChat() {
        isFinished = true
        var calls: [JSONValue] = []
        for index in chatCalls.keys.sorted() {
            guard let fragment = chatCalls[index], !fragment.name.isEmpty else { continue }
            // Some local servers send no id; the reply must still pair up.
            let id = fragment.id.isEmpty ? "call_\(index)" : fragment.id
            let arguments = fragment.arguments.isEmpty ? "{}" : fragment.arguments
            round.calls.append(CloudToolCall(id: id, name: fragment.name, arguments: arguments))
            calls.append(["id": .string(id), "type": "function", "function": ["name": .string(fragment.name), "arguments": .string(arguments)]])
        }
        var message: [String: JSONValue] = ["role": "assistant", "content": round.text.isEmpty ? .null : .string(round.text)]
        if !calls.isEmpty { message["tool_calls"] = .array(calls) }
        round.items = [.object(message)]
    }

    private mutating func consumeOpenAI(_ event: JSONValue) throws -> String? {
        switch event["type"]?.string {
        case "response.output_text.delta":
            let delta = event["delta"]?.string ?? ""
            round.text += delta
            return delta
        case "response.output_item.done":
            guard let item = event["item"] else { return nil }
            switch item["type"]?.string {
            case "function_call":
                let call = CloudToolCall(id: item["call_id"]?.string ?? "", name: item["name"]?.string ?? "", arguments: item["arguments"]?.string ?? "{}")
                round.calls.append(call)
                // Items aren't stored server-side; send them back whole,
                // without the ids that would point at a stored copy.
                round.items.append(item.removing("id").removing("status"))
            case "reasoning":
                if item["encrypted_content"]?.string != nil { round.items.append(item) }
            case "message":
                round.items.append(item.removing("id").removing("status"))
            default: break
            }
            return nil
        case "response.completed", "response.incomplete":
            isFinished = true
            return nil
        case "response.failed":
            let error = event["response"]?["error"]
            throw AssistantCloudError.provider(code: error?["code"]?.string, message: error?["message"]?.string ?? L10n.text("The model couldn't finish this reply."))
        case "error":
            throw AssistantCloudError.provider(code: event["code"]?.string ?? event["error"]?["code"]?.string,
                                               message: event["message"]?.string ?? event["error"]?["message"]?.string ?? L10n.text("The model returned an error."))
        default:
            return nil
        }
    }

    private mutating func consumeAnthropic(_ event: JSONValue) throws -> String? {
        switch event["type"]?.string {
        case "content_block_start":
            guard let index = event["index"].flatMap(Self.int), let block = event["content_block"] else { return nil }
            blocks[index] = block
            return nil
        case "content_block_delta":
            guard let index = event["index"].flatMap(Self.int), let delta = event["delta"] else { return nil }
            switch delta["type"]?.string {
            case "text_delta":
                let text = delta["text"]?.string ?? ""
                round.text += text
                blocks[index] = .object(["type": "text", "text": .string((blocks[index]?["text"]?.string ?? "") + text)])
                return text
            case "input_json_delta":
                partialInput[index, default: ""] += delta["partial_json"]?.string ?? ""
            default: break
            }
            return nil
        case "message_stop":
            for index in blocks.keys.sorted() {
                guard var block = blocks[index]?.object else { continue }
                if block["type"]?.string == "tool_use" {
                    let arguments = partialInput[index].flatMap { $0.isEmpty ? nil : $0 } ?? "{}"
                    block["input"] = JSONValue.parse(arguments) ?? [:]
                    round.calls.append(CloudToolCall(id: block["id"]?.string ?? "", name: block["name"]?.string ?? "", arguments: arguments))
                } else if block["type"]?.string == "text", (block["text"]?.string ?? "").isEmpty {
                    continue
                } else if block["type"]?.string != "text" {
                    continue
                }
                round.items.append(.object(block))
            }
            isFinished = true
            return nil
        case "error":
            throw AssistantCloudError.provider(code: event["error"]?["type"]?.string, message: event["error"]?["message"]?.string ?? L10n.text("The model returned an error."))
        default:
            return nil
        }
    }

    private static func int(_ value: JSONValue) -> Int? {
        if case .number(let number) = value { Int(number) } else { nil }
    }
}
