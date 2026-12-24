import Foundation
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

#if os(macOS)
import AppStoreConnectKit
#endif

/// A scratch Android project whose mocked Gradle writes the bundles and APKs a task would produce,
/// with a stubbed Play API that records every request.
private final class HandoffHarness: Sendable {
    let scratch: TemporaryDirectory
    let stub: StubbedURLSession
    let gradleProjectDir: String
    private let failingTasks: Mutex<Set<String>>

    init(gradleProjectDir: String = ".", failingTasks: Set<String> = []) throws {
        scratch = try TemporaryDirectory(prefix: "ArtifactHandoff")
        self.gradleProjectDir = gradleProjectDir
        self.failingTasks = Mutex(failingTasks)
        stub = try StubbedURLSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/edits") && request.httpMethod == "POST" {
                return .json(["id": "edit-1", "expiryTimeSeconds": "86400"])
            }
            if path.contains("/bundles") || path.contains("/apks") {
                return .json(["versionCode": 42])
            }
            if path.contains("/tracks/") {
                return .json(["track": "internal", "releases": [["versionCodes": ["42"], "status": "completed"]]])
            }
            if path.hasSuffix(":commit") {
                return .json(["id": "edit-1", "expiryTimeSeconds": "86400"])
            }
            if request.httpMethod == "DELETE" {
                return .empty()
            }
            return .error(statusCode: 404, body: "unexpected: \(path)")
        }
    }

    deinit {
        stub.invalidate()
        try? scratch.remove()
    }

    var root: URL { scratch.url }

    /// The absolute Gradle project directory.
    var gradleRoot: URL {
        gradleProjectDir == "." ? root : root.appendingPathComponent(gradleProjectDir, isDirectory: true)
    }

    /// The bytes the mocked Gradle writes for a variant, so an upload can be traced to its producer.
    ///
    /// They start with the ZIP signature that AABs and APKs carry, so `validate_bundle` accepts them.
    static func contents(variant: String, kind: String) -> Data {
        Data([0x50, 0x4B, 0x03, 0x04]) + Data("\(kind)-\(variant)-".utf8) + Data(repeating: 0x2A, count: 2048)
    }

    /// The conventional native bundle location for a combined variant such as `freeRelease`.
    func bundleURL(variant: String) -> URL {
        gradleRoot.appendingPathComponent(
            "app/build/outputs/bundle/\(variant)/app-\(CrossPlatformArtifactPaths.hyphenatedVariant(variant)).aab")
    }

    func apkURL(variant: String) -> URL {
        gradleRoot.appendingPathComponent("app/build/outputs/apk/\(variant)/app-\(variant).apk")
    }

    /// Writes a stale bundle where conventional discovery would look, as an earlier run would leave it.
    func writeStaleBundle(variant: String = "release") throws -> URL {
        let url = bundleURL(variant: variant)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("stale".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: url.path)
        return url
    }

    private func handle(_ command: Command) throws -> ShellOutput {
        guard let task = command.arguments.first(where: { $0.hasPrefix(":app:bundle") || $0.hasPrefix(":app:assemble") })
        else {
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        if failingTasks.withLock({ $0.contains(task) }) {
            return ShellOutput(stdout: "", stderr: "FAILURE: Build failed with an exception.", exitCode: 1)
        }
        let isBundle = task.hasPrefix(":app:bundle")
        let suffix = String(task.dropFirst(isBundle ? ":app:bundle".count : ":app:assemble".count))
        let variant = suffix.prefix(1).lowercased() + suffix.dropFirst()
        if isBundle {
            let url = bundleURL(variant: variant)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.contents(variant: variant, kind: "aab").write(to: url)
        } else {
            let url = apkURL(variant: variant)
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Self.contents(variant: variant, kind: "apk").write(to: url)
            try Data(#"{"variantName":"\#(variant)","elements":[{"outputFile":"app-\#(variant).apk"}]}"#.utf8)
                .write(to: directory.appendingPathComponent("output-metadata.json"))
        }
        return ShellOutput(stdout: "BUILD SUCCESSFUL in 1s\n", stderr: "", exitCode: 0)
    }

    func context(customActions: [String: CustomActionConfig] = [:], flavor: String? = nil) -> ActionContext {
        let executor = MockExecutor { [self] command, _ in try handle(command) }
        let shell = ShellContext(executor: executor, workingDirectory: root.path)
        let config = ResolvedConfig(
            customActions: customActions,
            platform: .android,
            androidModule: "app",
            androidBuildVariant: "release",
            gradleProjectDir: gradleProjectDir,
            androidPackageName: "com.example.app",
            androidGradleProperties: flavor.map { ["flavor": $0] } ?? [:]
        )
        let logger = Logger.forType(subsystem: "ShipItSwiftyTests", Workflow.self)
        let googlePlay = GooglePlayClient(tokenProvider: { "test-token" }, session: stub.session)
        #if os(macOS)
        let ascClient = AppStoreConnectClient(
            keyID: "MOCKKEY",
            issuerID: "mock-issuer-id",
            privateKeyData: Data(
                "-----BEGIN EC PRIVATE KEY-----\nMHQCAQEEIBkg4DUVQ1fIFUHBABCLRrFwNVm7MAkGByqGSM49AgEFoWQDYgAE\n-----END EC PRIVATE KEY-----"
                    .utf8)
        )
        return ActionContext(
            shell: shell, logger: logger, config: config, appStoreConnect: ascClient, googlePlay: googlePlay,
            platform: .android)
        #else
        return ActionContext(shell: shell, logger: logger, config: config, googlePlay: googlePlay, platform: .android)
        #endif
    }

    func registry(customActions: [String: CustomActionConfig] = [:]) async throws -> ActionRegistry {
        let registry = ActionRegistry()
        try await registry.register(ArchiveAction.descriptor(for: ArchiveAction()))
        try await registry.register(BuildAction.descriptor(for: BuildAction()))
        try await registry.register(PlayStoreAction.descriptor(for: PlayStoreAction()))
        try await registry.register(ValidateBundleAction.descriptor(for: ValidateBundleAction()))
        try await registry.registerCustomActions(customActions)
        return registry
    }

    /// Runs `steps` as one workflow and removes the evidence directory it stages.
    func run(
        _ steps: [WorkflowStep],
        customActions: [String: CustomActionConfig] = [:],
        flavor: String? = nil,
        continueOnFailure: Bool = false
    ) async throws -> WorkflowResult {
        let workflow = Workflow("release", steps: steps, continueOnFailure: continueOnFailure)
        let registry = try await registry(customActions: customActions)
        let result = try await workflow.run(
            context: context(customActions: customActions, flavor: flavor), registry: registry)
        if let directory = result.artifactDirectory {
            try? FileManager.default.removeItem(atPath: directory)
        }
        return result
    }

    /// Upload requests that sent an artifact.
    var uploads: [URLRequest] {
        stub.requests.filter {
            let path = $0.url?.path ?? ""
            return path.contains("/upload/") && (path.contains("/bundles") || path.contains("/apks"))
        }
    }

    /// The `play-store` result of a workflow run.
    func uploadResult(in result: WorkflowResult) throws -> PlayStoreAction.Result {
        let envelope = try #require(result.stepResults.last { $0.action == PlayStoreAction.name && $0.status == "success" })
        let payload = try #require(envelope.payload)
        return try JSONDecoder().decode(PlayStoreAction.Result.self, from: JSONEncoder().encode(payload))
    }

    /// Asserts that exactly one artifact was uploaded, of the given kind, with the given bytes.
    func expectSingleUpload(kind: String, of file: URL) throws {
        let uploads = uploads
        try #require(uploads.count == 1)
        #expect(uploads[0].url?.path.contains(kind == "aab" ? "/bundles" : "/apks") == true)
        #if !canImport(FoundationNetworking)
        // FoundationNetworking does not pass file upload bodies to custom URL protocols.
        #expect(uploads[0].httpBody == (try Data(contentsOf: file)))
        #endif
    }
}

private func step(_ action: String, _ options: [String: JSONValue] = [:], when: String? = nil) -> WorkflowStep {
    WorkflowStep(action: action, options: .object(options), when: when)
}

private let upload = step("play-store", ["track": .string("internal")])

@Suite("Workflow artifact handoff", .serialized)
struct WorkflowArtifactHandoffTests {

    @Test("archive then play-store uploads the bundle archive reported under a custom Gradle root")
    func customGradleRoot() async throws {
        let harness = try HandoffHarness(gradleProjectDir: "android")

        let result = try await harness.run([step("archive"), upload])

        #expect(result.succeeded)
        let archived = harness.bundleURL(variant: "release")
        let reported = try #require(result.stepResults[0].payload?.objectValue?["aabPath"]?.stringValue)
        #expect(reported.hasPrefix("/"))
        #expect(URL(fileURLWithPath: reported).resolvingSymlinksInPath() == archived.resolvingSymlinksInPath())
        try harness.expectSingleUpload(kind: "aab", of: archived)
    }

    @Test("Standalone discovery anchors the conventional bundle on the Gradle project directory")
    func standaloneDiscoveryUsesGradleRoot() throws {
        let harness = try HandoffHarness(gradleProjectDir: "android")

        let plan = try PlayStoreAction.plan(options: .init(track: "internal"), context: harness.context())

        #expect(plan.artifactSource == .conventional)
        #expect(plan.artifactPath == harness.bundleURL(variant: "release").path)
    }

    @Test("A flavored native archive hands its bundle to play-store")
    func flavoredNativeVariant() async throws {
        let harness = try HandoffHarness()

        let result = try await harness.run([step("archive"), upload], flavor: "free")

        #expect(result.succeeded)
        try harness.expectSingleUpload(kind: "aab", of: harness.bundleURL(variant: "freeRelease"))
    }

    @Test("Standalone discovery includes the flavor in the native bundle path")
    func standaloneDiscoveryIncludesFlavor() throws {
        let harness = try HandoffHarness()

        let plan = try PlayStoreAction.plan(
            options: .init(track: "internal", buildVariant: "release", flavor: "free"), context: harness.context())

        #expect(plan.artifactPath == harness.bundleURL(variant: "freeRelease").path)
        #expect(plan.artifactPath.hasSuffix("bundle/freeRelease/app-free-release.aab"))
    }

    @Test("A bundle copied to the archive output path is the one uploaded")
    func renamedThroughOutputPath() async throws {
        let harness = try HandoffHarness()

        let result = try await harness.run([
            step("archive", ["output_path": .string("dist/ExampleApp.aab")]), upload,
        ])

        #expect(result.succeeded)
        let copied = harness.root.appendingPathComponent("dist/ExampleApp.aab").standardizedFileURL.path
        #expect(result.stepResults[0].payload?.objectValue?["aabPath"]?.stringValue == copied)
        try harness.expectSingleUpload(kind: "aab", of: URL(fileURLWithPath: copied))
        let uploaded = try harness.uploadResult(in: result)
        #expect(uploaded.artifactPath == copied)
        #expect(uploaded.artifactSource == .workflowStep)
        #expect(uploaded.artifactProducer == AndroidArtifactProducer(action: "archive", step: "1"))
    }

    @Test("An APK-only build is uploaded as an APK")
    func apkOnlyBuild() async throws {
        let harness = try HandoffHarness()

        let result = try await harness.run([step("build"), upload])

        #expect(result.succeeded)
        try harness.expectSingleUpload(kind: "apk", of: harness.apkURL(variant: "release"))
        #expect(try harness.uploadResult(in: result).artifactKind == .apk)
    }

    @Test("A bundle wins over an APK built in the same run")
    func bundleWinsOverAPK() async throws {
        let harness = try HandoffHarness()

        let result = try await harness.run([step("build"), step("archive"), upload])

        #expect(result.succeeded)
        try harness.expectSingleUpload(kind: "aab", of: harness.bundleURL(variant: "release"))
    }

    @Test("Two archive steps are ambiguous and the error lists both bundles")
    func twoArchivesAreAmbiguous() async throws {
        let harness = try HandoffHarness()

        let error = await #expect(throws: ShipItError.self) {
            _ = try await harness.run([
                step("archive", ["flavor": .string("free")]),
                step("archive", ["flavor": .string("paid")]),
                upload,
            ])
        }

        let message = error?.errorDescription ?? ""
        #expect(message.contains("aab_path"))
        #expect(message.contains(harness.bundleURL(variant: "freeRelease").path))
        #expect(message.contains(harness.bundleURL(variant: "paidRelease").path))
        #expect(harness.uploads.isEmpty)
    }

    @Test("An explicit aab_path settles two archive steps")
    func explicitPathSettlesAmbiguity() async throws {
        let harness = try HandoffHarness()
        let paid = harness.bundleURL(variant: "paidRelease")

        let result = try await harness.run([
            step("archive", ["flavor": .string("free")]),
            step("archive", ["flavor": .string("paid")]),
            step("play-store", ["track": .string("internal"), "aab_path": .string(paid.path)]),
        ])

        #expect(result.succeeded)
        try harness.expectSingleUpload(kind: "aab", of: paid)
        #expect(try harness.uploadResult(in: result).artifactSource == .explicit)
    }

    @Test("An archive skipped by when: blocks the stale conventional bundle")
    func skippedProducerBlocksFallback() async throws {
        let harness = try HandoffHarness()
        _ = try harness.writeStaleBundle()

        let error = await #expect(throws: ShipItError.self) {
            _ = try await harness.run([step("archive", when: "false"), upload])
        }

        #expect(error?.errorDescription?.contains("step 1 (archive) was skipped") == true)
        #expect(harness.uploads.isEmpty)
    }

    @Test("An archive that failed under continue_on_failure blocks the stale conventional bundle")
    func failedProducerBlocksFallback() async throws {
        let harness = try HandoffHarness(failingTasks: [":app:bundleRelease"])
        _ = try harness.writeStaleBundle()

        let result = try await harness.run([step("archive"), upload], continueOnFailure: true)

        #expect(!result.succeeded)
        #expect(result.stepResults.map(\.status) == ["failure", "failure"])
        let uploadError = result.stepResults[1].payload?.objectValue?["error"]?.stringValue ?? ""
        #expect(uploadError.contains("step 1 (archive) failed"))
        #expect(harness.uploads.isEmpty)
    }

    @Test("Archive and upload inside one custom action")
    func archiveAndUploadInOneCustomAction() async throws {
        let harness = try HandoffHarness()
        let customActions = [
            "ship_android": CustomActionConfig(steps: [
                WorkflowStepConfig(action: "archive", options: .object(["flavor": .string("free")])),
                WorkflowStepConfig(action: "play-store", options: .object(["track": .string("internal")])),
            ])
        ]

        let result = try await harness.run([step("ship_android")], customActions: customActions)

        #expect(result.succeeded)
        try harness.expectSingleUpload(kind: "aab", of: harness.bundleURL(variant: "freeRelease"))
        let composite = try #require(result.stepResults.first?.payload?.objectValue?["steps"]?.arrayValue?.last)
        let producer = composite.objectValue?["payload"]?.objectValue?["artifactProducer"]?.objectValue
        #expect(producer?["step"]?.stringValue == "1.1")
        #expect(producer?["action"]?.stringValue == "archive")
    }

    @Test("Archive inside a custom action and upload at the top level")
    func archiveInCustomActionUploadAtTopLevel() async throws {
        let harness = try HandoffHarness()
        _ = try harness.writeStaleBundle()
        let customActions = [
            "bundle_free": CustomActionConfig(steps: [
                WorkflowStepConfig(action: "archive", options: .object(["flavor": .string("free")]))
            ])
        ]

        let result = try await harness.run([step("bundle_free"), upload], customActions: customActions)

        #expect(result.succeeded)
        try harness.expectSingleUpload(kind: "aab", of: harness.bundleURL(variant: "freeRelease"))
        #expect(try harness.uploadResult(in: result).artifactProducer == AndroidArtifactProducer(action: "archive", step: "1.1"))
    }

    @Test("A skipped custom action that archives blocks the conventional fallback")
    func skippedCustomProducerBlocksFallback() async throws {
        let harness = try HandoffHarness()
        _ = try harness.writeStaleBundle()
        let customActions = [
            "bundle_free": CustomActionConfig(steps: [WorkflowStepConfig(action: "archive")])
        ]

        let error = await #expect(throws: ShipItError.self) {
            _ = try await harness.run([step("bundle_free", when: "no"), upload], customActions: customActions)
        }

        #expect(error?.errorDescription?.contains("step 1 (bundle_free) was skipped") == true)
    }

    @Test("An upload-only workflow keeps conventional discovery")
    func uploadOnlyKeepsConventionalDiscovery() async throws {
        let harness = try HandoffHarness()
        let stale = try harness.writeStaleBundle()

        let result = try await harness.run([upload])

        #expect(result.succeeded)
        try harness.expectSingleUpload(kind: "aab", of: stale)
        #expect(try harness.uploadResult(in: result).artifactSource == .conventional)
    }

    @Test("validate_bundle checks the bundle archive reported")
    func validateBundleUsesProducedBundle() async throws {
        let harness = try HandoffHarness()

        let result = try await harness.run([
            step("archive", ["output_path": .string("dist/ExampleApp.aab")]),
            step("validate_bundle"),
        ])

        #expect(result.stepResults[1].status == "success")
        let validated = result.stepResults[1].payload?.objectValue?["validated_path"]?.stringValue
        #expect(validated == harness.root.appendingPathComponent("dist/ExampleApp.aab").standardizedFileURL.path)
    }

    @Test("Evidence collection still ignores the archived bundle")
    func evidenceIgnoresBundle() async throws {
        let harness = try HandoffHarness()
        let workflow = Workflow("release", steps: [step("archive")])

        let result = try await workflow.run(context: harness.context(), registry: harness.registry())
        let directory = try #require(result.artifactDirectory)
        defer { try? FileManager.default.removeItem(atPath: directory) }

        let staged = FileManager.default.enumerator(atPath: directory)?.allObjects.compactMap { $0 as? String } ?? []
        #expect(!staged.isEmpty)
        #expect(!staged.contains { $0.hasSuffix(".aab") })
    }
}

@Suite("WorkflowArtifactLedger")
struct WorkflowArtifactLedgerTests {
    private func envelope(
        _ action: String, _ payload: [String: JSONValue], status: String = "success"
    )
        -> ActionResultEnvelope
    {
        ActionResultEnvelope(action: action, status: status, payload: .object(payload))
    }

    @Test("An empty ledger selects nothing, meaning conventional discovery")
    func emptyLedger() throws {
        #expect(try WorkflowArtifactLedger().selection(actionName: "play-store") == nil)
    }

    @Test("Relative reported paths are anchored on the working directory")
    func anchorsRelativePaths() throws {
        var ledger = WorkflowArtifactLedger()
        ledger.record(envelope("archive", ["aabPath": .string("out/app.aab")]), step: "1", workingDirectory: "/work")

        let entry = try #require(try ledger.selection(actionName: "play-store"))
        #expect(entry.path == "/work/out/app.aab")
        #expect(entry.producer == AndroidArtifactProducer(action: "archive", step: "1"))
    }

    @Test("The same path reported twice is one artifact")
    func samePathIsOneArtifact() throws {
        var ledger = WorkflowArtifactLedger()
        ledger.record(envelope("archive", ["aabPath": .string("/work/app.aab")]), step: "1", workingDirectory: "/")
        ledger.record(envelope("archive", ["aabPath": .string("/work/app.aab")]), step: "2", workingDirectory: "/")

        let entry = try #require(try ledger.selection(actionName: "play-store"))
        #expect(entry.producer.step == "2")
    }

    @Test("Several APKs ask for apk_path")
    func severalAPKs() {
        var ledger = WorkflowArtifactLedger()
        ledger.record(envelope("build", ["apkPath": .string("/a.apk")]), step: "1", workingDirectory: "/")
        ledger.record(envelope("build", ["apkPath": .string("/b.apk")]), step: "2", workingDirectory: "/")

        let error = #expect(throws: ShipItError.self) { _ = try ledger.selection(actionName: "play-store") }
        #expect(error?.errorDescription?.contains("apk_path") == true)
    }

    @Test("A producer without a path blocks the fallback; other actions do not")
    func producerWithoutPath() {
        var ledger = WorkflowArtifactLedger()
        ledger.record(envelope("lint", [:]), step: "1", workingDirectory: "/")
        #expect((try? ledger.selection(actionName: "play-store")) == .some(nil))

        ledger.record(envelope("archive", [:]), step: "2", workingDirectory: "/")
        let error = #expect(throws: ShipItError.self) { _ = try ledger.selection(actionName: "play-store") }
        #expect(error?.errorDescription?.contains("step 2 (archive) reported no artifact") == true)
    }

    @Test("Composite payloads are walked with dotted step labels")
    func compositePayloads() throws {
        let child = try JSONDecoder().decode(
            JSONValue.self,
            from: JSONEncoder().encode(envelope("archive", ["aabPath": .string("/work/app.aab")])))
        var ledger = WorkflowArtifactLedger()
        ledger.record(
            envelope("ship", ["composite": .string("ship"), "steps": .array([.object([:]), child])]),
            step: "3", workingDirectory: "/")

        let entry = try #require(try ledger.selection(actionName: "play-store"))
        #expect(entry.producer == AndroidArtifactProducer(action: "archive", step: "3.2"))
    }

    @Test("Only producer steps are recorded as incomplete")
    func incompleteSteps() throws {
        let customActions = [
            "outer": CustomActionConfig(steps: [WorkflowStepConfig(action: "inner")]),
            "inner": CustomActionConfig(steps: [WorkflowStepConfig(action: "build")]),
            "notify_all": CustomActionConfig(steps: [WorkflowStepConfig(action: "notify")]),
        ]
        var ledger = WorkflowArtifactLedger()
        ledger.recordIncomplete(action: "notify_all", step: "1", reason: .failed, customActions: customActions)
        ledger.recordIncomplete(action: "lint", step: "2", reason: .skipped, customActions: customActions)
        #expect(ledger.missingOutputs.isEmpty)

        ledger.recordIncomplete(action: "outer", step: "3", reason: .failed, customActions: customActions)
        #expect(ledger.missingOutputs == [.init(producer: .init(action: "outer", step: "3"), reason: .failed)])
    }

    @Test("IPA handoff rejects missing, ambiguous and incomplete producers")
    func ipaSelection() {
        var ledger = WorkflowArtifactLedger()
        #expect(ledger.singleIPA == nil)
        let result = ActionResultEnvelope(action: "export", status: "success", payload: .object(["ipaPath": .string("ExampleApp.ipa")]))
        ledger.record(result, step: "1", workingDirectory: "/build")
        #expect(ledger.singleIPA == "/build/ExampleApp.ipa")
        var skipped = ledger
        skipped.recordIncomplete(action: "export", step: "2", reason: .skipped, customActions: [:])
        #expect(skipped.singleIPA == nil)
        ledger.record(result, step: "2", workingDirectory: "/other")
        #expect(ledger.singleIPA == nil)
    }

    @Test("Both platforms track workflow artifacts")
    func bothPlatformsCarryLedger() async throws {
        let seen = Mutex<[Bool]>([])
        let probe = ActionDescriptor(name: "probe", description: "Records whether a ledger is present") { _, context in
            seen.withLock { $0.append(context.artifactLedger != nil) }
            return ActionResultEnvelope(action: "probe", status: "success", payload: nil)
        }
        let registry = ActionRegistry()
        try await registry.register(probe)
        let executor = MockExecutor { _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }

        let androidResult = try await Workflow("a", steps: [WorkflowStep(action: "probe")])
            .run(context: makeTestActionContext(executor: executor, config: ResolvedConfig(platform: .android)), registry: registry)
        let iosResult = try await Workflow("b", steps: [WorkflowStep(action: "probe")])
            .run(context: makeTestActionContext(executor: executor, config: ResolvedConfig(platform: .ios)), registry: registry)
        for directory in [androidResult.artifactDirectory, iosResult.artifactDirectory].compactMap({ $0 }) {
            try? FileManager.default.removeItem(atPath: directory)
        }

        #expect(seen.withLock { $0 } == [true, true])
    }
}
