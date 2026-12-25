import Foundation
import MobileTesting
import SwiftyShell
import Synchronization
import TestCommons
import Testing

@testable import ShipItKit

@Suite("Failures counted without a name")
struct UnnamedTestFailureTests {
    /// Runs a test step that must fail, and returns the failure with the report it wrote.
    private func failure(
        _ options: TestAction.Options, context: ActionContext, report: URL
    ) async throws -> (exitCode: Int, count: Int, report: TestRunReport)? {
        var options = options
        options.reportPath = report.path
        do {
            _ = try await TestAction().run(with: options, context: context)
            return nil
        } catch ShipItError.testFailed(let exitCode, let count, _) {
            return (exitCode, count, try JSONDecoder().decode(TestRunReport.self, from: Data(contentsOf: report)))
        }
    }

    @Test("Flutter console output that counts failures without naming them fails the step, although Flutter exited 0")
    func flutterConsoleCounts() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let context = makeTestActionContext(
            executor: MockExecutor(stdout: "00:02 +11 -2: Some tests failed.\n"),
            config: ResolvedConfig(platform: .android, androidBuildSystem: .flutter), platform: .android)

        let failed = try #require(try await failure(.init(), context: context, report: scratch.url.appendingPathComponent("r.json")))
        #expect(failed.exitCode == 1)
        #expect(failed.count == 2)
        #expect(failed.report.summary.passed == 11)
        #expect(failed.report.summary.errored == 2)
    }

    private func jestProject(in directory: URL) throws {
        try #"{"name":"app","scripts":{"test":"jest"}}"#.write(
            to: directory.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
    }

    @Test("Jest results that count failures without naming them fail the step, although Jest exited 0", arguments: [true, false])
    func jestCounts(writesJSON: Bool) async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try jestProject(in: scratch.url)
        let executor = MockExecutor { command, _ in
            if writesJSON, command.description.contains("--outputFile") {
                try #"""
                {"numFailedTests":2,"numPassedTests":1,"numPendingTests":0,"numRuntimeErrorTestSuites":0,"testResults":[{"name":"a.test.ts",
                "status":"passed","assertionResults":[{"title":"ok","fullName":"s ok","status":"passed","failureMessages":[]}]}]}
                """#.write(to: scratch.url.appendingPathComponent(".shipit-jest-results.json"), atomically: true, encoding: .utf8)
            }
            return ShellOutput(stdout: "Tests: 2 failed, 1 passed, 3 total\n", exitCode: 0)
        }
        let context = makeTestActionContext(
            executor: executor,
            config: ResolvedConfig(platform: .android, androidBuildSystem: .reactNative, projectRoot: scratch.url.path), platform: .android)

        let failed = try #require(try await failure(.init(), context: context, report: scratch.url.appendingPathComponent("r.json")))
        #expect(failed.exitCode == 1)
        #expect(failed.count == 2)
        #expect(failed.report.summary.errored == 2)
    }

    @Test("A rerun that recovers the named Jest failure does not clear the unnamed one")
    func jestRerun() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try jestProject(in: scratch.url)
        let runs = Mutex(0)
        let executor = MockExecutor { command, _ in
            guard command.description.contains("--outputFile") else { return ShellOutput(exitCode: 0) }
            let first = runs.withLock {
                $0 += 1
                return $0 == 1
            }
            try """
            {"numFailedTests":\(first ? 2 : 0),"numPassedTests":\(first ? 0 : 1),"numPendingTests":0,"numRuntimeErrorTestSuites":0,
            "testResults":[{"name":"a.test.ts","status":"\(first ? "failed" : "passed")","assertionResults":[{"title":"t","fullName":"s t",
            "status":"\(first ? "failed" : "passed")","failureMessages":[]}]}]}
            """.write(to: scratch.url.appendingPathComponent(".shipit-jest-results.json"), atomically: true, encoding: .utf8)
            return ShellOutput(exitCode: first ? 1 : 0)
        }
        let context = makeTestActionContext(
            executor: executor,
            config: ResolvedConfig(platform: .android, androidBuildSystem: .reactNative, projectRoot: scratch.url.path), platform: .android)

        let failed = try #require(
            try await failure(
                .init(rerunFailedTests: .init(enabled: true, maxAttempts: 2)), context: context,
                report: scratch.url.appendingPathComponent("r.json")))
        #expect(runs.withLock { $0 } == 2)
        #expect(failed.count == 1)
        #expect(failed.report.summary.flaky == 1)
        #expect(failed.report.summary.errored == 1)
    }

    #if os(macOS)
    /// The first run of a plan with configurations A and B fails `named()` in both, and the rerun recovers it.
    ///
    /// The summary counts tests, not runs, so one failing test in two configurations is `failedTests: 1`.
    @Test("A plan with two configurations keeps the failures it does not name", arguments: [1, 2], [false, true])
    func twoConfigurationPlan(declaredFailures: Int, legacy: Bool) async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let runs = Mutex(0)
        let executor = MockExecutor { command, _ in
            let args = command.arguments
            if args.contains("xcresulttool") {
                let first = runs.withLock { $0 } == 1
                let result = first ? "Failed" : "Passed"
                let children = ["A", "B"].map { #"{"nodeType":"Test Plan Configuration","name":"\#($0)","result":"\#(result)"}"# }
                    .joined(separator: ",")
                if args.contains("summary") { return .init(stdout: "{\"failedTests\":\(first ? declaredFailures : 0)}", exitCode: 0) }
                if args.contains("test-details") { return .init(stdout: "{\"testRuns\":[\(children)]}", exitCode: 0) }
                guard args.contains("tests") else { return .init(exitCode: 0) }
                return .init(
                    stdout: """
                        {"testPlanConfigurations":[{"configurationName":"A"},{"configurationName":"B"}],"testNodes":[{"nodeType":"Test Case",
                        "nodeIdentifier":"C/named()","result":"\(result)","children":[\(children)]}]}
                        """, exitCode: 0)
            }
            guard args.contains("test-without-building") || args.last == "test" || args.first == "test" else { return .init(exitCode: 0) }
            writeResultBundle(for: args)
            let number = runs.withLock {
                $0 += 1
                return $0
            }
            return .init(exitCode: number == 1 ? 65 : 0)
        }
        let options = TestAction.Options(
            legacyCombinedTest: legacy ? true : nil, scheme: "App", destination: "platform=macOS",
            resultBundlePath: scratch.url.appendingPathComponent("r.xcresult").path,
            rerunFailedTests: .init(enabled: true, maxAttempts: 2))

        let failed = try await failure(
            options, context: .mock(executor: executor), report: scratch.url.appendingPathComponent("report.json"))
        #expect(runs.withLock { $0 } == 2)
        if declaredFailures == 1 {
            #expect(failed == nil, "the only failing test recovered in both configurations")
        } else {
            #expect(failed?.report.summary.errored == 1)
            #expect(failed?.report.summary.flaky == 2)
        }
    }
    #endif
}
