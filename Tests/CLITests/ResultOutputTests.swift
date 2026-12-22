import ArgumentParser
import Testing

@testable import ShipItCLI

@Suite("Action result output")
struct ResultOutputTests {
    private struct Unencodable: Codable, Sendable {
        var coverage = Double.nan
    }

    @Test("A result that cannot be encoded is not reported as success", arguments: [OutputFormat.json, .human])
    func unencodableResult(format: OutputFormat) {
        #expect(throws: ExitCode(1)) {
            try outputResult(action: "coverage", result: Unencodable(), format: format)
        }
    }
}
