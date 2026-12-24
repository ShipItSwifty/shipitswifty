import AppStoreConnectKit
import Foundation
import Testing

@testable import ShipItKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("App Store Connect error bridge")
struct ASCErrorBridgeTests {
    private struct ForeignError: LocalizedError {
        var errorDescription: String? { "disk is full" }
    }

    /// An error type a later release of the package could add.
    private struct FutureError: AppStoreConnectError {
        var ascError: ASCError?
        var errorDescription: String? { "something new failed" }
    }

    private func mapped(_ error: any Error) async throws -> ShipItError {
        try #require(await #expect(throws: ShipItError.self) { try await mappingASCErrors { throw error } })
    }

    private func release(_ underlying: any Error) -> ASCReleaseError {
        ASCReleaseError(phase: .submit, completed: ["created review submission sub-1"], underlying: underlying)
    }

    @Test func decodingFailurePreservesDiagnosticsAndAPIExitCode() {
        let underlying = NSError(
            domain: "ASCErrorBridgeTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Missing required data field"]
        )
        let error = ShipItError(
            asc: ASCError.decodingFailed(path: "/v1/apps", type: "ASCListResponse<App>", underlying: underlying)
        )

        guard case .apiDecodingFailed(let path, let type, let cause) = error else {
            Issue.record("Expected an API decoding failure, got \(error)")
            return
        }
        #expect(path == "/v1/apps")
        #expect(type == "ASCListResponse<App>")
        #expect(cause.localizedDescription == "Missing required data field")
        #expect(error.exitCode == 30)
        #expect(error.localizedDescription.contains(path))
        #expect(error.localizedDescription.contains(type))
        #expect(error.localizedDescription.contains(cause.localizedDescription))
    }

    @Test(
        "The cause picks the exit code, wrapped in a release error or not",
        arguments: [
            (ASCError.apiError(statusCode: 409, body: "conflict"), Int32(30)),
            (.jwtGenerationFailed(underlying: JWTGeneratorError.missingPEMHeader), 30),
            (.uploadFailed(asset: "App.ipa", reason: "timeout"), 30),
            (.decodingFailed(path: "/v1/apps", type: "App", underlying: ForeignError()), 30),
            (.invalidConfiguration(reason: "no editable version"), 2),
        ])
    func exitCodes(error: ASCError, exitCode: Int32) async throws {
        let direct = try await mapped(error)
        #expect(direct.exitCode == exitCode)

        let wrapper = release(error)
        let wrapped = try await mapped(wrapper)
        #expect(wrapped.exitCode == exitCode)
        #expect(wrapped.localizedDescription.contains(wrapper.localizedDescription))
        #expect(wrapped.localizedDescription.contains("created review submission sub-1"))
    }

    @Test("A direct API error keeps its status and body")
    func directAPIError() async throws {
        guard case .apiError(429, "slow down") = try await mapped(ASCError.apiError(statusCode: 429, body: "slow down")) else {
            Issue.record("status or body changed")
            return
        }
    }

    @Test("A wrapped API error keeps its status")
    func wrappedStatus() async throws {
        guard case .apiError(401, let body) = try await mapped(release(ASCError.apiError(statusCode: 401, body: "no"))) else {
            Issue.record("status changed")
            return
        }
        #expect(body.hasPrefix("Failed to submit the review submission."))
    }

    @Test("An error without a known cause is an API failure with its own message")
    func unknownCauses() async throws {
        let errors: [any Error] = [
            release(URLError(.timedOut)), FutureError(), URLError(.notConnectedToInternet), ForeignError(),
        ]
        for error in errors {
            let result = try await mapped(error)
            guard case .apiError(0, let body) = result else {
                Issue.record("unexpected \(result)")
                continue
            }
            #expect(body == error.localizedDescription)
            #expect(result.exitCode == 30)
        }
    }

    @Test("A future error type is mapped by its cause")
    func futureErrorWithCause() async throws {
        let result = try await mapped(FutureError(ascError: .invalidConfiguration(reason: "x")))
        #expect(result.exitCode == 2)
        #expect(result.localizedDescription.contains("something new failed"))
    }

    @Test("A build that was uploaded but not found is never reported as safe to retry")
    func uploadedBuildNotFound() async throws {
        let causes: [(any Error)?] = [
            nil, ASCError.invalidConfiguration(reason: "x"), ASCError.apiError(statusCode: 429, body: "slow down"),
            ASCError.jwtGenerationFailed(underlying: JWTGeneratorError.missingPEMHeader),
        ]
        for cause in causes {
            let result = try await mapped(
                ASCUploadedBuildError(appID: "app-1", version: "1.2", buildNumber: "34", underlying: cause))
            guard case .uploadFailed("build 1.2 (34)", let reason) = result else {
                Issue.record("unexpected \(result)")
                continue
            }
            #expect(reason.contains("Do not upload it again"))
            #expect(result.retryPolicy == "verify_remote_state_first")
        }
    }

    @Test("ShipItError and cancellation pass through")
    func passThrough() async throws {
        let own = try await mapped(ShipItError.missingTool(name: "agvtool"))
        guard case .missingTool("agvtool") = own else {
            Issue.record("unexpected \(own)")
            return
        }
        await #expect(throws: CancellationError.self) { try await mappingASCErrors { throw CancellationError() } }
        let cancelled = await #expect(throws: URLError.self) { try await mappingASCErrors { throw URLError(.cancelled) } }
        #expect(cancelled?.code == .cancelled)
    }

    @Test("A successful value is returned")
    func success() async throws {
        #expect(try await mappingASCErrors { 7 } == 7)
    }
}
