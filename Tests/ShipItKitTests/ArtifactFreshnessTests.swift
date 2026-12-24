import Foundation
import MobileCore
import MobileTesting
import SwiftyShell
import TestCommons
import Testing

@testable import ShipItKit

private func write(_ url: URL, modified: Date? = nil) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("artifact".utf8).write(to: url)
    if let modified {
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
}

@Suite("Android archive artifact selection")
struct AndroidArchiveSelectionTests {
    /// Archives a scratch Gradle project whose build writes `fresh` next to the `stale` files of an earlier build.
    private func archive(
        stale: [String] = [], fresh: [String] = [], buildSystem: AppFramework = .native
    ) async throws -> (path: String?, root: URL, scratch: TemporaryDirectory) {
        let scratch = try TemporaryDirectory(prefix: "AndroidArchive")
        let root = scratch.url
        for path in stale { try write(root.appendingPathComponent(path), modified: Date(timeIntervalSinceNow: -3600)) }
        let executor = MockExecutor { _, _ in
            for path in fresh { try write(root.appendingPathComponent(path)) }
            return ShellOutput(stdout: "BUILD SUCCESSFUL in 1s\n", stderr: "", exitCode: 0)
        }
        let context = makeTestActionContext(
            shell: ShellContext(executor: executor, workingDirectory: root.path),
            config: ResolvedConfig(platform: .android, androidBuildSystem: buildSystem), platform: .android)
        do {
            return (try await ArchiveAction().run(with: .init(), context: context).aabPath, root, scratch)
        } catch {
            try? scratch.remove()
            throw error
        }
    }

    private let directory = "app/build/outputs/bundle/release"

    @Test("The bundle this build wrote wins over an older one with a versioned name")
    func freshBundleWins() async throws {
        let result = try await archive(
            stale: ["\(directory)/app-1.2.0-release.aab"], fresh: ["\(directory)/app-1.3.0-release.aab"])
        defer { try? result.scratch.remove() }
        #expect(result.path.map { URL(fileURLWithPath: $0).lastPathComponent } == "app-1.3.0-release.aab")
    }

    @Test("A single up-to-date bundle is accepted")
    func upToDateBundle() async throws {
        let result = try await archive(stale: ["\(directory)/app-release.aab"])
        defer { try? result.scratch.remove() }
        #expect(result.path?.hasSuffix("app-release.aab") == true)
    }

    @Test("Several bundles and no way to tell them apart is an error that lists them")
    func ambiguousBundles() async throws {
        let error = await #expect(throws: ShipItError.self) {
            _ = try await archive(stale: ["\(directory)/app-1.2.0-release.aab", "\(directory)/app-1.3.0-release.aab"])
        }
        #expect(error?.errorDescription?.contains("app-1.2.0-release.aab") == true)
        #expect(error?.errorDescription?.contains("app-1.3.0-release.aab") == true)
    }

    @Test("Several flavors built without choosing one is an error that asks for the flavor")
    func missingFlavor() async throws {
        let error = await #expect(throws: ShipItError.self) {
            _ = try await archive(fresh: [
                "app/build/outputs/bundle/freeRelease/app-free-release.aab",
                "app/build/outputs/bundle/paidRelease/app-paid-release.aab",
            ])
        }
        #expect(error?.errorDescription?.contains("set flavor") == true)
        #expect(error?.errorDescription?.contains("app-paid-release.aab") == true)
    }

    @Test("Several flavors are an error even when this build rewrote only one of them")
    func missingFlavorWithOneFreshBundle() async throws {
        let error = await #expect(throws: ShipItError.self) {
            _ = try await archive(
                stale: ["app/build/outputs/bundle/paidRelease/app-paid-release.aab"],
                fresh: ["app/build/outputs/bundle/freeRelease/app-free-release.aab"])
        }
        #expect(error?.errorDescription?.contains("set flavor") == true)
        #expect(error?.errorDescription?.contains("app-paid-release.aab") == true)
    }

    @Test("The only flavor's bundle is found without naming the flavor")
    func singleFlavor() async throws {
        let result = try await archive(fresh: ["app/build/outputs/bundle/freeRelease/app-free-release.aab"])
        defer { try? result.scratch.remove() }
        #expect(result.path?.hasSuffix("app-free-release.aab") == true)
    }

    @Test("Flutter and React Native archives fail when no bundle was written", arguments: [AppFramework.flutter, .reactNative])
    func crossPlatformWithoutBundle(buildSystem: AppFramework) async throws {
        await #expect(throws: ShipItError.self) { _ = try await archive(buildSystem: buildSystem) }
    }
}

#if os(macOS)
@Suite("IPA handoff after an archive")
struct IPAHandoffTests {
    private func envelope(_ action: String, _ payload: [String: JSONValue]) -> ActionResultEnvelope {
        ActionResultEnvelope(action: action, status: "success", payload: .object(payload))
    }

    private let archived: [String: JSONValue] = ["archivePath": .string("./build/ExampleApp.xcarchive")]

    /// A project with one IPA left over from an earlier run.
    private func staleProject() throws -> (context: ActionContext, scratch: TemporaryDirectory) {
        let scratch = try TemporaryDirectory(prefix: "StaleIPA")
        let output = scratch.url.appendingPathComponent("export")
        try write(output.appendingPathComponent("Old.ipa"))
        let executor = MockExecutor { _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
        let config = ResolvedConfig(bundleID: "com.example.app", exportOutputDirectory: output.path)
        return (makeTestActionContext(executor: executor, config: config), scratch)
    }

    @Test("An archive that was not exported blocks a stale IPA")
    func archiveWithoutExport() throws {
        var (context, scratch) = try staleProject()
        defer { try? scratch.remove() }
        #expect(try CrossPlatformArtifactPaths.locateExportedIPA(context: context)?.hasSuffix("Old.ipa") == true)

        var ledger = WorkflowArtifactLedger()
        ledger.record(envelope("archive", archived), step: "1", workingDirectory: "/")
        context.artifactLedger = ledger

        let error = #expect(throws: ShipItError.self) {
            _ = try CrossPlatformArtifactPaths.locateExportedIPA(context: context)
        }
        #expect(error?.errorDescription?.contains("export") == true)
    }

    @Test("An archive after the last export blocks that export's IPA")
    func archiveAfterExport() throws {
        var (context, scratch) = try staleProject()
        defer { try? scratch.remove() }
        var ledger = WorkflowArtifactLedger()
        ledger.record(envelope("archive", archived), step: "1", workingDirectory: "/")
        ledger.record(envelope("export", ["ipaPath": .string("/work/New.ipa")]), step: "2", workingDirectory: "/")
        context.artifactLedger = ledger
        #expect(try CrossPlatformArtifactPaths.locateExportedIPA(context: context) == "/work/New.ipa")

        ledger.record(envelope("archive", archived), step: "3", workingDirectory: "/")
        context.artifactLedger = ledger
        #expect(throws: ShipItError.self) { _ = try CrossPlatformArtifactPaths.locateExportedIPA(context: context) }
    }

    @Test("Validation rejects archive then upload even when an old IPA exists")
    func validationIgnoresStaleIPA() throws {
        let (context, scratch) = try staleProject()
        defer { try? scratch.remove() }
        let custom = ["bundle": CustomActionConfig(steps: [.init(action: "archive")])]
        func issues(_ actions: [String]) -> [ValidationIssue] {
            let config = ResolvedConfig(
                bundleID: "com.example.app", exportOutputDirectory: context.config.exportOutputDirectory, customActions: custom)
            let steps = (actions + ["testflight"]).map { WorkflowStepConfig(action: $0) }
            return TestFlightAction.validationRules.compactMap {
                $0.evaluate(context: .init(options: [:], stepIndex: actions.count, allSteps: steps, config: config))
            }
        }
        #expect(issues(["archive"]).map(\.severity) == [.error])
        #expect(issues(["bundle"]).map(\.severity) == [.error])
        #expect(issues(["export", "archive"]).map(\.severity) == [.error])
        #expect(issues(["archive", "export"]).isEmpty)
        #expect(issues([]).isEmpty)
    }
}

@Suite("App Review submission order")
struct ReviewSubmissionOrderTests {
    @Test("The generated release workflow only submits with the upload")
    func generatedReleaseWorkflow() async throws {
        let inspection = ProjectInspection(
            rootPath: "/tmp/project",
            xcodeContainers: [.init(kind: "workspace", path: "App.xcworkspace")],
            preferredContainer: .init(kind: "workspace", path: "App.xcworkspace"),
            schemes: [
                .init(
                    name: "App", containerPath: "App.xcworkspace", bundleID: "com.example.app",
                    teamID: "TEAM12345", likelyRunnable: true)
            ],
            suggestedAppConfig: .init(
                workspace: "App.xcworkspace", scheme: "App", bundleID: "com.example.app",
                teamID: "TEAM12345"),
            existingShipfiles: [],
            fastlaneFiles: [],
            ciFiles: [],
            warnings: []
        )
        let yaml = ShipfileSuggester().suggest(goal: .release, platform: .ios, from: inspection).yaml
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let shipfile = scratch.url.appendingPathComponent("Shipfile.yml")
        try Data(yaml.utf8).write(to: shipfile)

        let config = try await ConfigResolver(environment: Environment(env: [:]))
            .resolve(cliOptions: CLIOptions(platform: .ios), shipfilePath: shipfile.path)

        let steps = try #require(config.workflows["release"]?.steps)
        let metadata = try #require(steps.first { $0.action == "metadata" }?.options?.objectValue)
        #expect(metadata["submit_for_review"] == nil)
        let upload = try #require(steps.first { $0.action == "upload" }?.options?.objectValue)
        #expect(upload["submit_for_review"] == .bool(true))
        #expect(!config.automaticRelease, "releasing after approval is left to the user")
        #expect(yaml.contains("Set automatic_release to true"))
        let uploadIndex = try #require(steps.firstIndex { $0.action == "upload" })
        let warnings = UploadAction.validationRules.compactMap {
            $0.evaluate(
                context: .init(
                    options: upload, stepIndex: uploadIndex,
                    allSteps: steps.map { .init(action: $0.action, options: $0.options) }, config: config))
        }
        #expect(warnings.isEmpty)
        let plan = try MetadataPlan.resolve(
            pull: nil, push: true, directory: nil, submitForReview: nil, automaticRelease: nil, phasedRelease: nil, config: config)
        #expect(!plan.submitForReview)
        #expect(!config.submitForReview)
    }

    @Test("Validation rejects a submitting metadata step before the upload")
    func submissionBeforeUpload() {
        let submit = WorkflowStepConfig(
            action: "metadata", options: .object(["push": .bool(true), "submit_for_review": .bool(true)]))
        let custom = [
            "store_page": CustomActionConfig(
                parameters: ["submit": .init(type: "bool", required: false, defaultValue: .bool(false))],
                steps: [
                    .init(
                        action: "metadata",
                        options: .object(["push": .bool(true), "submit_for_review": .string("{{param.submit}}")]))
                ])
        ]
        func isRejected(_ before: WorkflowStepConfig, _ action: String) -> Bool {
            let rules = BuiltInValidationRules.rules(for: action)
            let options: [String: JSONValue] = ["ipa_path": .string("a.ipa"), "ipa": .string("a.ipa")]
            let config = ResolvedConfig(bundleID: "com.example.app", customActions: custom)
            return rules.contains {
                $0.evaluate(
                    context: .init(options: options, stepIndex: 1, allSteps: [before, .init(action: action)], config: config)
                )?.severity == .error
            }
        }
        for action in ["upload", "testflight"] {
            #expect(isRejected(submit, action))
            #expect(isRejected(.init(action: "store_page", options: .object(["submit": .bool(true)])), action))
            #expect(!isRejected(.init(action: "store_page"), action))
            #expect(!isRejected(.init(action: "metadata", options: .object(["push": .bool(true)])), action))
        }
    }
}

@Suite("Result bundle discovery")
struct ResultBundleDiscoveryTests {
    private let coverageJSON = """
        {"targets":[{"name":"App.app","lineCoverage":0.5,"coveredLines":5,"executableLines":10,"files":[]}]}
        """

    private func context(root: URL, evidence: URL? = nil) -> ActionContext {
        let json = coverageJSON
        let executor = MockExecutor { _, _ in ShellOutput(stdout: json, stderr: "", exitCode: 0) }
        var context = makeTestActionContext(
            executor: executor, config: ResolvedConfig(appScheme: "App", projectRoot: root.path), platform: .ios)
        context.evidenceRoot = evidence?.path
        return context
    }

    /// Writes the evidence a test step leaves: result bundles and the report that names them.
    private func writeRun(_ name: String, in evidence: URL, attempts: [(reason: String, bundle: String)]) throws -> [String] {
        let run = evidence.appendingPathComponent("test-runs/\(name)")
        let recorded = try attempts.map { attempt in
            let bundle = run.appendingPathComponent(attempt.bundle)
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            return TestAttempt(
                attemptNumber: 1, reason: attempt.reason, metadata: ["destination": String(attempt.bundle.prefix(1))],
                summary: .init(passed: 1), source: bundle.path)
        }
        try writeJSON(
            TestRunReport(runner: .xcodebuild, source: run.path, attempts: recorded, summary: .init(passed: 1)),
            to: run.appendingPathComponent("report.json"))
        return recorded.compactMap(\.source)
    }

    @Test("Bundles left by earlier runs are never picked; the error lists them")
    func leftoversAreNotUsed() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        for path in ["build/App-tests.xcresult", "build/test-runs/ios-1/results.xcresult", "build/test-runs/ios-2/results.xcresult"] {
            try FileManager.default.createDirectory(at: scratch.url.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let context = context(root: scratch.url)

        let coverage = await #expect(throws: ShipItError.self) { _ = try await CoverageAction().run(with: .init(), context: context) }
        #expect(coverage?.errorDescription?.contains("xcresult_path") == true)
        #expect(coverage?.errorDescription?.contains("ios-2/results.xcresult") == true)
        let results = await #expect(throws: ShipItError.self) {
            _ = try await TestResultsAction().run(with: .init(), context: context)
        }
        #expect(results?.errorDescription?.contains("xcresult_path") == true)
    }

    @Test("In a workflow the test step's own full run is read, not a rerun of failed tests")
    func currentRunIsUsed() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try FileManager.default.createDirectory(
            at: scratch.url.appendingPathComponent("build/App-tests.xcresult"), withIntermediateDirectories: true)
        let evidence = scratch.url.appendingPathComponent("evidence")
        let bundles = try writeRun(
            "ios-now", in: evidence,
            attempts: [("initial", "1a.xcresult"), ("infrastructure", "1b.xcresult"), ("failed_tests", "1c.xcresult")])

        let result = try await CoverageAction().run(with: .init(), context: context(root: scratch.url, evidence: evidence))

        #expect(result.source == bundles[1])
    }

    @Test("After failing tests the native report is read, not the provisional one beside it")
    func provisionalReportIsIgnored() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let evidence = scratch.url.appendingPathComponent("evidence")
        let bundles = try writeRun("xcode-now", in: evidence, attempts: [("initial", "1.xcresult")])
        _ = try writeRun("ios-now", in: evidence, attempts: [("initial", "1-logs")])

        let result = try await CoverageAction().run(with: .init(), context: context(root: scratch.url, evidence: evidence))

        #expect(result.source == bundles[0])
    }

    @Test("Several destinations need an explicit coverage bundle")
    func severalBundles() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let evidence = scratch.url.appendingPathComponent("evidence")
        _ = try writeRun("ios-now", in: evidence, attempts: [("initial", "1.xcresult"), ("initial", "2.xcresult")])

        let error = await #expect(throws: ShipItError.self) {
            _ = try await CoverageAction().run(with: .init(), context: context(root: scratch.url, evidence: evidence))
        }
        #expect(error?.errorDescription?.contains("2.xcresult") == true)
    }
}
#endif
