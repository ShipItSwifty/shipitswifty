#if os(macOS)
import AppStoreConnectKit
import Foundation
import Logging
import MobileCore
import SwiftyShell
import Synchronization
import TestCommons
import Testing

@testable import ShipItKit

/// One IPA and one app on a stubbed App Store Connect.
private struct Store: Sendable {
    /// `CFBundleShortVersionString`, `CFBundleVersion` and `CFBundleIdentifier` of the IPA.
    var ipaVersion = "2.0"
    var ipaBundleID = "com.example.app"
    /// The app's versions, newest last: version string and state.
    var versions: [(String, String)] = [("2.0", "PREPARE_FOR_SUBMISSION")]
    var processingState = "VALID"
    var externalState = "READY_FOR_BETA_SUBMISSION"
    /// Locales that have a "What to Test" text already.
    var localizations: [String] = []
    /// `METHOD /path` that answers 409.
    var failing: String?

    struct Run {
        var error: (any Error)?
        /// Whether `altool` ran.
        var uploads: Int
        /// `METHOD /path body` of every request that changes something, in order.
        var writes: [String]
    }

    private func respond(_ request: URLRequest) -> StubResponse {
        let route = "\(request.httpMethod ?? "GET") \(request.url?.path ?? "")"
        if route == failing { return .error(statusCode: 409, body: "conflict") }
        func version(_ index: Int) -> [String: Any] {
            [
                "id": "version-\(versions[index].0)",
                "attributes": [
                    "versionString": versions[index].0, "appVersionState": versions[index].1, "createdDate": "2026-01-0\(index + 1)",
                ],
            ]
        }
        switch route {
        case "GET /v1/apps":
            return .json(["data": [["id": "app-1", "attributes": ["bundleId": "com.example.app", "primaryLocale": "de-DE"]]]])
        case "GET /v1/apps/app-1":
            return .json(["data": ["id": "app-1", "attributes": ["bundleId": "com.example.app", "primaryLocale": "de-DE"]]])
        case "GET /v1/builds":
            return .uploadedBuild(id: "build-1", version: ipaVersion, buildNumber: "7")
        case "GET /v1/builds/build-1":
            return .json(["data": ["id": "build-1", "attributes": ["processingState": processingState, "version": "7"]]])
        case "GET /v1/builds/build-1/buildBetaDetail":
            return .json(["data": ["id": "build-1", "attributes": ["externalBuildState": externalState]]])
        case "GET /v1/builds/build-1/betaBuildLocalizations":
            return .json(["data": localizations.map { ["id": "loc-\($0)", "attributes": ["locale": $0]] }])
        case "GET /v1/betaGroups":
            return .json([
                "data": [
                    ["id": "in", "attributes": ["name": "Staff", "isInternalGroup": true]],
                    ["id": "out", "attributes": ["name": "Public", "isInternalGroup": false]],
                ]
            ])
        case "POST /v1/betaGroups/in/relationships/builds", "POST /v1/betaGroups/out/relationships/builds":
            return .empty(statusCode: 204)
        case "GET /v1/apps/app-1/appStoreVersions":
            return .json(["data": versions.indices.map(version)])
        case "GET /v1/apps/app-1/appInfos":
            return .json(["data": [["id": "info-1", "attributes": ["state": "PREPARE_FOR_SUBMISSION"]]]])
        case "GET /v1/reviewSubmissions":
            return .json(["data": []])
        case "POST /v1/appStoreVersions":
            return .json(["data": ["id": "version-new"]])
        default:
            if let index = versions.indices.first(where: { route == "GET /v1/appStoreVersions/version-\(versions[$0].0)" }) {
                return .json(["data": version(index)])
            }
            if route.hasSuffix("/relationships/build") { return .empty(statusCode: 204) }
            if route.hasPrefix("GET") { return .json(["data": []]) }
            return .json(["data": ["id": "created-1"]])
        }
    }

    func run(
        customize: (inout ActionContext) -> Void = { _ in },
        _ body: (ActionContext, _ ipa: String, _ directory: URL) async throws -> Void
    ) async throws -> Run {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let ipa = scratch.url.appendingPathComponent("Example.ipa")
        try Data("ipa".utf8).write(to: ipa)
        let locale = scratch.url.appendingPathComponent("metadata/en-US")
        try FileManager.default.createDirectory(at: locale, withIntermediateDirectories: true)
        try "Notes".write(to: locale.appendingPathComponent("release_notes.txt"), atomically: true, encoding: .utf8)

        let uploads = Mutex(0)
        let executor = MockExecutor { command, _ in
            if command.arguments.first == "altool" { uploads.withLock { $0 += 1 } }
            guard command.executableName == "plutil" else { return ShellOutput(exitCode: 0) }
            let values = ["CFBundleShortVersionString": ipaVersion, "CFBundleVersion": "7", "CFBundleIdentifier": ipaBundleID]
            return ShellOutput(stdout: values.first { command.arguments.contains($0.key) }?.value ?? "", exitCode: 0)
        }
        let stub = try StubbedURLSession { respond($0) }
        defer { stub.invalidate() }
        let base = ActionContext.mock(executor: executor)
        var context = ActionContext(
            shell: ShellContext(
                executor: executor,
                environment: base.shell.environment.merging(["HOME": scratch.url.path]) { $1 }),
            logger: base.logger,
            config: ResolvedConfig(
                bundleID: "com.example.app", ascKeyID: "TESTKEY", ascIssuerID: "test-issuer",
                ascPrivateKeyData: Data("placeholder".utf8)),
            appStoreConnect: AppStoreConnectClient(
                keyID: "TESTKEY", issuerID: "test-issuer", privateKeyData: Data("placeholder".utf8), session: stub.session,
                tokenProvider: { "test-token" }),
            platform: .ios)
        customize(&context)
        var failure: (any Error)?
        do { try await body(context, ipa.path, scratch.url.appendingPathComponent("metadata")) } catch { failure = error }
        let writes = stub.requests.filter { $0.httpMethod != "GET" }.map {
            "\($0.httpMethod ?? "") \($0.url?.path ?? "") \(String(decoding: $0.httpBody ?? Data(), as: UTF8.self))"
        }
        return Run(error: failure, uploads: uploads.withLock { $0 }, writes: writes)
    }
}

private let quickWait = BuildProcessingWait(attempts: 2, delay: .milliseconds(1))

@Suite("App Store version of an uploaded build", .serialized)
struct UploadedVersionTests {
    private func upload(_ store: Store) async throws -> Store.Run {
        try await store.run { context, ipa, _ in
            _ = try await UploadAction(processingWait: quickWait).run(with: .init(ipaPath: ipa, submitForReview: true), context: context)
        }
    }

    @Test("An IPA for another version than the one it would be attached to is not uploaded")
    func mismatch() async throws {
        let run = try await upload(Store(versions: [("1.0", "READY_FOR_DISTRIBUTION"), ("3.0", "PREPARE_FOR_SUBMISSION")]))
        let message = try #require(run.error).localizedDescription
        #expect(message.contains("2.0") && message.contains("3.0") && message.contains("Nothing was uploaded"))
        #expect((run.error as? ShipItError)?.exitCode == 2)
        #expect(run.uploads == 0)
        #expect(run.writes.isEmpty)
    }

    @Test("A version in review leaves nothing to submit the build to, so it is not uploaded")
    func blocked() async throws {
        let run = try await upload(Store(versions: [("2.0", "IN_REVIEW")]))
        #expect(run.error?.localizedDescription.contains("IN_REVIEW") == true)
        #expect(run.uploads == 0)
    }

    @Test("App Store Connect's spelling of a version is the same version", arguments: [("2.0", "2.0.0"), ("2026.01.05", "2026.1.5")])
    func spelling(ipa: String, listed: String) async throws {
        let run = try await upload(Store(ipaVersion: ipa, versions: [(listed, "PREPARE_FOR_SUBMISSION")]))
        #expect(run.error == nil)
        #expect(run.writes.first?.hasPrefix("PATCH /v1/appStoreVersions/version-\(listed)/relationships/build") == true)
    }

    @Test("A version that has to be created gets the IPA's version")
    func created() async throws {
        let run = try await upload(Store(versions: [("1.0", "READY_FOR_DISTRIBUTION")]))
        #expect(run.error == nil)
        #expect(run.writes.first?.hasPrefix("POST /v1/appStoreVersions ") == true)
        #expect(run.writes.first?.contains(#""versionString":"2.0""#) == true)
        #expect(run.writes.contains { $0.hasPrefix("PATCH /v1/appStoreVersions/version-new/relationships/build") })
    }

    @Test("Without a submission no App Store version is looked at")
    func uploadOnly() async throws {
        let run = try await Store(versions: [("3.0", "IN_REVIEW")]).run { context, ipa, _ in
            let result = try await UploadAction().run(with: .init(ipaPath: ipa), context: context)
            #expect(result.version == "2.0")
        }
        #expect(run.error == nil)
        #expect(run.uploads == 1)
    }

    @Test("An IPA of another app is not uploaded", arguments: [false, true])
    func otherApp(testFlight: Bool) async throws {
        let run = try await Store(ipaBundleID: "com.example.other").run { context, ipa, _ in
            if testFlight {
                _ = try await TestFlightAction(processingWait: quickWait).run(with: .init(ipa: ipa), context: context)
            } else {
                _ = try await UploadAction(processingWait: quickWait).run(with: .init(ipaPath: ipa), context: context)
            }
        }
        #expect(run.error?.localizedDescription.contains("com.example.other") == true)
        #expect(run.uploads == 0)
    }

    @Test("A plan checks the IPA's bundle ID and sends nothing")
    func plan() async throws {
        var plans: [UploadAction.Plan] = []
        let run = try await Store().run { context, ipa, _ in
            plans.append(try await UploadAction.plan(options: .init(ipaPath: ipa, submitForReview: true), context: context))
            plans.append(try await UploadAction.plan(options: .init(ipaPath: "/missing/App.ipa"), context: context))
        }
        #expect(run.error == nil)
        #expect(plans.map(\.ipaExists) == [true, false])
        #expect(plans.map(\.submitForReview) == [true, false])
        #expect(plans.first?.version == "2.0")
        #expect(run.uploads == 0 && run.writes.isEmpty)

        let other = try await Store(ipaBundleID: "com.example.other").run { context, ipa, _ in
            _ = try await UploadAction.plan(options: .init(ipaPath: ipa), context: context)
        }
        #expect(other.error?.localizedDescription.contains("com.example.other") == true)
    }
}

@Suite("Submitting with metadata after an upload", .serialized)
struct MetadataSubmissionAfterUploadTests {
    /// Runs `metadata { push, submit_for_review }` after steps with these results, `nil` standing for a failed upload step.
    private func submit(
        _ store: Store = Store(), after uploads: [(action: String, payload: [String: JSONValue])?]
    ) async throws -> Store.Run {
        try await store.run(
            customize: { context in
                var ledger = WorkflowArtifactLedger()
                for (index, upload) in uploads.enumerated() {
                    guard let upload else {
                        ledger.recordIncomplete(action: "upload", step: "\(index + 1)", reason: .failed, customActions: [:])
                        continue
                    }
                    ledger.record(
                        .init(action: upload.action, status: "success", payload: .object(upload.payload)), step: "\(index + 1)",
                        workingDirectory: "/")
                }
                context.artifactLedger = ledger
            },
            { context, _, directory in
                _ = try await MetadataAction(processingWait: quickWait).run(
                    with: .init(push: true, directory: directory.path, submitForReview: true), context: context)
            })
    }

    private let build: [String: JSONValue] = ["buildID": .string("build-1"), "version": .string("2.0")]

    @Test("The build this run uploaded is the one submitted", arguments: ["upload", "testflight"])
    func submitsUploadedBuild(uploader: String) async throws {
        let run = try await submit(after: [(uploader, build)])
        #expect(run.error == nil)
        #expect(
            run.writes.contains { $0.hasPrefix("PATCH /v1/appStoreVersions/version-2.0/relationships/build") && $0.contains("build-1") })
    }

    @Test("Without an upload in the run the attached build is submitted, and none is attached")
    func attachedBuild() async throws {
        let run = try await submit(after: [])
        #expect(run.error == nil)
        #expect(run.writes.contains { $0.hasPrefix("PATCH /v1/reviewSubmissions/") })
        #expect(!run.writes.contains { $0.contains("/relationships/build") })
    }

    @Test("When it is unclear which build is meant, nothing changes")
    func ambiguous() async throws {
        let other: [String: JSONValue] = ["buildID": .string("build-2"), "version": .string("2.0")]
        for uploads in [
            [("upload", build), ("testflight", other)], [("testflight", ["version": .string("2.0")])], [nil], [("upload", build), nil],
        ]
            as [[(action: String, payload: [String: JSONValue])?]]
        {
            let run = try await submit(after: uploads)
            #expect(run.error != nil)
            #expect(run.writes.isEmpty)
        }
    }

    @Test("A build that cannot be submitted stops the push before it changes anything")
    func checkedBeforePush() async throws {
        for store in [
            Store(versions: [("3.0", "PREPARE_FOR_SUBMISSION")]), Store(processingState: "INVALID"), Store(processingState: "PROCESSING"),
        ] {
            let run = try await submit(store, after: [("upload", build)])
            #expect(run.error?.localizedDescription.contains("build-1") == true)
            #expect((run.error as? ShipItError)?.retryPolicy == "verify_remote_state_first")
            #expect(run.writes.isEmpty)
        }
    }
}

@Suite("TestFlight notes and external testing", .serialized)
struct TestFlightDistributionTests {
    private func distribute(
        _ store: Store = Store(), _ options: TestFlightAction.Options, config: ((ActionContext) -> ActionContext)? = nil
    ) async throws -> (run: Store.Run, result: TestFlightAction.Result?) {
        nonisolated(unsafe) var result: TestFlightAction.Result?
        let customize: (inout ActionContext) -> Void = { if let config { $0 = config($0) } }
        let run = try await store.run(customize: customize) { context, ipa, _ in
            var options = options
            options.ipa = ipa
            result = try await TestFlightAction(processingWait: quickWait).run(with: options, context: context)
        }
        return (run, result)
    }

    @Test(
        "The changelog becomes What to Test in the app's primary language, before anyone gets the build",
        arguments: [[], ["en-US", "de-DE"]])
    func changelog(existing: [String]) async throws {
        let (run, result) = try await distribute(Store(localizations: existing), .init(groups: ["Staff"], changelog: "Try the cart"))
        #expect(run.error == nil)
        #expect(result?.changelogLocale == "de-DE")
        #expect(result?.version == "2.0")
        #expect(run.writes.count == 2)
        let note = try #require(run.writes.first)
        #expect(note.contains(#""whatsNew":"Try the cart""#))
        #expect(note.hasPrefix(existing.isEmpty ? "POST /v1/betaBuildLocalizations " : "PATCH /v1/betaBuildLocalizations/loc-de-DE "))
        #expect(existing.isEmpty == note.contains(#""locale":"de-DE""#))
        #expect(run.writes.last?.hasPrefix("POST /v1/betaGroups/in/") == true)
    }

    @Test("The changelog is set also when processing is not waited for")
    func changelogWithoutWaiting() async throws {
        let (run, result) = try await distribute(
            Store(processingState: "PROCESSING"), .init(changelog: "Try the cart", skipWaitingForBuildProcessing: true))
        #expect(run.error == nil)
        #expect(result?.buildID == "build-1")
        #expect(result?.processingComplete == false)
        #expect(run.writes.count == 1)
    }

    @Test("External distribution submits the build for beta review, then adds the groups")
    func external() async throws {
        let (run, result) = try await distribute(.init(groups: ["Staff", "Public"], distributeExternal: true))
        #expect(run.error == nil)
        #expect(result?.betaReviewSubmissionID == "created-1")
        #expect(
            run.writes.map { $0.split(separator: " ")[1] } == [
                "/v1/betaAppReviewSubmissions", "/v1/betaGroups/in/relationships/builds", "/v1/betaGroups/out/relationships/builds",
            ])
    }

    @Test("A build Apple approved already is not submitted again")
    func approved() async throws {
        let (run, result) = try await distribute(
            Store(externalState: "BETA_APPROVED"), .init(groups: ["Public"], distributeExternal: true))
        #expect(run.error == nil)
        #expect(result?.betaReviewSubmissionID == nil)
        #expect(result?.distributedGroups == ["Public"])
        #expect(run.writes.count == 1)
    }

    @Test("Settings in the Shipfile count like the step's own")
    func shipfileSettings() async throws {
        let (run, _) = try await distribute(
            Store(), .init(),
            config: { context in
                context.withConfig(
                    ResolvedConfig(
                        bundleID: "com.example.app", ascKeyID: "TESTKEY", ascIssuerID: "test-issuer",
                        ascPrivateKeyData: Data("placeholder".utf8), distributeExternal: true, testFlightGroups: ["Public"],
                        testFlightChangelog: "From the Shipfile"))
            })
        #expect(run.error == nil)
        #expect(run.writes.count == 3)
        #expect(run.writes.first?.contains("From the Shipfile") == true)
    }

    @Test("What cannot be done is refused before the upload")
    func refusedBeforeUpload() async throws {
        let refused: [TestFlightAction.Options] = [
            .init(groups: ["Public"]),
            .init(groups: ["Staff"], distributeExternal: true),
            .init(distributeExternal: true),
            .init(skipWaitingForBuildProcessing: true, distributeExternal: true),
            .init(changelog: "  \n"),
            .init(changelog: "Fixes: ${RELEASE_NOTES}"),
            .init(changelog: String(repeating: "x", count: 4001)),
        ]
        for options in refused {
            let (run, _) = try await distribute(options)
            #expect((run.error as? ShipItError)?.exitCode == 2, "\(options)")
            #expect(run.uploads == 0)
            #expect(run.writes.isEmpty)
        }
    }

    @Test(
        "What fails after the upload says so, and that the build must not be uploaded again",
        arguments: ["POST /v1/betaBuildLocalizations", "POST /v1/betaAppReviewSubmissions", "MISSING_EXPORT_COMPLIANCE"])
    func failsAfterUpload(cause: String) async throws {
        var store = Store()
        if cause.hasPrefix("POST") { store.failing = cause } else { store.externalState = cause }
        let (run, _) = try await distribute(store, .init(groups: ["Public"], changelog: "Try", distributeExternal: true))
        guard case .uploadFailed("build-1", let reason)? = run.error as? ShipItError else {
            Issue.record("Expected uploadFailed, got \(String(describing: run.error))")
            return
        }
        #expect(reason.contains("do not upload it again"))
        #expect(!run.writes.contains { $0.contains("/v1/betaGroups/") })
    }

    @Test("A build TestFlight is still preparing is reported as that, not as refused")
    func stillPreparing() async throws {
        let (run, _) = try await distribute(
            Store(externalState: "PROCESSING"), .init(groups: ["Public"], distributeExternal: true))
        let message = try #require(run.error).localizedDescription
        #expect(message.contains("had not finished preparing it"))
        #expect(!message.contains("does not take it"))
        #expect(message.contains("do not upload it again"))
        #expect(!run.writes.contains { $0.contains("/v1/beta") })
    }

    @Test("A plan runs the checks that need no store, and sends nothing")
    func plan() async throws {
        var plans: [TestFlightAction.Plan] = []
        let run = try await Store().run { context, ipa, _ in
            plans.append(try await TestFlightAction.plan(options: .init(ipa: ipa, groups: ["Staff"]), context: context))
            plans.append(try await TestFlightAction.plan(options: .init(ipa: "/missing/App.ipa"), context: context))
            for refused in [
                TestFlightAction.Options(ipa: ipa, distributeExternal: true), .init(ipa: ipa, changelog: "${NOTES}"),
                .init(ipa: ipa, groups: ["Staff"], skipWaitingForBuildProcessing: true),
            ] {
                await #expect(throws: ShipItError.self) { try await TestFlightAction.plan(options: refused, context: context) }
            }
        }
        #expect(run.error == nil)
        #expect(plans.map(\.ipaExists) == [true, false])
        #expect(plans.first?.version == "2.0")
        #expect(run.uploads == 0 && run.writes.isEmpty)

        let other = try await Store(ipaBundleID: "com.example.other").run { context, ipa, _ in
            _ = try await TestFlightAction.plan(options: .init(ipa: ipa), context: context)
        }
        #expect(other.error?.localizedDescription.contains("com.example.other") == true)
    }

    private func distribute(_ options: TestFlightAction.Options) async throws -> (run: Store.Run, result: TestFlightAction.Result?) {
        try await distribute(Store(), options)
    }
}
#endif
