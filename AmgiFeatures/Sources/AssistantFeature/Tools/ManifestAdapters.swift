import AnkiKit
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Adapters that turn one ``AssistantToolSpec`` (from the core's manifest or
/// a device-only Swift tool) into the cloud providers' JSON-Schema function
/// format and into an Apple FoundationModels `Tool` with a runtime-built
/// `GenerationSchema`. Both tool lists are generated from the same specs, so
/// they cannot drift — the hand-written lists they replace did.
enum ManifestAdapters {
    // MARK: JSON conversion

    static func jsonValue(_ tool: ToolJSON) -> JSONValue {
        switch tool {
        case .null: return .null
        case .bool(let value): return .bool(value)
        case .number(let value): return .number(value)
        case .string(let value): return .string(value)
        case .array(let values): return .array(values.map(jsonValue))
        case .object(let object): return .object(object.mapValues(jsonValue))
        }
    }

    static func toolJSON(_ value: JSONValue) -> ToolJSON {
        switch value {
        case .null: return .null
        case .bool(let bool): return .bool(bool)
        case .number(let number): return .number(number)
        case .string(let string): return .string(string)
        case .array(let values): return .array(values.map(toolJSON))
        case .object(let object): return .object(object.mapValues(toolJSON))
        }
    }

    // MARK: Cloud

    /// The cloud function description: the manifest's input schema is the
    /// parameters object, verbatim. `strict` is set where the schema is
    /// strict-mode compatible (OpenAI only; Anthropic has no strict flag).
    static func cloudTool(_ spec: AssistantToolSpec) -> CloudTool {
        CloudTool(
            name: spec.name,
            description: spec.description,
            parameters: jsonValue(providerSchema(spec.inputSchema)),
            strict: isStrictCompatible(spec.inputSchema)
        )
    }

    /// The schema as the providers accept it. schemars emits a parameterless
    /// tool's input as `{"type": "object", "additionalProperties": false}`
    /// with no `properties` key, and OpenAI rejects the whole request over it
    /// ("object schema must define properties"). Every object schema gets an
    /// explicit `properties` (empty where there are none), recursively, and
    /// the root drops the draft-07 `$schema`/`title` metadata no provider
    /// reads.
    static func providerSchema(_ schema: ToolJSON, isRoot: Bool = true) -> ToolJSON {
        switch schema {
        case .array(let values):
            return .array(values.map { providerSchema($0, isRoot: false) })
        case .object(var object):
            if isRoot {
                object["$schema"] = nil
                object["title"] = nil
            }
            for (key, value) in object {
                object[key] = providerSchema(value, isRoot: false)
            }
            let types: [String] = object["type"]?.array?.compactMap { $0.string }
                ?? (object["type"]?.string.map { [$0] } ?? [])
            if types.contains("object"), object["properties"]?.object == nil {
                object["properties"] = .object([:])
            }
            return .object(object)
        default:
            return schema
        }
    }

    /// Whether a JSON Schema is OpenAI strict-mode compatible: every object
    /// forbids additional properties, lists all of its properties as
    /// required (no nullable-optional pattern), and uses no `$ref`.
    static func isStrictCompatible(_ schema: ToolJSON) -> Bool {
        if schema["$ref"] != nil { return false }
        if let anyOf = schema["anyOf"]?.array, !anyOf.isEmpty { return false }
        guard let type = schema["type"] else { return true }
        let names: [String] = type.array?.compactMap { $0.string }
            ?? (type.string.map { [$0] } ?? [])
        if names.contains("null") || names.count > 1 { return false }
        switch names.first {
        case "object":
            if schema["additionalProperties"] != .bool(false) { return false }
            if let properties = schema["properties"]?.object {
                let required = Set(schema["required"]?.array?.compactMap { $0.string } ?? [])
                for (name, sub) in properties {
                    if !required.contains(name) { return false }
                    if !isStrictCompatible(sub) { return false }
                }
            }
            return true
        case "array":
            guard let items = schema["items"] else { return false }
            return isStrictCompatible(items)
        default:
            return true
        }
    }

    // MARK: FoundationModels

    /// The on-device model gets a routed subset of at most `max` tools, chosen
    /// from the attached context: the device-only flows that fit, then the
    /// manifest reads that match what's attached.
    static func routeFoundationTools(
        _ specs: [AssistantToolSpec], contexts: [AssistantContext], max: Int = 6
    ) -> [AssistantToolSpec] {
        var picked: [AssistantToolSpec] = []
        func add(_ name: String) {
            guard picked.count < max,
                  let spec = specs.first(where: { $0.name == name }),
                  !picked.contains(where: { $0.id == spec.id })
            else { return }
            picked.append(spec)
        }
        let hasCard = contexts.contains { $0.type == .note || $0.type == .review }
        let hasDeck = contexts.contains { $0.type == .deck }
        if hasCard { add("fixThisCard"); add("relatedCards") }
        if contexts.isReader { add("findGaps") }
        add("findNotes")
        add("makeFlashcards")
        add("openScreen")
        if hasCard { add("get_note"); add("get_review_context") }
        if hasDeck { add("deck_counts"); add("deck_tree") }
        if picked.count < max { add("search_notes") }
        return picked
    }

    /// Translates a manifest JSON Schema into a FoundationModels
    /// `GenerationSchema` built at runtime. Returns nil when the schema uses
    /// constructs the dynamic schema cannot express; the caller falls back to
    /// an empty object (the core then answers `invalid_input` without
    /// running anything).
    static func generationSchema(for inputSchema: ToolJSON) -> GenerationSchema? {
        let defs = inputSchema["definitions"]?.object ?? [:]
        do {
            let root = try dynamicSchema(inputSchema, defs: defs)
            let dependencies = defs.compactMap { name, def -> DynamicGenerationSchema? in
                guard def["type"]?.string == "object", def["properties"]?.object != nil else { return nil }
                return try? dynamicSchema(def, name: name, defs: defs)
            }
            return try GenerationSchema(root: root, dependencies: dependencies)
        } catch {
            return nil
        }
    }

    /// An empty object schema: the safe fallback when translation fails —
    /// the model emits `{}`, the core rejects it as `invalid_input`, and the
    /// error goes back to the model without anything running.
    static let fallbackGenerationSchema: GenerationSchema = {
        try! GenerationSchema(
            root: DynamicGenerationSchema(name: "Arguments", properties: []),
            dependencies: []
        )
    }()

    private static func dynamicSchema(
        _ schema: ToolJSON, name: String? = nil, defs: [String: ToolJSON]
    ) throws -> DynamicGenerationSchema {
        if let ref = schema["$ref"]?.string, ref.hasPrefix("#/definitions/") {
            let target = String(ref.dropFirst("#/definitions/".count))
            if let def = defs[target] {
                // Non-object definitions are inlined; object definitions are
                // referenced by name through the schema's dependencies.
                if def["type"]?.string == "object", def["properties"]?.object != nil {
                    return DynamicGenerationSchema(referenceTo: target)
                }
                return try dynamicSchema(def, name: name, defs: defs)
            }
        }
        if let anyOf = schema["anyOf"]?.array, !anyOf.isEmpty {
            return try DynamicGenerationSchema(
                name: name ?? "Choice",
                description: schema["description"]?.string,
                anyOf: anyOf.map { try dynamicSchema($0, defs: defs) }
            )
        }
        let type = schema["type"]
        let names: [String] = type?.array?.compactMap { $0.string }
            ?? (type?.string.map { [$0] } ?? [])
        switch names.first(where: { $0 != "null" }) ?? "string" {
        case "object":
            guard let properties = schema["properties"]?.object else {
                // A map (additionalProperties schema) has no dynamic
                // equivalent; the model passes it as a JSON string and the
                // core's validation answers invalid_input.
                return DynamicGenerationSchema(
                    name: name ?? "Arguments",
                    description: schema["description"]?.string ?? "A JSON object.",
                    anyOf: [DynamicGenerationSchema(type: String.self)]
                )
            }
            let required = Set(schema["required"]?.array?.compactMap { $0.string } ?? [])
            let props = try properties.map { key, value in
                DynamicGenerationSchema.Property(
                    name: key,
                    description: value["description"]?.string,
                    schema: try dynamicSchema(value, defs: defs),
                    isOptional: !required.contains(key)
                )
            }
            return DynamicGenerationSchema(
                name: name ?? schema["title"]?.string ?? "Arguments",
                description: schema["description"]?.string,
                properties: props
            )
        case "array":
            return DynamicGenerationSchema(
                arrayOf: try dynamicSchema(schema["items"] ?? .null, defs: defs),
                minimumElements: schema["minimum"]?.number.map { Int($0) },
                maximumElements: schema["maximum"]?.number.map { Int($0) }
            )
        case "string":
            if let choices = schema["enum"]?.array?.compactMap({ $0.string }), !choices.isEmpty {
                return DynamicGenerationSchema(name: name ?? "Value", anyOf: choices)
            }
            return DynamicGenerationSchema(type: String.self)
        case "integer":
            return DynamicGenerationSchema(type: Int.self)
        case "number":
            return DynamicGenerationSchema(type: Double.self)
        case "boolean":
            return DynamicGenerationSchema(type: Bool.self)
        default:
            return DynamicGenerationSchema(type: String.self)
        }
    }
}

// MARK: - FoundationModels tool wrapper

#if canImport(FoundationModels)
/// One FoundationModels `Tool` backed by an ``AssistantToolSpec``: name,
/// description and parameters all come from the spec (the manifest entry or
/// the device tool's schema), and the call runs the spec's `run` closure and
/// returns the typed outcome's model payload.
struct SpecFoundationTool: Tool {
    let spec: AssistantToolSpec

    var name: String { spec.name }
    var description: String { spec.description }
    var parameters: GenerationSchema {
        ManifestAdapters.generationSchema(for: spec.inputSchema) ?? ManifestAdapters.fallbackGenerationSchema
    }

    /// Tool arguments arrive as generated content matching the runtime
    /// schema; they cross to the core as JSON.
    struct Arguments: ConvertibleFromGeneratedContent, Sendable {
        let content: GeneratedContent
        init(_ content: GeneratedContent) throws { self.content = content }
    }

    typealias Output = String

    @concurrent func call(arguments: Arguments) async throws -> String {
        let parsed = JSONValue.parse(arguments.content.jsonString) ?? .null
        let outcome = await spec.run(ManifestAdapters.toolJSON(parsed))
        return outcome.modelPayload
    }
}
#endif
