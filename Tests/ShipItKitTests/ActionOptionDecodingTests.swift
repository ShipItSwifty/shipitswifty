import Foundation
import MobileCore
import Testing

@testable import ShipItKit

/// `shipit validate yml` accepts exactly the options in the schema catalog, and the decoder silently ignores keys it does
/// not recognize. These tests hold the two together: a documented option that no property receives is a gate that never
/// fires or a value that is never used.
@Suite("Action option decoding")
struct ActionOptionDecodingTests {

    @Test("Every documented option reaches the action", arguments: builtInActionDescriptors().map(\.name))
    func documentedOptionsAreDecoded(action: String) throws {
        let descriptor = try #require(builtInActionDescriptors().first { $0.name == action })
        let decode = try #require(descriptor.decodedOptions)
        let fields = descriptor.optionSchema
        let step = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, Self.sample(for: $0)) })

        let decoded = try decode(.object(step))

        for field in fields {
            Self.expect(field, sent: step[field.name], in: decoded, path: action)
        }
    }

    /// Asserts that `field` arrived in `object` with the value that was sent, descending into documented properties.
    private static func expect(_ field: SchemaField, sent: JSONValue?, in object: JSONValue, path: String) {
        let path = "\(path).\(field.name)"
        guard let received = object.objectValue.flatMap({ $0[camelCased(field.name)] ?? $0[field.name] }) else {
            Issue.record("\(path) is documented but the decoder drops it")
            return
        }
        if field.type == .object, !field.properties.isEmpty {
            for property in field.properties.map(\.value) {
                expect(property, sent: sent?.objectValue?[property.name], in: received, path: path)
            }
            return
        }
        #expect(comparable(received) == comparable(sent), "\(path) changed while decoding")
    }

    private static func sample(for field: SchemaField) -> JSONValue {
        if field.type == .object, !field.properties.isEmpty {
            return .object(Dictionary(uniqueKeysWithValues: field.properties.map { ($0.value.name, sample(for: $0.value)) }))
        }
        if field.type == .boolean {
            // The opposite of the documented default, so a dropped key cannot look like a decoded one.
            return .bool(field.defaultValue?.boolValue != true)
        }
        if let value = field.example ?? field.allowedValues.last ?? field.defaultValue { return value }
        switch field.type {
        case .string, .any: return .string("sample")
        case .integer: return .int(7)
        case .number: return .double(0.5)
        case .boolean: return .bool(true)
        case .array: return .array([field.items.map { sample(for: $0.value) } ?? .string("sample")])
        case .object: return .object(["key": field.additionalProperties.map { sample(for: $0.value) } ?? .string("value")])
        }
    }

    /// The spelling `JSONDecoder.KeyDecodingStrategy.convertFromSnakeCase` looks for.
    private static func camelCased(_ name: String) -> String {
        let parts = name.split(separator: "_")
        return ([parts[0].lowercased()] + parts.dropFirst().map(\.capitalized)).joined()
    }

    /// Whole doubles and integers are the same option value.
    private static func comparable(_ value: JSONValue?) -> JSONValue? {
        if let int = value?.intValue { return .double(Double(int)) }
        if let items = value?.arrayValue { return .array(items.compactMap(comparable)) }
        return value
    }
}
