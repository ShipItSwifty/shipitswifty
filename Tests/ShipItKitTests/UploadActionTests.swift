#if os(macOS)
import AppStoreConnectKit
import Foundation
import MobileCore
import SwiftyShell
import TestCommons
import Testing

@testable import ShipItKit

@Suite("UploadAction", .serialized)
struct UploadActionTests {

    @Test("UploadAction uploads IPA and returns build id")
    func uploadsIPA() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let tempDirectory = scratch.url

        let ipaURL = tempDirectory.appendingPathComponent("Example.ipa")
        try Data("ipa-data".utf8).write(to: ipaURL)

        let executor = MockExecutor { command, _ in
            // xcrun altool --upload-app → success
            if command.arguments.first == "altool" {
                return ShellOutput(stdout: "", stderr: "", exitCode: 0)
            }
            // Typed plutil pipeline stage returns the build version.
            if command.arguments.contains("CFBundleIdentifier") { return ShellOutput(stdout: "com.example.app\n", exitCode: 0) }
            if command.executableName == "plutil" {
                return ShellOutput(stdout: "1\n", stderr: "", exitCode: 0)
            }
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }

        let stub = try StubbedURLSession { request in
            let path = request.url?.path ?? ""
            let queryItems = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(uniqueKeysWithValues: queryItems.map { ($0.name, $0.value ?? "") })

            if path == "/v1/apps" {
                return .json([
                    "data": [
                        [
                            "id": "app-1",
                            "attributes": ["bundleId": "com.example.app", "name": "Example"],
                        ]
                    ]
                ])
            }
            // Build lookup after altool upload
            if path == "/v1/builds", query["filter[app]"] == "app-1" {
                return .uploadedBuild(id: "build-123", version: "1", buildNumber: "1")
            }
            return .error(statusCode: 404, body: "not found")
        }
        defer { stub.invalidate() }
        let session = stub.session

        let context = makeContext(executor: executor, session: session, bundleID: "com.example.app")
        let result = try await UploadAction().run(
            with: .init(ipaPath: ipaURL.path),
            context: context
        )

        #expect(result.buildID == "build-123")
    }

    /// Uploads and submits build `build-999` on a stubbed App Store Connect that reports it in `state`.
    private func submit(
        state: String = "VALID", versionState: String = "PREPARE_FOR_SUBMISSION", submitStatus: Int = 200,
        phasedRelease: Bool = false
    ) async throws -> (result: UploadAction.Result?, error: ShipItError?, uploads: Int, writes: [(path: String, body: String)]) {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let ipaURL = scratch.url.appendingPathComponent("Example.ipa")
        try Data("ipa-data".utf8).write(to: ipaURL)

        nonisolated(unsafe) var uploads = 0
        let executor = MockExecutor { command, _ in
            if command.arguments.first == "altool" { uploads += 1 }
            if command.arguments.contains("CFBundleIdentifier") { return ShellOutput(stdout: "com.example.app\n", exitCode: 0) }
            return ShellOutput(stdout: command.executableName == "plutil" ? "2\n" : "", stderr: "", exitCode: 0)
        }
        let stub = try StubbedURLSession { request in
            let version: [String: Any] = [
                "id": "version-1", "attributes": ["versionString": "2", "appVersionState": versionState],
            ]
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/v1/apps"):
                return .json(["data": [["id": "app-1", "attributes": ["bundleId": "com.example.app"]]]])
            case ("GET", "/v1/builds"):
                return .uploadedBuild(id: "build-999", version: "2", buildNumber: "2")
            case ("GET", "/v1/builds/build-999"):
                return .json(["data": ["id": "build-999", "attributes": ["processingState": state, "version": "2"]]])
            case ("GET", "/v1/apps/app-1/appStoreVersions"):
                return .json(["data": [version]])
            case ("PATCH", "/v1/appStoreVersions/version-1/relationships/build"):
                return .empty(statusCode: 204)
            case ("GET", "/v1/appStoreVersions/version-1"), ("PATCH", "/v1/appStoreVersions/version-1"):
                return .json(["data": version])
            case ("GET", "/v1/appStoreVersions/version-1/appStoreVersionPhasedRelease"):
                return .error(statusCode: 404, body: "none")
            case ("POST", "/v1/appStoreVersionPhasedReleases"):
                return .json(["data": ["id": "phased-1"]])
            case ("GET", "/v1/reviewSubmissions"):
                return .json(["data": []])
            case ("POST", "/v1/reviewSubmissions"):
                return .json(["data": ["id": "review-123"]])
            case ("POST", "/v1/reviewSubmissionItems"):
                return .json(["data": ["id": "item-1"]])
            case ("PATCH", "/v1/reviewSubmissions/review-123"):
                return .json(["data": ["id": "review-123"]], statusCode: submitStatus)
            default:
                return .error(statusCode: 404, body: "not found")
            }
        }
        defer { stub.invalidate() }

        let context = makeContext(executor: executor, session: stub.session, bundleID: "com.example.app", submitForReview: true)
        var result: UploadAction.Result?
        var failure: ShipItError?
        do {
            result = try await UploadAction(processingWait: .init(attempts: 2, delay: .milliseconds(1))).run(
                with: .init(ipaPath: ipaURL.path, phasedRelease: phasedRelease), context: context)
        } catch let error as ShipItError {
            failure = error
        }
        let writes = stub.requests.filter { $0.httpMethod != "GET" }.map {
            (path: $0.url?.path ?? "", body: String(decoding: $0.httpBody ?? Data(), as: UTF8.self))
        }
        return (result, failure, uploads, writes)
    }

    @Test("Submitting attaches the uploaded build before anything else changes")
    func submitsTheUploadedBuild() async throws {
        let run = try await submit()

        #expect(run.result?.buildID == "build-999")
        #expect(run.result?.reviewSubmissionID == "review-123")
        let first = try #require(run.writes.first)
        #expect(first.path == "/v1/appStoreVersions/version-1/relationships/build")
        #expect(first.body.contains("build-999"))
    }

    @Test("A phased release leaves the release to a person unless automatic release is on")
    func phasedReleaseStaysManual() async throws {
        let run = try await submit(phasedRelease: true)

        #expect(run.error == nil)
        #expect(run.writes.contains { $0.path == "/v1/appStoreVersions/version-1" && $0.body.contains("MANUAL") })
        #expect(run.writes.contains { $0.path == "/v1/appStoreVersionPhasedReleases" })
    }

    @Test("A build that is not processed in time is not submitted, and must not be uploaded again")
    func unprocessedBuildIsNotSubmitted() async throws {
        let run = try await submit(state: "PROCESSING")

        guard case .uploadFailed("build-999", let reason)? = run.error else {
            Issue.record("Expected uploadFailed, got \(String(describing: run.error))")
            return
        }
        #expect(reason.contains("do not upload it again"))
        #expect(run.uploads == 1)
        #expect(run.writes.isEmpty)
    }

    @Test("A build Apple rejects is reported as rejected")
    func rejectedBuild() async throws {
        let run = try await submit(state: "INVALID")

        #expect(run.error?.localizedDescription.contains("could not process the build") == true)
        #expect(run.error?.localizedDescription.contains("Submit it in App Store Connect") == false)
        #expect(run.writes.isEmpty)
    }

    @Test(
        "A submission that fails after the upload is never reported as safe to retry")
    func failedSubmission() async throws {
        let run = try await submit(submitStatus: 409)

        let error = try #require(run.error)
        #expect(error.retryPolicy == "verify_remote_state_first")
        #expect(error.localizedDescription.contains("do not upload it again"))
    }

    @Test("A build that App Store Connect lists only after ten checks is still found")
    func slowListing() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let ipaURL = scratch.url.appendingPathComponent("Example.ipa")
        try Data("ipa-data".utf8).write(to: ipaURL)
        let executor = MockExecutor { command, _ in
            if command.arguments.contains("CFBundleIdentifier") { return ShellOutput(stdout: "com.example.app\n", exitCode: 0) }
            return ShellOutput(stdout: command.executableName == "plutil" ? "1\n" : "", exitCode: 0)
        }
        nonisolated(unsafe) var checks = 0
        let stub = try StubbedURLSession { request in
            if request.url?.path == "/v1/apps" {
                return .json(["data": [["id": "app-1", "attributes": ["bundleId": "com.example.app"]]]])
            }
            checks += 1
            return checks < 40 ? .json(["data": []]) : .uploadedBuild(id: "build-1", version: "1", buildNumber: "1")
        }
        defer { stub.invalidate() }

        let standard = BuildListingWait.standard
        #expect(standard.attempts * Int(standard.delaySeconds) == 1800)
        let result = try await UploadAction(
            processingWait: .standard, listingWait: .init(attempts: standard.attempts, delaySeconds: 0)
        ).run(
            with: .init(ipaPath: ipaURL.path), context: makeContext(executor: executor, session: stub.session, bundleID: "com.example.app"))
        #expect(result.buildID == "build-1")
    }

    @Test("UploadAction discovers Flutter IPA output when export directory is absent")
    func uploadDiscoversFlutterIPAOutput() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let tempDirectory = scratch.url

        let ipaDirectory = tempDirectory.appendingPathComponent("build/ios/ipa", isDirectory: true)
        try FileManager.default.createDirectory(at: ipaDirectory, withIntermediateDirectories: true)
        try Data("ipa-data".utf8).write(to: ipaDirectory.appendingPathComponent("Example.ipa"))

        let executor = MockExecutor { command, _ in
            if command.arguments.first == "altool" {
                return ShellOutput(stdout: "", stderr: "", exitCode: 0)
            }
            if command.arguments.contains("CFBundleIdentifier") { return ShellOutput(stdout: "com.example.app\n", exitCode: 0) }
            if command.executableName == "plutil" {
                return ShellOutput(stdout: "3\n", stderr: "", exitCode: 0)
            }
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        let stub = try StubbedURLSession { request in
            let path = request.url?.path ?? ""
            let queryItems = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(uniqueKeysWithValues: queryItems.map { ($0.name, $0.value ?? "") })
            if path == "/v1/apps" {
                return .json(["data": [["id": "app-1", "attributes": ["bundleId": "com.example.app"]]]])
            }
            if path == "/v1/builds", query["filter[app]"] == "app-1" {
                return .uploadedBuild(id: "build-333", version: "3", buildNumber: "3")
            }
            return .error(statusCode: 404, body: "not found")
        }
        defer { stub.invalidate() }
        let session = stub.session

        let context = makeContext(
            executor: executor,
            session: session,
            bundleID: "com.example.app",
            iosBuildSystem: .flutter,
            workingDirectory: tempDirectory.path
        )
        let result = try await UploadAction().run(with: .init(), context: context)

        #expect(result.buildID == "build-333")
    }

    // MARK: - Helpers

    private func makeContext(
        executor: MockExecutor,
        session: URLSession,
        bundleID: String,
        submitForReview: Bool = false,
        iosBuildSystem: AppFramework = .native,
        workingDirectory: String? = nil
    ) -> ActionContext {
        let base = ActionContext.mock(executor: executor)
        let homeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("shipit-upload-action-home-\(UUID().uuidString)", isDirectory: true)
        let shell = ShellContext(
            executor: executor,
            searchPaths: base.shell.searchPaths,
            environment: base.shell.environment.merging(["HOME": homeURL.path]) { _, new in new },
            workingDirectory: workingDirectory ?? base.shell.workingDirectory,
            defaultTimeout: base.shell.defaultTimeout,
            defaultOutputLimit: base.shell.defaultOutputLimit
        )
        let client = AppStoreConnectClient(
            keyID: "TESTKEY",
            issuerID: "test-issuer",
            privateKeyData: Data("placeholder".utf8),
            session: session,
            tokenProvider: { "test-token" }
        )
        return ActionContext(
            shell: shell,
            logger: base.logger,
            config: ResolvedConfig(
                bundleID: bundleID,
                ascKeyID: "TESTKEY",
                ascIssuerID: "test-issuer",
                ascPrivateKeyData: Data(
                    "-----BEGIN PRIVATE KEY-----\nfake\n-----END PRIVATE KEY-----\n".utf8
                ),
                submitForReview: submitForReview,
                iosBuildSystem: iosBuildSystem
            ),
            appStoreConnect: client,
            platform: .ios
        )
    }
}
#endif
