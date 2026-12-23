import AppStoreConnectKit
import ArgumentParser
import Foundation
import MobileCore
import Testing

@testable import ShipItCLI
@testable import ShipItKit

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

    @Test(
        "A failed App Store release step keeps its exit code and message in the JSON envelope",
        arguments: [
            (ASCError.apiError(statusCode: 409, body: "conflict"), 30),
            (ASCError.invalidConfiguration(reason: "1.2.0 is IN_REVIEW"), 2),
        ])
    func releaseFailureEnvelope(cause: ASCError, exitCode: Int) async throws {
        let failure = ASCReleaseError(
            phase: .createSubmission, completed: ["set release type MANUAL on version v"], underlying: cause)
        let error = try #require(
            await #expect(throws: ShipItError.self) { try await mappingASCErrors { throw failure } })

        let envelope = JSONFormatter.errorEnvelope(action: "metadata", error: error, suggestions: [])
        let decoded = try JSONDecoder().decode(
            ActionResultEnvelope.self, from: Data(JSONReporter().encode(envelope).utf8))

        #expect(decoded.action == "metadata")
        #expect(decoded.status == "failure")
        #expect(decoded.payload?.objectValue?["exitCode"] == .int(exitCode))
        guard case .string(let message)? = decoded.payload?.objectValue?["error"] else {
            Issue.record("the envelope has no error message")
            return
        }
        #expect(message.contains(failure.localizedDescription))
        #expect(message.contains("Already completed: set release type MANUAL"))
    }
}
