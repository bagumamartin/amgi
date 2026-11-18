public import Foundation

// MARK: - JSON tree

/// A Sendable JSON tree for the agent-tools wire format: manifest schemas and
/// structured tool payloads cross the bridge as arbitrary JSON, so the bridge
/// types carry this instead of `Any`.
public enum ToolJSON: Sendable, Hashable, Codable, ExpressibleByStringLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([ToolJSON])
    case object([String: ToolJSON])

    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(arrayLiteral elements: ToolJSON...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, ToolJSON)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([ToolJSON].self) { self = .array(value) }
        else { self = .object(try container.decode([String: ToolJSON].self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            if value.rounded() == value, abs(value) < 1e15 { try container.encode(Int64(value)) } else { try container.encode(value) }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public static func parse(_ text: String) -> ToolJSON? {
        try? JSONDecoder().decode(ToolJSON.self, from: Data(text.utf8))
    }

    public static func parse(_ data: Data) -> ToolJSON? {
        try? JSONDecoder().decode(ToolJSON.self, from: data)
    }

    public subscript(key: String) -> ToolJSON? {
        if case .object(let object) = self { object[key] } else { nil }
    }

    public var string: String? { if case .string(let value) = self { value } else { nil } }
    public var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    public var number: Double? { if case .number(let value) = self { value } else { nil } }
    public var int: Int64? { if case .number(let value) = self { Int64(value) } else { nil } }
    public var array: [ToolJSON]? { if case .array(let value) = self { value } else { nil } }
    public var object: [String: ToolJSON]? { if case .object(let value) = self { value } else { nil } }

    /// The serialized JSON form, as a string.
    public var serialized: String {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }

    public func data() throws -> Data { try JSONEncoder().encode(self) }
}

// MARK: - Manifest

/// What a tool does to the collection. Mirrors `ijuka_tools::core::Effect`.
public enum AgentToolEffect: String, Codable, Sendable, CaseIterable {
    case read, write, destructive
}

/// Capability tier of the calling surface, ordered. Mirrors
/// `ijuka_tools::core::Tier`.
public enum AgentToolTier: String, Codable, Sendable, CaseIterable, Comparable {
    case read, write, full

    public static func < (lhs: AgentToolTier, rhs: AgentToolTier) -> Bool {
        Self.allCases.firstIndex(of: lhs)! < Self.allCases.firstIndex(of: rhs)!
    }
}

/// One entry of the tool manifest, as exported by the core's `list` method.
public struct AgentToolManifestEntry: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var description: String
    public var inputSchema: ToolJSON
    public var outputSchema: ToolJSON
    public var effect: AgentToolEffect
    /// True = a server can run this tool with the same name/input/output.
    public var portable: Bool
    /// Minimum tier required to call it.
    public var tier: AgentToolTier

    public var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, description, inputSchema = "input_schema", outputSchema = "output_schema",
             effect, portable, tier
    }
}

/// The full tool manifest: `{"tools": [...]}`.
public struct AgentToolManifest: Codable, Sendable, Hashable {
    public var tools: [AgentToolManifestEntry]

    public init(tools: [AgentToolManifestEntry]) { self.tools = tools }

    public func entry(named name: String) -> AgentToolManifestEntry? {
        tools.first { $0.name == name }
    }
}

// MARK: - Call

/// One tool call's request, as exchanged over the FFI (JSON). Mirrors
/// `ijuka_tools::core::CallRequest`.
public struct AgentToolCallRequest: Codable, Sendable, Equatable {
    public var tool: String
    public var args: ToolJSON
    public var tier: AgentToolTier
    /// Write/destructive tools: false (or absent) = plan, true = commit.
    public var commit: Bool
    /// The plan token returned by the plan phase of the same tool+args.
    public var planToken: String?
    /// Optional backup folder for the pre-destructive snapshot.
    public var backupDir: String?

    public init(
        tool: String, args: ToolJSON = .object([:]), tier: AgentToolTier,
        commit: Bool = false, planToken: String? = nil, backupDir: String? = nil
    ) {
        self.tool = tool
        self.args = args
        self.tier = tier
        self.commit = commit
        self.planToken = planToken
        self.backupDir = backupDir
    }

    enum CodingKeys: String, CodingKey {
        case tool, args, tier, commit, planToken = "plan_token", backupDir = "backup_dir"
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        tool = try values.decode(String.self, forKey: .tool)
        args = try values.decodeIfPresent(ToolJSON.self, forKey: .args) ?? .object([:])
        tier = try values.decode(AgentToolTier.self, forKey: .tier)
        commit = try values.decodeIfPresent(Bool.self, forKey: .commit) ?? false
        planToken = try values.decodeIfPresent(String.self, forKey: .planToken)
        backupDir = try values.decodeIfPresent(String.self, forKey: .backupDir)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(tool, forKey: .tool)
        try values.encode(args, forKey: .args)
        try values.encode(tier, forKey: .tier)
        try values.encode(commit, forKey: .commit)
        try values.encodeIfPresent(planToken, forKey: .planToken)
        try values.encodeIfPresent(backupDir, forKey: .backupDir)
    }
}

/// Outcome status of a call. Mirrors `ijuka_tools::core::Status`.
public enum AgentToolCallStatus: String, Codable, Sendable {
    case ok, proposed, committed
}

/// One tool call's response. Mirrors `ijuka_tools::core::CallResponse`.
public struct AgentToolCallResponse: Codable, Sendable, Equatable {
    public var status: AgentToolCallStatus
    public var tool: String
    public var planToken: String?
    public var structured: ToolJSON
    public var text: String
    public var checkpoint: String?

    enum CodingKeys: String, CodingKey {
        case status, tool, planToken = "plan_token", structured, text, checkpoint
    }

    public init(
        status: AgentToolCallStatus, tool: String, planToken: String? = nil,
        structured: ToolJSON, text: String, checkpoint: String? = nil
    ) {
        self.status = status
        self.tool = tool
        self.planToken = planToken
        self.structured = structured
        self.text = text
        self.checkpoint = checkpoint
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        status = try values.decode(AgentToolCallStatus.self, forKey: .status)
        tool = try values.decode(String.self, forKey: .tool)
        planToken = try values.decodeIfPresent(String.self, forKey: .planToken)
        structured = try values.decodeIfPresent(ToolJSON.self, forKey: .structured) ?? .null
        text = try values.decodeIfPresent(String.self, forKey: .text) ?? ""
        checkpoint = try values.decodeIfPresent(String.self, forKey: .checkpoint)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(status, forKey: .status)
        try values.encode(tool, forKey: .tool)
        try values.encodeIfPresent(planToken, forKey: .planToken)
        try values.encode(structured, forKey: .structured)
        try values.encode(text, forKey: .text)
        try values.encodeIfPresent(checkpoint, forKey: .checkpoint)
    }
}

// MARK: - Typed error

/// The one error enum every tool call can produce. Mirrors
/// `ijuka_tools::error::ToolError` — decoded from the `kind`-tagged JSON the
/// core returns on rc 1, never matched as a string.
public enum AgentToolError: Error, Sendable, Equatable, LocalizedError {
    case notFound
    case invalidInput(field: String, reason: String)
    case denied(reason: String)
    case conflict
    case unavailable
    case engine(code: String, message: String)

    public var errorDescription: String? {
        switch self {
        case .notFound: return "Not found."
        case .invalidInput(let field, let reason):
            return field.isEmpty ? "Invalid input: \(reason)" : "Invalid input for \(field): \(reason)"
        case .denied(let reason): return "Not allowed: \(reason)"
        case .conflict: return "The collection changed since this was planned."
        case .unavailable: return "Not available in this context."
        case .engine(let code, let message): return "Engine error (\(code)): \(message)"
        }
    }
}

/// Wire envelope: rc 1 bodies are `{"error": {"kind": …, …}}`.
public struct AgentToolErrorEnvelope: Decodable, Sendable {
    public var error: AgentToolError

    public init(error: AgentToolError) { self.error = error }
}

extension AgentToolError: Decodable {
    private enum Kind: String, Decodable { case notFound = "not_found", invalidInput = "invalid_input", denied, conflict, unavailable, engine }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try values.decode(Kind.self, forKey: .kind)
        switch kind {
        case .notFound: self = .notFound
        case .invalidInput:
            self = .invalidInput(
                field: try values.decodeIfPresent(String.self, forKey: .field) ?? "",
                reason: try values.decodeIfPresent(String.self, forKey: .reason) ?? ""
            )
        case .denied:
            self = .denied(reason: try values.decodeIfPresent(String.self, forKey: .reason) ?? "")
        case .conflict: self = .conflict
        case .unavailable: self = .unavailable
        case .engine:
            self = .engine(
                code: try values.decodeIfPresent(String.self, forKey: .code) ?? "unknown",
                message: try values.decodeIfPresent(String.self, forKey: .message) ?? ""
            )
        }
    }

    private enum CodingKeys: String, CodingKey { case kind, field, reason, code, message }
}
