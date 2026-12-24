import Foundation
import MobileCore

struct StepOutputs: Sendable {
    private var values: [String: [String: JSONValue]] = [:]

    mutating func declare(_ id: String, action: String) throws {
        guard id.range(of: "^[a-zA-Z_][a-zA-Z0-9_-]*$", options: .regularExpression) != nil, values[id] == nil else {
            throw ShipItError.invalidConfiguration(reason: "Step IDs must be unique identifiers starting with a letter or underscore.")
        }
        values[id] = (ActionOutputs.fields[action] ?? [:]).mapValues { type in
            let name = type.trimmingCharacters(in: CharacterSet(charactersIn: "?"))
            switch name {
            case "Int": return .int(0)
            case "Double": return .double(0)
            case "Bool": return .bool(false)
            case "String", "TestPlatform", "TestRunner", "ArtifactSource", "ArtifactKind": return .string("pending")
            default: return name.hasPrefix("[") ? .array([.string("pending")]) : .object([:])
            }
        }
    }

    mutating func record(_ id: String?, result: ActionResultEnvelope) {
        guard let id, result.status == "success" else { return }
        values[id] = result.payload?.objectValue
    }

    /// Whether `value` holds a step reference anywhere, with or without spaces inside the braces.
    static func containsReference(_ value: JSONValue) -> Bool {
        switch value {
        case .object(let fields): return fields.values.contains(where: containsReference)
        case .array(let items): return items.contains(where: containsReference)
        case .string(let text): return text.range(of: referencePattern, options: .regularExpression) != nil
        default: return false
        }
    }

    private static let referencePattern = #"\{\{\s*steps\."#

    func resolve(_ value: JSONValue) throws -> JSONValue {
        switch value {
        case .object(let fields): return .object(try fields.mapValues(resolve))
        case .array(let items): return .array(try items.map(resolve))
        case .string(let text) where Self.containsReference(value):
            let inner = text.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespaces)
            let parts = inner.dropFirst(6).split(separator: ".", omittingEmptySubsequences: false)
            guard text.hasPrefix("{{"), text.hasSuffix("}}"), inner.hasPrefix("steps."), parts.count == 2,
                let output = values[String(parts[0])]?[String(parts[1])], output != .null
            else {
                throw ShipItError.invalidConfiguration(
                    reason: "Use a complete {{steps.id.field}} reference to an available earlier output.")
            }
            return output
        default: return value
        }
    }
}
