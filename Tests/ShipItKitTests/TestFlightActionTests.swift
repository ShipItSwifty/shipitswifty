#if os(macOS)
import AppStoreConnectKit
import Foundation
import MobileCore
import SwiftyShell
import Testing
import TestCommons

@testable import ShipItKit

@Suite("TestFlightAction", .serialized)
struct TestFlightActionTests {

    @Test("distributes uploaded build using app beta groups and 204 relationship response")
    func distributesBuildToRequestedGroups() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let tempDirectory = scratch.url

        let ipaURL = tempDirectory.appendingPathComponent("Example.ipa")
        try Data("ipa-data".utf8).write(to: ipaURL)

        nonisolated(unsafe) var betaGroupQuery: [String: String] = [:]

        let executor = MockExecutor { command, _ in
            // xcrun altool --upload-app → success
            if command.arguments.first == "altool" {
                return ShellOutput(stdout: "", stderr: "", exitCode: 0)
            }
            // Typed plutil pipeline stage returns build version "1".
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

            // App lookup
            if path == "/v1/apps", query["filter[bundleId]"] == "com.example.app" {
                return .json([
                    "data": [
                        [
                            "id": "app-1",
                            "attributes": ["bundleId": "com.example.app", "name": "Example"],
                        ]
                    ]
                ])
            }

            // Build lookup after altool upload (polling the app's builds)
            if path == "/v1/builds", query["filter[app]"] == "app-1" {
                return .uploadedBuild(id: "build-123", version: "1", buildNumber: "1")
            }

            // Build processing status check
            if path == "/v1/builds/build-123", request.httpMethod == "GET" {
                return .json([
                    "data": [
                        "id": "build-123",
                        "attributes": ["processingState": "VALID", "version": "1"],
                    ]
                ])
            }

            // Beta groups
            if path == "/v1/betaGroups", request.httpMethod == "GET" {
                betaGroupQuery = query
                return .json([
                    "data": [
                        [
                            "id": "group-1",
                            "attributes": ["name": "Internal QA"],
                        ]
                    ]
                ])
            }

            // Distribute to group
            if path == "/v1/betaGroups/group-1/relationships/builds", request.httpMethod == "POST" {
                return .empty(statusCode: 204)
            }

            return .error(statusCode: 404, body: "not found")
        }
        defer { stub.invalidate() }
        let session = stub.session

        let base = ActionContext.mock(executor: executor)
        let shell = isolatedShell(from: base.shell, executor: executor)
        let client = AppStoreConnectClient(
            keyID: "TESTKEY",
            issuerID: "test-issuer",
            privateKeyData: Data("placeholder".utf8),
            session: session,
            tokenProvider: { "test-token" }
        )
        let context = ActionContext(
            shell: shell,
            logger: base.logger,
            config: ResolvedConfig(
                bundleID: "com.example.app",
                ascKeyID: "TESTKEY",
                ascIssuerID: "test-issuer",
                ascPrivateKeyData: Data(
                    "-----BEGIN PRIVATE KEY-----\nfake\n-----END PRIVATE KEY-----\n".utf8
                )
            ),
            appStoreConnect: client,
            platform: .ios
        )

        let result = try await TestFlightAction().run(
            with: .init(
                ipa: ipaURL.path,
                groups: ["Internal QA"],
                skipWaitingForBuildProcessing: false
            ),
            context: context
        )

        #expect(result.buildID == "build-123")
        #expect(result.processingComplete)
        #expect(result.distributedGroups == ["Internal QA"])
        #expect(betaGroupQuery["filter[app]"] == "app-1")
        #expect(betaGroupQuery["filter[builds]"] == nil)
    }

    @Test("skip waiting with no groups does not resolve build ID")
    func skipsBuildLookupWhenWaitingAndDistributionAreDisabled() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let tempDirectory = scratch.url

        let ipaURL = tempDirectory.appendingPathComponent("Example.ipa")
        try Data("ipa-data".utf8).write(to: ipaURL)

        nonisolated(unsafe) var ascWasCalled = false

        let executor = MockExecutor { _, _ in
            ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        let stub = try StubbedURLSession { _ in
            ascWasCalled = true
            return .error(statusCode: 500, body: "unexpected request")
        }
        defer { stub.invalidate() }
        let session = stub.session

        let base = ActionContext.mock(executor: executor)
        let shell = isolatedShell(from: base.shell, executor: executor)
        let client = AppStoreConnectClient(
            keyID: "TESTKEY",
            issuerID: "test-issuer",
            privateKeyData: Data("placeholder".utf8),
            session: session,
            tokenProvider: { "test-token" }
        )
        let context = ActionContext(
            shell: shell,
            logger: base.logger,
            config: ResolvedConfig(
                bundleID: "com.example.app",
                ascKeyID: "TESTKEY",
                ascIssuerID: "test-issuer",
                ascPrivateKeyData: Data(
                    "-----BEGIN PRIVATE KEY-----\nfake\n-----END PRIVATE KEY-----\n".utf8
                ),
                skipWaitingForBuildProcessing: true
            ),
            appStoreConnect: client,
            platform: .ios
        )

        let result = try await TestFlightAction().run(
            with: .init(ipa: ipaURL.path),
            context: context
        )

        #expect(result.buildID == nil)
        #expect(result.processingComplete == false)
        #expect(result.distributedGroups.isEmpty)
        #expect(ascWasCalled == false)
    }

    @Test("Flutter iOS TestFlight discovers IPA from flutter archive output")
    func discoversFlutterIPAOutput() async throws {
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
                return ShellOutput(stdout: "1\n", stderr: "", exitCode: 0)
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
                return .uploadedBuild(id: "build-123", version: "1", buildNumber: "1")
            }
            return .error(statusCode: 404, body: "not found")
        }
        defer { stub.invalidate() }
        let session = stub.session

        let base = ActionContext.mock(executor: executor)
        let shell = ShellContext(
            executor: executor,
            searchPaths: base.shell.searchPaths,
            environment: base.shell.environment.merging(["HOME": tempDirectory.path, "TMPDIR": tempDirectory.path]) { _, new in new },
            workingDirectory: tempDirectory.path,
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
        let context = ActionContext(
            shell: shell,
            logger: base.logger,
            config: ResolvedConfig(
                bundleID: "com.example.app",
                ascKeyID: "TESTKEY",
                ascIssuerID: "test-issuer",
                ascPrivateKeyData: Data("-----BEGIN PRIVATE KEY-----\nfake\n-----END PRIVATE KEY-----\n".utf8),
                skipWaitingForBuildProcessing: true,
                iosBuildSystem: .flutter
            ),
            appStoreConnect: client,
            platform: .ios
        )

        let result = try await TestFlightAction().run(
            with: .init(skipWaitingForBuildProcessing: true),
            context: context
        )

        #expect(result.buildID == nil)
    }

    // MARK: - Failures after and before the upload

    /// Uploads to two groups on a stubbed App Store Connect whose build is in `state`.
    ///
    /// Returns the error, whether `altool` ran, and the groups the build was attached to.
    private func distribute(
        state: String, groups: [String], skipWaiting: Bool = false, listedBundleID: String = "com.example.app",
        failing failingPath: String? = nil
    ) async throws -> (error: ShipItError?, uploaded: Bool, attached: [String]) {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let ipa = scratch.url.appendingPathComponent("Example.ipa")
        try Data("ipa-data".utf8).write(to: ipa)

        nonisolated(unsafe) var uploaded = false
        nonisolated(unsafe) var attached: [String] = []
        let executor = MockExecutor { command, _ in
            if command.arguments.first == "altool" { uploaded = true }
            if command.arguments.contains("CFBundleIdentifier") { return ShellOutput(stdout: "com.example.app\n", exitCode: 0) }
            return ShellOutput(stdout: command.executableName == "plutil" ? "1\n" : "", stderr: "", exitCode: 0)
        }
        let stub = try StubbedURLSession { request in
            let path = request.url?.path ?? ""
            if path == failingPath { return .error(statusCode: 403, body: "forbidden") }
            switch path {
            case "/v1/apps":
                return .json(["data": [["id": "app-1", "attributes": ["bundleId": listedBundleID]]]])
            case "/v1/builds":
                return .uploadedBuild(id: "build-1", version: "1", buildNumber: "1")
            case "/v1/builds/build-1":
                return .json(["data": ["id": "build-1", "attributes": ["processingState": state, "version": "1"]]])
            case "/v1/betaGroups":
                return .json(["data": [["id": "group-1", "attributes": ["name": "Internal QA"]]]])
            case "/v1/betaGroups/group-1/relationships/builds":
                attached.append("group-1")
                return .empty(statusCode: 204)
            default:
                return .error(statusCode: 404, body: "not found")
            }
        }
        defer { stub.invalidate() }

        let base = ActionContext.mock(executor: executor)
        let context = ActionContext(
            shell: isolatedShell(from: base.shell, executor: executor),
            logger: base.logger,
            config: ResolvedConfig(
                bundleID: "com.example.app", ascKeyID: "TESTKEY", ascIssuerID: "test-issuer",
                ascPrivateKeyData: Data("-----BEGIN PRIVATE KEY-----\nfake\n-----END PRIVATE KEY-----\n".utf8)),
            appStoreConnect: AppStoreConnectClient(
                keyID: "TESTKEY", issuerID: "test-issuer", privateKeyData: Data("placeholder".utf8), session: stub.session,
                tokenProvider: { "test-token" }),
            platform: .ios)
        do {
            _ = try await TestFlightAction(processingWait: .init(attempts: 2, delay: .milliseconds(1))).run(
                with: .init(ipa: ipa.path, groups: groups, skipWaitingForBuildProcessing: skipWaiting), context: context)
            return (nil, uploaded, attached)
        } catch let error as ShipItError {
            return (error, uploaded, attached)
        }
    }

    @Test("A build Apple cannot process, or has not processed in time, fails the step", arguments: ["FAILED", "INVALID", "PROCESSING"])
    func unprocessedBuildFails(state: String) async throws {
        let result = try await distribute(state: state, groups: ["Internal QA"])
        guard case .uploadFailed? = result.error else {
            Issue.record("Expected uploadFailed, got \(String(describing: result.error))")
            return
        }
        #expect(result.uploaded)
        #expect(result.attached.isEmpty)
    }

    @Test(
        "A store error after the upload says the build is uploaded and must not be uploaded again",
        arguments: ["/v1/builds/build-1", "/v1/betaGroups/group-1/relationships/builds"])
    func storeErrorAfterUpload(path: String) async throws {
        let result = try await distribute(state: "VALID", groups: ["Internal QA"], failing: path)
        #expect(result.uploaded)
        guard case .uploadFailed(let asset, let reason)? = result.error else {
            Issue.record("Expected uploadFailed, got \(String(describing: result.error))")
            return
        }
        #expect(asset == "build-1")
        #expect(reason.contains("the build was uploaded"))
        #expect(reason.contains("Internal QA"))
        #expect(reason.contains("do not upload it again"))
    }

    @Test("Without groups a processing timeout still succeeds")
    func timeoutWithoutGroups() async throws {
        #expect(try await distribute(state: "PROCESSING", groups: []).error == nil)
    }

    @Test("An unknown beta group fails before the upload and distributes to nobody")
    func unknownGroup() async throws {
        let result = try await distribute(state: "VALID", groups: ["Internal QA", "Typo"])
        #expect(result.error?.errorDescription?.contains("Typo") == true)
        #expect(!result.uploaded)
        #expect(result.attached.isEmpty)
    }

    @Test("An app whose bundle ID only starts the same is not the app, and nothing is uploaded")
    func otherAppIsNotMatched() async throws {
        let result = try await distribute(state: "VALID", groups: ["Typo"], listedBundleID: "com.example.app.beta")
        #expect(result.error?.exitCode == 2)
        #expect(result.error?.localizedDescription.contains("Internal QA") == false, "the other app's groups were read")
        #expect(!result.uploaded)
        #expect(result.attached.isEmpty)
    }

    @Test("Groups cannot be combined with skipping build processing")
    func groupsWithSkippedProcessing() async throws {
        let result = try await distribute(state: "VALID", groups: ["Internal QA"], skipWaiting: true)
        #expect(result.error != nil)
        #expect(!result.uploaded)

        func issues(_ options: [String: JSONValue], _ config: ResolvedConfig) -> [ValidationIssue] {
            TestFlightAction.validationRules.compactMap {
                $0.evaluate(
                    context: .init(options: options, stepIndex: 0, allSteps: [.init(action: "testflight")], config: config))
            }
        }
        let config = ResolvedConfig(
            bundleID: "com.example.app", skipWaitingForBuildProcessing: true, testFlightGroups: ["Internal QA"])
        #expect(issues(["ipa": .string("a.ipa")], config).count == 1)
        #expect(issues(["ipa": .string("a.ipa"), "groups": .array([])], config).isEmpty)
        #expect(issues(["ipa": .string("a.ipa"), "skip_waiting_for_build_processing": .bool(false)], config).isEmpty)
    }

    // MARK: - Helpers

    private func isolatedShell(from shell: ShellContext, executor: MockExecutor) -> ShellContext {
        let homeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("shipit-testflight-home-\(UUID().uuidString)", isDirectory: true)
        return ShellContext(
            executor: executor,
            searchPaths: shell.searchPaths,
            environment: shell.environment.merging(["HOME": homeURL.path]) { _, new in new },
            workingDirectory: shell.workingDirectory,
            defaultTimeout: shell.defaultTimeout,
            defaultOutputLimit: shell.defaultOutputLimit
        )
    }
}
#endif
