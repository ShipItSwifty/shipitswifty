import Foundation
import Testing

@testable import ShipItKit

@Suite("Schema environment variables")
struct SchemaEnvironmentVariableTests {
    @Test("Every variable the schema names is one ShipIt reads")
    func variablesAreRead() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/ShipItKit/Config/Environment.swift").standardizedFileURL
        let reader = try String(contentsOf: source, encoding: .utf8)
        func names(_ fields: [SchemaField]) -> [String] {
            fields.flatMap { [$0.envVar].compactMap { $0 } + names($0.properties.map(\.value)) }
        }
        let advertised = names(BuiltInSchemaCatalog.shipfileFields())
        #expect(!advertised.isEmpty)
        #expect(advertised.filter { !reader.contains("env[\"\($0)\"]") } == [])
    }
}
