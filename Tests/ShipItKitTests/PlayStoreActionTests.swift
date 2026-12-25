import AppStoreConnectKit
import Foundation
import GoogleAuthKit
import GooglePlayKit
import MobileCore
import SwiftyShell
import Synchronization
import TestCommons
import Testing

@testable import ShipItKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("PlayStoreAction", .serialized)
struct PlayStoreActionTests {

    // MARK: - Helpers

    /// Creates a `GooglePlayClient` backed by a mock `URLSession` and canned token (no RSA signing).
    private func makeGooglePlayClient(session: URLSession) -> GooglePlayClient {
        GooglePlayClient(tokenProvider: { "test-token" }, session: session)
    }

    /// Creates an `ActionContext` for Android with the given working directory and Google Play client.
    private func makeAndroidContext(
        workingDirectory: String,
        googlePlay: GooglePlayClient?,
        androidRolloutFraction: Double? = nil,
        androidBuildSystem: AppFramework = .native
    ) -> ActionContext {
        let executor = MockExecutor { _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
        let shell = ShellContext(executor: executor, workingDirectory: workingDirectory)
        let config = ResolvedConfig(
            appScheme: "MockApp",
            bundleID: "com.example.mock",
            teamID: "MOCK12345",
            ascKeyID: "MOCKKEY",
            ascIssuerID: "mock-issuer-id",
            ascPrivateKeyData: nil,
            platform: .android,
            androidBuildSystem: androidBuildSystem,
            androidModule: "app",
            androidBuildVariant: "release",
            androidPackageName: "com.example.mock",
            androidRolloutFraction: androidRolloutFraction
        )
        let logger = Logger.forType(subsystem: "ShipItSwiftyTests", ActionContext.self)
        #if os(macOS)
        let dummyKeyData = Data(
            "-----BEGIN EC PRIVATE KEY-----\nMHQCAQEEIBkg4DUVQ1fIFUHBABCLRrFwNVm7MAkGByqGSM49AgEFoWQDYgAE\n-----END EC PRIVATE KEY-----"
                .utf8)
        let ascClient = AppStoreConnectClient(
            keyID: "MOCKKEY",
            issuerID: "mock-issuer-id",
            privateKeyData: dummyKeyData
        )
        return ActionContext(
            shell: shell,
            logger: logger,
            config: config,
            appStoreConnect: ascClient,
            googlePlay: googlePlay,
            platform: .android
        )
        #else
        return ActionContext(
            shell: shell,
            logger: logger,
            config: config,
            googlePlay: googlePlay,
            platform: .android
        )
        #endif
    }

    // MARK: - Tests

    @Test("PlayStoreAction resolves relative AAB path against shell workingDirectory")
    func relativeAABPathAnchoredToWorkingDirectory() async throws {
        // Arrange: create a temp project directory with an AAB at the conventional location
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let projectDir = scratch.url

        let aabRelative = "app/build/outputs/bundle/release/app-release.aab"
        let aabURL = projectDir.appendingPathComponent(aabRelative, isDirectory: false)
        try FileManager.default.createDirectory(
            at: aabURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fake-aab".utf8).write(to: aabURL)

        // Mock the Play API: OAuth token → create edit → upload bundle → assign track → commit
        let stub = try StubbedURLSession { request in
            let path = request.url?.path ?? ""
            if path.contains("oauth2.googleapis.com") || path.hasSuffix("/token") {
                return .json([
                    "access_token": "test-access-token",
                    "expires_in": 3600,
                    "token_type": "Bearer",
                ])
            }
            if path.hasSuffix("/edits") && request.httpMethod == "POST" {
                return .json(["id": "edit-123", "expiryTimeSeconds": "86400"])
            }
            if path.contains("/bundles") {
                return .json(["versionCode": 42])
            }
            if path.contains("/tracks/") {
                return .json([
                    "track": "internal",
                    "releases": [["versionCodes": ["42"], "status": "completed"]],
                ])
            }
            if path.hasSuffix(":commit") {
                return .json(["id": "edit-123", "expiryTimeSeconds": "86400"])
            }
            return .error(statusCode: 404, body: "unexpected: \(path)")
        }
        defer { stub.invalidate() }
        let session = stub.session

        let googlePlay = makeGooglePlayClient(session: session)
        let context = makeAndroidContext(
            workingDirectory: projectDir.path, googlePlay: googlePlay)

        // Act: run with no explicit aabPath — action must auto-discover and anchor to workingDirectory
        let result = try await PlayStoreAction().run(with: .init(track: "internal"), context: context)

        // Assert
        #expect(result.versionCode == 42)
        #expect(result.track == "internal")
        #expect(result.packageName == "com.example.mock")
    }

    @Test("PlayStoreAction throws invalidConfiguration when AAB not found at anchored path")
    func throwsWhenAABMissingAtAnchoredPath() async throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let projectDir = scratch.url

        // Do NOT create the AAB — the action should throw before hitting the API

        let stub = try StubbedURLSession { _ in .empty() }
        defer { stub.invalidate() }
        let session = stub.session
        let googlePlay = makeGooglePlayClient(session: session)
        let context = makeAndroidContext(
            workingDirectory: projectDir.path, googlePlay: googlePlay)

        await #expect(throws: (any Error).self) {
            _ = try await PlayStoreAction().run(with: .init(track: "internal"), context: context)
        }
    }

    @Test("PlayStoreAction uses per-step buildVariant for artifact path discovery")
    func perStepBuildVariantOverridesConfig() async throws {
        // Arrange: config says "release" but step options say "prodRelease"
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let projectDir = scratch.url

        let aabRelative = "app/build/outputs/bundle/prodRelease/app-prod-release.aab"
        let aabURL = projectDir.appendingPathComponent(aabRelative, isDirectory: false)
        try FileManager.default.createDirectory(
            at: aabURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fake-aab".utf8).write(to: aabURL)

        let stub = try StubbedURLSession { request in
            let path = request.url?.path ?? ""
            if path.contains("oauth2.googleapis.com") || path.hasSuffix("/token") {
                return .json([
                    "access_token": "test-access-token",
                    "expires_in": 3600,
                    "token_type": "Bearer",
                ])
            }
            if path.hasSuffix("/edits") && request.httpMethod == "POST" {
                return .json(["id": "edit-123", "expiryTimeSeconds": "86400"])
            }
            if path.contains("/bundles") {
                return .json(["versionCode": 99])
            }
            if path.contains("/tracks/") {
                return .json([
                    "track": "beta",
                    "releases": [["versionCodes": ["99"], "status": "completed"]],
                ])
            }
            if path.hasSuffix(":commit") {
                return .json(["id": "edit-123", "expiryTimeSeconds": "86400"])
            }
            return .error(statusCode: 404, body: "unexpected: \(path)")
        }
        defer { stub.invalidate() }
        let session = stub.session

        let googlePlay = makeGooglePlayClient(session: session)
        // Config has androidBuildVariant: "release" (default), but step overrides to "prodRelease"
        let context = makeAndroidContext(
            workingDirectory: projectDir.path, googlePlay: googlePlay)

        let options = PlayStoreAction.Options(
            track: "beta",
            buildVariant: "prodRelease"
        )
        let result = try await PlayStoreAction().run(with: options, context: context)

        #expect(result.versionCode == 99)
        #expect(result.track == "beta")
    }

    @Test("A commit with no clear answer reports the version code and track, not a plain failure")
    func unconfirmedCommit() async throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let aab = scratch.url.appendingPathComponent("app.aab")
        try Data("fake-aab".utf8).write(to: aab)

        let stub = try StubbedURLSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix(":commit") { return .error(statusCode: 503, body: "unavailable") }
            if path.hasSuffix("/edits") { return .json(["id": "edit-123"]) }
            if path.contains("/bundles") { return .json(["versionCode": 99]) }
            return .json(["track": "internal"])
        }
        defer { stub.invalidate() }
        let context = makeAndroidContext(
            workingDirectory: scratch.url.path, googlePlay: makeGooglePlayClient(session: stub.session))

        let error = await #expect(throws: ShipItError.self) {
            _ = try await PlayStoreAction().run(with: .init(aabPath: aab.path, track: "internal"), context: context)
        }

        let message = error?.errorDescription ?? ""
        #expect(message.contains("version code 99") && message.contains("'internal'"))
        #expect(message.contains("commit outcome unknown (edit edit-123)"))
    }

    @Test("A dropped connection or a duplicate version code never commits the edit", arguments: [true, false])
    func failedBundleUpload(droppedConnection: Bool) async throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let aab = scratch.url.appendingPathComponent("app.aab")
        try Data("fake-aab".utf8).write(to: aab)

        let stub = try StubbedURLSession { request in
            let path = request.url?.path ?? ""
            if path.contains("/bundles") {
                if droppedConnection { throw URLError(.networkConnectionLost) }
                return .error(statusCode: 403, body: "Version code 99 has already been used.")
            }
            if path.hasSuffix("/edits") { return .json(["id": "edit-123"]) }
            if request.httpMethod == "DELETE" { return .empty() }
            return .json(["track": "internal"])
        }
        defer { stub.invalidate() }
        let context = makeAndroidContext(
            workingDirectory: scratch.url.path, googlePlay: makeGooglePlayClient(session: stub.session))

        await #expect(throws: ShipItError.self) {
            _ = try await PlayStoreAction().run(with: .init(aabPath: aab.path, track: "internal"), context: context)
        }

        #expect(!stub.requests.contains { $0.url?.path.hasSuffix(":commit") == true })
        #expect(stub.requests.filter { $0.url?.path.contains("/bundles") == true }.count == 1)
    }

    @Test("A staged rollout sends the new version code, fraction and notes to the track")
    func stagedTrackUpdate() async throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let aab = scratch.url.appendingPathComponent("app.aab")
        try Data("fake-aab".utf8).write(to: aab)
        let body = Mutex<String>("")

        let stub = try StubbedURLSession { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "PUT" { body.withLock { $0 = String(decoding: (try? request.bodyData()) ?? Data(), as: UTF8.self) } }
            if path.hasSuffix("/edits") || path.hasSuffix(":commit") { return .json(["id": "edit-123"]) }
            if path.contains("/bundles") { return .json(["versionCode": 99]) }
            return .json(["track": "production"])
        }
        defer { stub.invalidate() }
        let context = makeAndroidContext(
            workingDirectory: scratch.url.path, googlePlay: makeGooglePlayClient(session: stub.session))

        _ = try await PlayStoreAction().run(
            with: .init(aabPath: aab.path, track: "production", rolloutFraction: 0.1), context: context)

        let sent = body.withLock { $0 }
        #expect(sent.contains("\"99\""))
        #expect(sent.contains("\"inProgress\""))
        #expect(sent.contains("\"userFraction\":0.1"))
    }

    @Test("A rollout in progress stops the upload unless the step says to replace it", arguments: [false, true])
    func unfinishedRelease(replace: Bool) async throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let aab = scratch.url.appendingPathComponent("app.aab")
        try Data("fake-aab".utf8).write(to: aab)

        let stub = try StubbedURLSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/edits") || path.hasSuffix(":commit") { return .json(["id": "edit-123"]) }
            if path.contains("/bundles") { return .json(["versionCode": 99]) }
            if request.httpMethod == "DELETE" { return .empty() }
            return .json(["track": "internal", "releases": [["versionCodes": ["98"], "status": "inProgress"]]])
        }
        defer { stub.invalidate() }
        let context = makeAndroidContext(
            workingDirectory: scratch.url.path, googlePlay: makeGooglePlayClient(session: stub.session))
        let options = PlayStoreAction.Options(aabPath: aab.path, track: "internal", replaceUnfinishedRelease: replace)

        if replace {
            #expect(try await PlayStoreAction().run(with: options, context: context).versionCode == 99)
        } else {
            let error = await #expect(throws: ShipItError.self) {
                _ = try await PlayStoreAction().run(with: options, context: context)
            }
            guard case .unfinishedPlayRelease(let track, let reason)? = error else {
                Issue.record("expected unfinishedPlayRelease, got \(String(describing: error))")
                return
            }
            #expect(track == "internal")
            #expect(reason.contains("inProgress (version codes 98)"))
            #expect(!stub.requests.contains { $0.url?.path.contains("/bundles") == true })
        }
    }

    /// Uploads over a track with a completed, a draft, a staged and a halted release.
    private func replaceOnBusyTrack(
        rolloutFraction: Double?, commitStatus: Int = 200, uploadStatus: Int = 200
    ) async throws -> (error: ShipItError?, sent: [[String: Any]]?, routes: [String]) {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let aab = scratch.url.appendingPathComponent("app.aab")
        try Data("fake-aab".utf8).write(to: aab)
        let body = Mutex<Data?>(nil)
        let stub = try StubbedURLSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix(":commit") { return .json(["id": "edit-123"], statusCode: commitStatus) }
            if path.hasSuffix("/edits") { return .json(["id": "edit-123"]) }
            if path.contains("/bundles") { return .json(["versionCode": 99], statusCode: uploadStatus) }
            if request.httpMethod == "DELETE" { return .empty() }
            if request.httpMethod == "PUT" {
                body.withLock { $0 = try? request.bodyData() }
                return .json(["track": "wear:production"])
            }
            return .json([
                "track": "wear:production",
                "releases": [
                    ["versionCodes": ["90"], "status": "completed"],
                    ["versionCodes": ["91"], "status": "draft"],
                    ["versionCodes": ["92"], "status": "inProgress", "userFraction": 0.2],
                    ["versionCodes": ["93"], "status": "halted", "userFraction": 0.2],
                ],
            ])
        }
        defer { stub.invalidate() }
        var failure: ShipItError?
        do {
            let result = try await PlayStoreAction().run(
                with: .init(
                    aabPath: aab.path, track: "wear:production", releaseNotes: ["en-US": "Fixes"], rolloutFraction: rolloutFraction,
                    replaceUnfinishedRelease: true),
                context: makeAndroidContext(workingDirectory: scratch.url.path, googlePlay: makeGooglePlayClient(session: stub.session)))
            #expect(result.versionCode == 99)
        } catch let error as ShipItError { failure = error }
        let sent = try body.withLock { $0 }.map { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return (
            failure, sent??["releases"] as? [[String: Any]],
            stub.requests.map { "\($0.httpMethod ?? "") \($0.url?.lastPathComponent ?? "")" }
        )
    }

    @Test("Replacing unfinished releases leaves none of them, staged or not", arguments: [0.1, nil])
    func replacesEveryUnfinishedRelease(rolloutFraction: Double?) async throws {
        let run = try await replaceOnBusyTrack(rolloutFraction: rolloutFraction)
        #expect(run.error == nil)
        let sent = try #require(run.sent)
        #expect(sent.compactMap { $0["status"] as? String } == (rolloutFraction == nil ? ["completed"] : ["completed", "inProgress"]))
        #expect(sent.first?["versionCodes"] as? [String] == [rolloutFraction == nil ? "99" : "90"])
        #expect(sent.last?["versionCodes"] as? [String] == ["99"])
        #expect(sent.last?["userFraction"] as? Double == rolloutFraction)
        let notes = sent.last?["releaseNotes"] as? [[String: String]]
        #expect(notes?.first?["text"] == "Fixes")
    }

    @Test("A staged replacement that fails leaves no edit behind, and one with no clear answer names the version code")
    func failedReplacement() async throws {
        let refused = try await replaceOnBusyTrack(rolloutFraction: 0.1, uploadStatus: 403)
        #expect(refused.error != nil)
        #expect(refused.routes.last == "DELETE edit-123")
        #expect(!refused.routes.contains { $0.hasSuffix(":commit") })

        let unknown = try await replaceOnBusyTrack(rolloutFraction: 0.1, commitStatus: 503)
        #expect(unknown.error?.errorDescription?.contains("version code 99") == true)
        #expect(unknown.error?.errorDescription?.contains("commit outcome unknown (edit edit-123)") == true)
        #expect(!unknown.routes.contains { $0.hasPrefix("DELETE") })
    }

    // MARK: - Plan

    @Test(
        "plan rejects an out-of-range rollout before credentials are checked",
        arguments: [0.0, 1.0, -0.5, 1.5, Double.nan, Double.infinity]
    )
    func planRejectsInvalidRollout(fraction: Double) async throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let context = makeAndroidContext(workingDirectory: scratch.url.path, googlePlay: nil)
        let options = PlayStoreAction.Options(track: "internal", rolloutFraction: fraction)

        let planError = #expect(throws: ShipItError.self) {
            _ = try PlayStoreAction.plan(options: options, context: context)
        }
        #expect(planError?.errorDescription?.contains("rollout") == true)

        let runError = await #expect(throws: ShipItError.self) {
            _ = try await PlayStoreAction().run(with: options, context: context)
        }
        #expect(runError?.errorDescription?.contains("rollout") == true)
        #expect(runError?.errorDescription?.contains("credentials") == false)
    }

    @Test("Unset variables in the release notes or name stop the upload")
    func unsetVariables() async throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let context = makeAndroidContext(workingDirectory: scratch.url.path, googlePlay: nil)

        for (options, field) in [
            (PlayStoreAction.Options(track: "internal", releaseNotes: ["en-US": "Fixes", "de-DE": "Neu: ${NOTES}"]), "de-DE"),
            (PlayStoreAction.Options(track: "internal", releaseName: "Build ${NOTES}"), "release name"),
        ] {
            let planError = #expect(throws: ShipItError.self) {
                _ = try PlayStoreAction.plan(options: options, context: context)
            }
            #expect(planError?.errorDescription?.contains(field) == true)
            let runError = await #expect(throws: ShipItError.self) {
                _ = try await PlayStoreAction().run(with: options, context: context)
            }
            #expect(runError?.errorDescription?.contains("NOTES") == true)
        }
    }

    @Test("plan maps a staged fraction to an in-progress release")
    func planStagedRollout() throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let context = makeAndroidContext(workingDirectory: scratch.url.path, googlePlay: nil)

        let plan = try PlayStoreAction.plan(
            options: .init(track: "internal", rolloutFraction: 0.25), context: context)

        #expect(plan.rolloutFraction == 0.25)
        #expect(plan.releaseStatus == .inProgress)
    }

    @Test("plan inherits the configured rollout fraction when the option is omitted")
    func planInheritsConfiguredRollout() throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let context = makeAndroidContext(
            workingDirectory: scratch.url.path, googlePlay: nil, androidRolloutFraction: 0.5)

        let plan = try PlayStoreAction.plan(options: .init(track: "production"), context: context)

        #expect(plan.rolloutFraction == 0.5)
        #expect(plan.releaseStatus == .inProgress)
    }

    @Test("plan validates a configured rollout fraction too")
    func planRejectsInvalidConfiguredRollout() throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let context = makeAndroidContext(
            workingDirectory: scratch.url.path, googlePlay: nil, androidRolloutFraction: 1.0)

        #expect(throws: ShipItError.self) {
            _ = try PlayStoreAction.plan(options: .init(track: "production"), context: context)
        }
    }

    @Test("plan is a full rollout without an option or configured fraction")
    func planFullRollout() throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let context = makeAndroidContext(workingDirectory: scratch.url.path, googlePlay: nil)

        let plan = try PlayStoreAction.plan(options: .init(track: "production"), context: context)

        #expect(plan.rolloutFraction == nil)
        #expect(plan.releaseStatus == .completed)
        #expect(plan.packageName == "com.example.mock")
    }

    @Test("plan rejects aab_path and apk_path together")
    func planRejectsBothArtifacts() throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let context = makeAndroidContext(workingDirectory: scratch.url.path, googlePlay: nil)

        let error = #expect(throws: ShipItError.self) {
            _ = try PlayStoreAction.plan(
                options: .init(aabPath: "a.aab", apkPath: "a.apk", track: "internal"), context: context)
        }
        #expect(error?.errorDescription?.contains("mutually exclusive") == true)
    }

    @Test("plan rejects a blank track and a missing track")
    func planRejectsBlankTrack() throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let context = makeAndroidContext(workingDirectory: scratch.url.path, googlePlay: nil)

        #expect(throws: ShipItError.self) {
            _ = try PlayStoreAction.plan(options: .init(track: "   "), context: context)
        }
        #expect(throws: ShipItError.self) {
            _ = try PlayStoreAction.plan(options: .init(), context: context)
        }
    }

    @Test("plan rejects a blank release note language and sorts the locales")
    func planReleaseNoteLocales() throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let context = makeAndroidContext(workingDirectory: scratch.url.path, googlePlay: nil)

        #expect(throws: ShipItError.self) {
            _ = try PlayStoreAction.plan(
                options: .init(track: "internal", releaseNotes: [" ": "x"]), context: context)
        }

        let plan = try PlayStoreAction.plan(
            options: .init(track: "internal", releaseNotes: ["fr-FR": "b", "en-US": "a"]),
            context: context)
        #expect(plan.releaseNotesLocales == ["en-US", "fr-FR"])
    }

    @Test("run reports missing credentials once the plan is valid")
    func runReportsMissingCredentials() async throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let context = makeAndroidContext(workingDirectory: scratch.url.path, googlePlay: nil)

        let error = await #expect(throws: ShipItError.self) {
            _ = try await PlayStoreAction().run(with: .init(track: "internal"), context: context)
        }
        #expect(error?.errorDescription?.contains("credentials") == true)
    }

    @Test("plan reports an existing explicit artifact")
    func planExplicitExistingArtifact() throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let artifact = scratch.url.appendingPathComponent("release.apk")
        try Data("fake-apk".utf8).write(to: artifact)
        let context = makeAndroidContext(workingDirectory: scratch.url.path, googlePlay: nil)

        let plan = try PlayStoreAction.plan(
            options: .init(apkPath: "release.apk", track: "internal"), context: context)

        #expect(plan.artifactKind == .apk)
        #expect(plan.artifactSource == .explicit)
        #expect(plan.artifactExists)
        #expect(plan.artifactPath == (scratch.url.path as NSString).appendingPathComponent("release.apk"))
    }

    @Test("plan reports a missing explicit artifact without failing")
    func planExplicitMissingArtifact() throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let context = makeAndroidContext(workingDirectory: scratch.url.path, googlePlay: nil)

        let plan = try PlayStoreAction.plan(
            options: .init(aabPath: "missing.aab", track: "internal"), context: context)

        #expect(plan.artifactKind == .aab)
        #expect(plan.artifactSource == .explicit)
        #expect(!plan.artifactExists)
    }

    @Test("plan reports the conventional artifact path and whether it exists")
    func planConventionalArtifact() throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let context = makeAndroidContext(workingDirectory: scratch.url.path, googlePlay: nil)

        let missing = try PlayStoreAction.plan(options: .init(track: "internal"), context: context)
        #expect(missing.artifactSource == .conventional)
        #expect(missing.artifactKind == .aab)
        #expect(!missing.artifactExists)
        #expect(missing.artifactPath.hasSuffix("app/build/outputs/bundle/release/app-release.aab"))

        let aabURL = URL(fileURLWithPath: missing.artifactPath)
        try FileManager.default.createDirectory(
            at: aabURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fake-aab".utf8).write(to: aabURL)

        let found = try PlayStoreAction.plan(options: .init(track: "internal"), context: context)
        #expect(found.artifactExists)
    }

    @Test("run fails with the path and source when the artifact is missing")
    func runNamesMissingArtifact() async throws {
        let scratch = try TemporaryDirectory(prefix: "PlayStoreTests")
        defer { try? scratch.remove() }
        let stub = try StubbedURLSession { _ in .empty() }
        defer { stub.invalidate() }
        let context = makeAndroidContext(
            workingDirectory: scratch.url.path, googlePlay: makeGooglePlayClient(session: stub.session))

        let error = await #expect(throws: ShipItError.self) {
            _ = try await PlayStoreAction().run(with: .init(track: "internal"), context: context)
        }
        #expect(error?.errorDescription?.contains("not found") == true)
        #expect(error?.errorDescription?.contains("conventional") == true)
    }
}
