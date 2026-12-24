import Foundation
import GoogleAuthKit
import GooglePlayKit
import Testing

@testable import ShipItKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct GooglePlayErrorBridgeTests {
    /// A failure type a later version of the Google packages might add.
    private struct LaterServiceError: GoogleServiceError {
        let googleAPIError: GoogleAPIError?
        var errorDescription: String? { "later failure with its own detail" }
    }

    private func bridged(_ error: any Error) async -> (any Error)? {
        do {
            try await mappingGoogleErrors { throw error }
            return nil
        } catch {
            return error
        }
    }

    @Test("Each Google API error keeps its exit code")
    func apiErrors() async throws {
        let underlying = NSError(domain: "GooglePlayErrorBridgeTests", code: 1)
        let cases: [(GoogleAPIError, Int32)] = [
            (.apiError(statusCode: 403, body: "forbidden"), 30),
            (.jwtGenerationFailed(underlying: underlying), 30),
            (.uploadFailed(asset: "app.aab", reason: "reset"), 30),
            (.invalidConfiguration(reason: "no key"), 2),
            (.decodingFailed(path: "/edits", type: "GooglePlayEdit", underlying: underlying), 30),
        ]

        for (error, exitCode) in cases {
            let result = try #require(await bridged(error) as? ShipItError)
            #expect(result.exitCode == exitCode, "\(error)")
        }
    }

    @Test("An unconfirmed commit names the release that may be on the track")
    func unconfirmedCommit() async throws {
        let error = GooglePlayCommitUnconfirmedError(
            packageName: "com.example.app", track: "internal", versionCode: 99, editID: "edit-1",
            underlying: CancellationError())

        let result = try #require(await bridged(error) as? ShipItError)

        guard case .uploadFailed(let asset, let reason) = result else {
            Issue.record("expected uploadFailed, got \(result)")
            return
        }
        #expect(asset == "version code 99 of com.example.app on track 'internal'")
        #expect(reason.hasPrefix("commit outcome unknown (edit edit-1)"))
    }

    @Test("An edit whose commit was not confirmed is never reported as safe to retry")
    func unconfirmedEditCommit() async throws {
        let causes: [any Error] = [
            URLError(.timedOut), GoogleAPIError.apiError(statusCode: 503, body: "busy"),
            GoogleAPIError.invalidConfiguration(reason: "x"),
        ]
        for cause in causes {
            let error = GooglePlayEditCommitUnconfirmedError(packageName: "com.example.app", editID: "edit-1", underlying: cause)
            let result = try #require(await bridged(error) as? ShipItError)
            guard case .uploadFailed(let asset, let reason) = result else {
                Issue.record("expected uploadFailed, got \(result)")
                continue
            }
            #expect(asset.contains("com.example.app"))
            #expect(reason.hasPrefix("commit outcome unknown (edit edit-1)"))
            #expect(result.retryPolicy == "verify_remote_state_first")
        }
    }

    @Test("An unfinished release is its own case, with the package's explanation")
    func unfinishedRelease() async throws {
        let error = GooglePlayUnfinishedReleaseError(
            packageName: "com.example.app", track: "beta",
            releases: [GooglePlayRelease(versionCodes: ["98"], status: .halted)])

        let result = try #require(await bridged(error) as? ShipItError)

        guard case .unfinishedPlayRelease(let track, let reason) = result else {
            Issue.record("expected unfinishedPlayRelease, got \(result)")
            return
        }
        #expect(track == "beta")
        #expect(reason.contains("halted (version codes 98)") && !reason.hasPrefix("Invalid configuration"))
        #expect(result.localizedDescription == error.localizedDescription)
        #expect(result.exitCode == 2)
    }

    @Test("A failure type added later keeps its own message and is classified by its root")
    func laterServiceError() async throws {
        let cases: [(GoogleAPIError?, Int32)] = [
            (.apiError(statusCode: 409, body: "conflict"), 30),
            (.invalidConfiguration(reason: "conflict"), 2),
            (nil, 30),
        ]

        for (root, exitCode) in cases {
            let result = try #require(await bridged(LaterServiceError(googleAPIError: root)) as? ShipItError)
            #expect(result.exitCode == exitCode)
            #expect(result.localizedDescription.contains("later failure with its own detail"))
        }
    }

    @Test("Nothing else escapes unmapped")
    func otherErrors() async throws {
        let result = try #require(await bridged(URLError(.timedOut)) as? ShipItError)

        guard case .apiError(let status, _) = result else {
            Issue.record("expected apiError, got \(result)")
            return
        }
        #expect(status == 0)
    }

    @Test("A ShipItError and a cancellation pass through unchanged")
    func passThrough() async throws {
        let shipIt = try #require(await bridged(ShipItError.missingTool(name: "java")) as? ShipItError)
        guard case .missingTool(let name) = shipIt else {
            Issue.record("expected missingTool, got \(shipIt)")
            return
        }
        #expect(name == "java")
        #expect(await bridged(CancellationError()) is CancellationError)
    }
}
