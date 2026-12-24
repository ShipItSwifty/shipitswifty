import Foundation
import MobileCore
import ShipItKit

/// Formats output as machine-readable JSON for CI systems.
///
/// Used by CLI commands when `--output json` is selected.
/// All output follows the `ActionResultEnvelope` schema.
public struct JSONFormatter: Sendable {
    private let reporter: JSONReporter

    public init(prettyPrint: Bool = true) {
        self.reporter = JSONReporter(prettyPrint: prettyPrint)
    }

    /// Print an action result as a JSON envelope.
    ///
    /// - Parameters:
    ///   - action: The action name.
    ///   - result: The Codable result value.
    /// - Throws: When the result cannot be encoded. Nothing is printed, so no success is reported.
    public func printResult<T: Codable & Sendable>(action: String, result: T) throws {
        let data = try JSONEncoder().encode(result)
        let payload = try JSONDecoder().decode(JSONValue.self, from: data)
        print(try reporter.encode(ActionResultEnvelope(action: action, status: "success", payload: payload)))
    }

    /// Print the envelope for an action that completed but whose result could not be encoded.
    public func printUnencodableResult(action: String, message: String) {
        let envelope = ActionResultEnvelope(
            action: action,
            status: "failure",
            payload: .object([
                "error": .string(message),
                "exitCode": .int(1),
                "actionCompleted": .bool(true),
            ])
        )
        if let json = try? reporter.encode(envelope) {
            print(json)
        }
    }

    /// Print an error as a JSON envelope.
    ///
    /// - Parameters:
    ///   - action: The action name that failed.
    ///   - error: The error that occurred.
    public func printError(action: String, error: ShipItError, suggestions: [String] = []) {
        if let json = try? reporter.encode(Self.errorEnvelope(action: action, error: error, suggestions: suggestions)) {
            print(json)
        }
    }

    /// The envelope ``printError(action:error:suggestions:)`` prints.
    static func errorEnvelope(action: String, error: ShipItError, suggestions: [String]) -> ActionResultEnvelope {
        ActionResultEnvelope(
            action: action,
            status: "failure",
            payload: .object([
                "code": .string(error.diagnosticCode),
                "retryPolicy": .string(error.retryPolicy),
                "error": .string(ArgumentRedactor().sanitize(error.errorDescription ?? error.localizedDescription)),
                "exitCode": .int(Int(error.exitCode)),
                "suggestions": .array(suggestions.map { .string($0) }),
            ])
        )
    }
}
