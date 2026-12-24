import AppStoreConnectKit
import Foundation
import SwiftyShell
import Synchronization
import TestCommons
import Testing

@testable import ShipItKit

#if os(macOS)
@Suite("TestAction")
struct TestActionTests {

    private func xcodebuildTestCommands(from commands: [String]) -> [String] {
        commands.filter { $0.contains("xcodebuild") && $0.contains(" test") }
    }

    private func firstXcodebuildTestCommand(from commands: [String]) -> String {
        xcodebuildTestCommands(from: commands).first ?? ""
    }

    // MARK: - Success parsing

    @Test("Parses executed test count and forwards explicit result bundle path")
    func parsesSuccessfulOutput() async throws {
        let executor = MockExecutor { _, _ in
            ShellOutput(
                stdout: "Executed 5 tests, with 0 failures (0 unexpected) in 1.234 (1.567) seconds\n",
                stderr: "",
                exitCode: 0
            )
        }
        let context = ActionContext.mock(executor: executor)

        let result = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                scheme: "MockApp",
                destination: "platform=iOS Simulator,name=iPhone 16",
                resultBundlePath: "/tmp/Test.xcresult"
            ),
            context: context
        )

        #expect(result.passCount == 5)
        #expect(result.failCount == 0)
        #expect(result.skipCount == 0)
        #expect(result.resultBundlePath == "/tmp/Test.xcresult")
        #expect(result.passedTests.isEmpty)
        #expect(result.failedTests.isEmpty)
        #expect(result.succeeded)
    }

    @Test("Parses skipped test count from summary line")
    func parsesSkipCount() async throws {
        let executor = MockExecutor { _, _ in
            ShellOutput(
                // "2 skipped" precedes "0 failures"
                stdout: "Executed 10 tests, with 2 skipped and 0 failures (0 unexpected) in 2.000 (2.100) seconds\n",
                stderr: "",
                exitCode: 0
            )
        }
        let context = ActionContext.mock(executor: executor)

        let result = try await TestAction().run(
            with: .init(legacyCombinedTest: true, scheme: "MockApp", destination: "platform=iOS Simulator,name=iPhone 16"),
            context: context
        )

        #expect(result.passCount == 8)
        #expect(result.skipCount == 2)
        #expect(result.failCount == 0)
    }

    @Test("Selective iOS rerun preserves exit-65 failures and writes report", arguments: [false, true])
    func selectiveIOSRerunReportsFlakyTests(changedFailure: Bool) async throws {
        let scratch = try TemporaryDirectory(prefix: "IOSRerunReport")
        defer { try? scratch.remove() }
        let tempDirectory = scratch.url

        let resultBundlePath = tempDirectory.appendingPathComponent("Tests.xcresult").path
        let reportPath = tempDirectory.appendingPathComponent("test-report.json").path

        let initialTestsJSON = """
            {
              "subtests": [
                {
                  "name": "MyAppTests/LoginTests",
                  "subtests": [
                    { "identifier": "MyAppTests/LoginTests/testHappyPath()", "name": "testHappyPath()", "testStatus": "Success" },
                    { "identifier": "MyAppTests/LoginTests/testFlaky()", "name": "testFlaky()", "testStatus": "Failure" }
                  ]
                }
              ]
            }
            """
        let rerunTestsJSON = """
            {
              "subtests": [
                {
                  "name": "MyAppTests/LoginTests",
                  "subtests": [
                    { "identifier": "MyAppTests/LoginTests/\(changedFailure ? "initializationError()" : "testFlaky()")", "name": "rerun", "testStatus": "\(changedFailure ? "Failure" : "Success")" }
                  ]
                }
              ]
            }
            """

        let rerunTriggered = Mutex(false)
        let executor = MockExecutor { command, _ in
            let arguments = command.arguments
            if Array(arguments.prefix(4)) == ["xcresulttool", "get", "test-results", "summary"] {
                if rerunTriggered.withLock({ $0 }) {
                    return ShellOutput(
                        stdout:
                            "{ \"metrics\": { \"testsCount\": 1, \"testsFailedCount\": \(changedFailure ? 1 : 0), \"testsSkippedCount\": 0 } }",
                        stderr: "",
                        exitCode: 0)
                }
                return ShellOutput(
                    stdout: "{ \"metrics\": { \"testsCount\": 2, \"testsFailedCount\": 1, \"testsSkippedCount\": 0 } }", stderr: "",
                    exitCode: 0)
            }
            if Array(arguments.prefix(4)) == ["xcresulttool", "get", "test-results", "tests"] {
                if rerunTriggered.withLock({ $0 }) {
                    return ShellOutput(stdout: rerunTestsJSON, stderr: "", exitCode: 0)
                }
                return ShellOutput(stdout: initialTestsJSON, stderr: "", exitCode: 0)
            }
            if command.executableName == "xcodebuild" && arguments.contains("test") {
                if arguments.contains("-only-testing:MyAppTests/LoginTests/testFlaky()") {
                    rerunTriggered.withLock { $0 = true }
                    return ShellOutput(
                        stdout: "Executed 1 test\n", stderr: "", exitCode: changedFailure ? 65 : 0)
                }
                return ShellOutput(stdout: "Executed 2 tests, with 1 failure (0 unexpected) in 1.000 seconds\n", stderr: "", exitCode: 65)
            }
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }

        let context = ActionContext.mock(executor: executor)
        let options = TestAction.Options(
            legacyCombinedTest: true,
            scheme: "MockApp", destination: "platform=iOS Simulator,name=iPhone 16",
            resultBundlePath: resultBundlePath, rerunFailedTests: .init(enabled: true, maxAttempts: 2), reportPath: reportPath)
        if changedFailure {
            await #expect(throws: ShipItError.self) { try await TestAction().run(with: options, context: context) }
        } else {
            let result = try await TestAction().run(with: options, context: context)
            #expect(result.failCount == 0)
            #expect(result.report?.flakyTests.count == 1)
            #expect(result.report?.persistentFailedTests.isEmpty == true)
        }
        let report = try JSONDecoder().decode(TestRunReport.self, from: Data(contentsOf: URL(fileURLWithPath: reportPath)))
        if changedFailure {
            #expect(report.flakyTests.isEmpty)
            #expect(report.persistentFailedTests.contains { $0.stableID.contains("initializationError") })
        }
        #expect(
            executor.recordedCommands.contains { command in
                command.arguments.contains("-only-testing:MyAppTests/LoginTests/testFlaky()")
            })
    }

    @Test("iOS honors the attempt limit and stops after recovery", arguments: [1, 2, 3, 4])
    func iosAttemptLimit(maxAttempts: Int) async throws {
        let scratch = try TemporaryDirectory(prefix: "IOSAttemptLimit")
        defer { try? scratch.remove() }
        let directory = scratch.url
        let attempt = Mutex(0)
        let (executor, commands) = makeCaptureExecutor { command, _ in
            let description = command.description
            if description.contains("xcodebuild") && description.contains(" test") {
                let current = attempt.withLock {
                    $0 += 1
                    return $0
                }
                return ShellOutput(stdout: "Executed 1 test\n", stderr: "", exitCode: current < 3 ? 65 : 0)
            }
            let failing = attempt.withLock { $0 < 3 }
            if description.contains("xcresulttool get test-results summary") {
                return ShellOutput(
                    stdout: "{\"metrics\":{\"testsCount\":1,\"testsFailedCount\":\(failing ? 1 : 0),\"testsSkippedCount\":0}}", stderr: "",
                    exitCode: 0)
            }
            if description.contains("xcresulttool get test-results tests") {
                return ShellOutput(
                    stdout: """
                        {"subtests":[{"identifier":"AppTests/Tests/testFlaky()","name":"testFlaky()","testStatus":"\(failing ? "Failure" : "Success")"}]}
                        """, stderr: "", exitCode: 0)
            }
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        let options = TestAction.Options(
            legacyCombinedTest: true,
            scheme: "MockApp", destination: "platform=iOS Simulator,name=iPhone 16",
            resultBundlePath: directory.appendingPathComponent("Tests.xcresult").path,
            rerunFailedTests: .init(enabled: true, maxAttempts: maxAttempts))
        let context = ActionContext.mock(executor: executor)
        if maxAttempts < 3 {
            await #expect(throws: ShipItError.self) { try await TestAction().run(with: options, context: context) }
        } else {
            let result = try await TestAction().run(with: options, context: context)
            #expect(result.passCount == 1)
            #expect(result.report?.attempts.map(\.attemptNumber) == [1, 2, 3])
            #expect(result.report?.flakyTests.count == 1)
        }
        #expect(xcodebuildTestCommands(from: commands()).count == min(maxAttempts, 3))
    }

    // MARK: - Multi-destination

    @Test("Aggregates pass/skip counts across multiple destinations")
    func aggregatesCountsAcrossDestinations() async throws {
        let executor = MockExecutor { _, _ in
            ShellOutput(
                stdout: "Executed 5 tests, with 0 failures (0 unexpected) in 1.000 (1.100) seconds\n",
                stderr: "",
                exitCode: 0
            )
        }
        let context = ActionContext.mock(executor: executor)

        let result = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                scheme: "MockApp",
                destinations: [
                    "platform=iOS Simulator,name=iPhone 16",
                    "platform=iOS Simulator,name=iPhone 15",
                ]
            ),
            context: context
        )

        // 5 pass × 2 destinations = 10 total
        #expect(result.passCount == 10)
        #expect(result.failCount == 0)
        #expect(result.skipCount == 0)
    }

    @Test("Merges result bundles across multiple destinations before parsing")
    func mergesResultBundlesAcrossDestinations() async throws {
        let scratch = try TemporaryDirectory(prefix: "MultiDestinationResults")
        defer { try? scratch.remove() }
        let tempDirectory = scratch.url
        let resultBundlePath = tempDirectory.appendingPathComponent("Tests.xcresult").path

        let (executor, commands) = makeCaptureExecutor { command, _ in
            let description = command.description
            if description.contains("xcresulttool get test-results summary") {
                return ShellOutput(
                    stdout: "{ \"metrics\": { \"testsCount\": 10, \"testsFailedCount\": 0, \"testsSkippedCount\": 0 } }",
                    stderr: "",
                    exitCode: 0
                )
            }
            if description.contains("xcresulttool get test-results tests") {
                return ShellOutput(stdout: "{ \"subtests\": [] }", stderr: "", exitCode: 0)
            }
            if description.contains("xcresulttool merge") {
                return ShellOutput(stdout: "", stderr: "", exitCode: 0)
            }
            return ShellOutput(
                stdout: "Executed 5 tests, with 0 failures (0 unexpected) in 1.000 seconds\n",
                stderr: "",
                exitCode: 0
            )
        }
        let context = ActionContext.mock(executor: executor)

        let result = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                scheme: "MockApp",
                destinations: [
                    "platform=iOS Simulator,name=iPhone 16",
                    "platform=iOS Simulator,name=iPhone 15",
                ],
                resultBundlePath: resultBundlePath
            ),
            context: context
        )

        let captured = commands()
        #expect(captured.contains { $0.contains("Tests-1.xcresult") })
        #expect(captured.contains { $0.contains("Tests-2.xcresult") })
        #expect(captured.contains { $0.contains("xcresulttool merge") && $0.contains(resultBundlePath) })
        #expect(result.passCount == 10)
        #expect(result.resultBundlePath == resultBundlePath)
    }

    @Test("destinations array takes precedence over legacy destination string")
    func destinationsArrayWinsOverLegacyDestination() async throws {
        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "Executed 1 test, with 0 failures\n", stderr: "", exitCode: 0)
        }
        let context = ActionContext.mock(executor: executor)

        _ = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                scheme: "MockApp",
                destinations: ["platform=iOS Simulator,name=iPhone 16 Pro"],
                destination: "platform=iOS Simulator,name=iPhone 14"  // should be ignored
            ),
            context: context
        )

        let testCommands = xcodebuildTestCommands(from: commands())
        #expect(testCommands.count == 1, "Only one destination should be used")
        #expect(testCommands[0].contains("iPhone 16 Pro"))
        #expect(!testCommands[0].contains("iPhone 14"))
    }

    @Test("Legacy single destination string is promoted to one-element destinations list")
    func legacyDestinationIsPromoted() async throws {
        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "Executed 1 test, with 0 failures\n", stderr: "", exitCode: 0)
        }
        let context = ActionContext.mock(executor: executor)

        _ = try await TestAction().run(
            with: .init(legacyCombinedTest: true, scheme: "MockApp", destination: "platform=iOS Simulator,name=iPhone 15"),
            context: context
        )

        let testCommands = xcodebuildTestCommands(from: commands())
        #expect(testCommands.count == 1)
        #expect(testCommands[0].contains("iPhone 15"))
    }

    // MARK: - Missing destinations guard

    @Test("Throws invalidConfiguration when no destinations are provided")
    func throwsWhenNoDestinations() async throws {
        let executor = MockExecutor { _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
        let context = ActionContext.mock(executor: executor)

        do {
            _ = try await TestAction().run(with: .init(legacyCombinedTest: true, scheme: "MockApp"), context: context)
            Issue.record("Expected TestAction to throw when no destinations are configured")
        } catch let error as ShipItError {
            guard case .invalidConfiguration = error else {
                Issue.record("Expected .invalidConfiguration, got \(error)")
                return
            }
        }
    }

    @Test("Throws invalidConfiguration when destinations is an empty array")
    func throwsWhenDestinationsArrayIsEmpty() async throws {
        let executor = MockExecutor { _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
        let context = ActionContext.mock(executor: executor)

        do {
            _ = try await TestAction().run(
                with: .init(legacyCombinedTest: true, scheme: "MockApp", destinations: []),
                context: context
            )
            Issue.record("Expected TestAction to throw when destinations is empty")
        } catch let error as ShipItError {
            guard case .invalidConfiguration = error else {
                Issue.record("Expected .invalidConfiguration, got \(error)")
                return
            }
        }
    }

    // MARK: - Failure parsing

    @Test("Parses failure count from bulk summary line")
    func parsesFailureCountFromSummary() async throws {
        let executor = MockExecutor { command, _ in
            guard command.arguments.contains("test") else {
                return ShellOutput(stdout: "", stderr: "", exitCode: 0)
            }
            return ShellOutput(
                stdout: "** TEST FAILED ** (3 failures)\n",
                stderr: "",
                exitCode: 65
            )
        }
        let context = ActionContext.mock(executor: executor)

        do {
            _ = try await TestAction().run(
                with: .init(legacyCombinedTest: true, scheme: "MockApp", destination: "platform=iOS Simulator,name=iPhone 16"),
                context: context
            )
            Issue.record("Expected TestAction to throw")
        } catch let error as ShipItError {
            guard case .testFailed(let exitCode, let failureCount, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(exitCode == 65)
            #expect(failureCount == 3)
        }
    }

    @Test("Parses failure count from singular form '(1 failure)'")
    func parsesFailureCountSingular() async throws {
        let executor = MockExecutor { command, _ in
            guard command.arguments.contains("test") else {
                return ShellOutput(stdout: "", stderr: "", exitCode: 0)
            }
            return ShellOutput(
                stdout: "** TEST FAILED ** (1 failure)\n",
                stderr: "",
                exitCode: 65
            )
        }
        let context = ActionContext.mock(executor: executor)

        do {
            _ = try await TestAction().run(
                with: .init(legacyCombinedTest: true, scheme: "MockApp", destination: "platform=iOS Simulator,name=iPhone 16"),
                context: context
            )
            Issue.record("Expected TestAction to throw")
        } catch let error as ShipItError {
            guard case .testFailed(_, let failureCount, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(failureCount == 1)
        }
    }

    @Test("Counts per-test FAILED lines as fallback (parallel output)")
    func parsesPerTestFailureLines() async throws {
        let executor = MockExecutor { command, _ in
            guard command.arguments.contains("test") else {
                return ShellOutput(stdout: "", stderr: "", exitCode: 0)
            }
            return ShellOutput(
                stdout: """
                    MyTests.testFoo: FAILED
                    MyTests.testBar: FAILED
                    """,
                stderr: "",
                exitCode: 65
            )
        }
        let context = ActionContext.mock(executor: executor)

        do {
            _ = try await TestAction().run(
                with: .init(legacyCombinedTest: true, scheme: "MockApp", destination: "platform=iOS Simulator,name=iPhone 16"),
                context: context
            )
            Issue.record("Expected TestAction to throw")
        } catch let error as ShipItError {
            guard case .testFailed(_, let failureCount, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(failureCount == 2)
        }
    }

    // MARK: - Coverage

    @Test("Auto-derives result bundle path when enableCodeCoverage is true and no explicit path given")
    func autoDerivesResultBundlePathForCoverage() async throws {
        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "Executed 1 test, with 0 failures\n", stderr: "", exitCode: 0)
        }
        let context = ActionContext.mock(executor: executor)

        let result = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                scheme: "MockApp",
                destination: "platform=iOS Simulator,name=iPhone 16",
                enableCodeCoverage: true
            ),
            context: context
        )

        #expect(result.resultBundlePath == "./build/MockApp-tests.xcresult")
        let command = firstXcodebuildTestCommand(from: commands())
        #expect(command.contains("-enableCodeCoverage YES"))
        #expect(command.contains("-resultBundlePath ./build/MockApp-tests.xcresult"))
    }

    @Test("Explicit resultBundlePath takes precedence over auto-derived path when coverage enabled")
    func explicitPathTakesPrecedenceOverAutoPath() async throws {
        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "Executed 1 test, with 0 failures\n", stderr: "", exitCode: 0)
        }
        let context = ActionContext.mock(executor: executor)

        let result = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                scheme: "MockApp",
                destination: "platform=iOS Simulator,name=iPhone 16",
                enableCodeCoverage: true,
                resultBundlePath: "/custom/path.xcresult"
            ),
            context: context
        )

        #expect(result.resultBundlePath == "/custom/path.xcresult")
        let command = firstXcodebuildTestCommand(from: commands())
        #expect(command.contains("-resultBundlePath /custom/path.xcresult"))
        #expect(!command.contains("MockApp-tests.xcresult"))
    }

    // MARK: - Stale result bundle cleanup

    @Test("Removes stale result bundle before running tests when explicit path is set")
    func removesStaleResultBundleBeforeRun() async throws {
        // Create a temporary directory to act as a stale .xcresult bundle
        let fm = FileManager.default
        let tmpDir = NSTemporaryDirectory()
        let bundlePath = (tmpDir as NSString).appendingPathComponent("StaleBundle-\(Int(Date().timeIntervalSince1970)).xcresult")
        try fm.createDirectory(atPath: bundlePath, withIntermediateDirectories: true)
        #expect(fm.fileExists(atPath: bundlePath), "Pre-condition: stale bundle must exist before action runs")

        defer { try? fm.removeItem(atPath: bundlePath) }

        let executor = MockExecutor { _, _ in
            ShellOutput(stdout: "Executed 3 tests, with 0 failures\n", stderr: "", exitCode: 0)
        }
        let context = ActionContext.mock(executor: executor)

        let result = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                scheme: "MockApp",
                destination: "platform=iOS Simulator,name=iPhone 16",
                resultBundlePath: bundlePath
            ),
            context: context
        )

        #expect(result.passCount == 3)
        #expect(result.resultBundlePath == bundlePath)
        // The stale bundle was removed; xcodebuild (mocked) did not recreate it
        #expect(!fm.fileExists(atPath: bundlePath), "Stale bundle should have been removed before xcodebuild ran")
    }

    @Test("Removes auto-derived stale result bundle before running tests when coverage is enabled")
    func removesAutoDeriveStaleBundleForCoverage() async throws {
        let fm = FileManager.default
        // Use a distinct scheme name to avoid path collision with other tests.
        // Auto-derived path pattern: ./build/<scheme>-tests.xcresult
        let scheme = "StaleCoverageApp"
        let cwd = fm.currentDirectoryPath
        let buildDir = (cwd as NSString).appendingPathComponent("build")
        let bundlePath = (buildDir as NSString).appendingPathComponent("\(scheme)-tests.xcresult")

        // Create build dir + stale bundle if needed
        try? fm.createDirectory(atPath: buildDir, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: bundlePath) {
            try fm.createDirectory(atPath: bundlePath, withIntermediateDirectories: true)
        }
        #expect(fm.fileExists(atPath: bundlePath), "Pre-condition: stale auto-derived bundle must exist")

        defer { try? fm.removeItem(atPath: bundlePath) }

        let executor = MockExecutor { _, _ in
            ShellOutput(stdout: "Executed 2 tests, with 0 failures\n", stderr: "", exitCode: 0)
        }
        let context = ActionContext.mock(executor: executor)

        _ = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                scheme: scheme,
                destination: "platform=iOS Simulator,name=iPhone 16",
                enableCodeCoverage: true
            ),
            context: context
        )

        // The auto-derived stale bundle was removed before xcodebuild ran
        #expect(!fm.fileExists(atPath: bundlePath), "Auto-derived stale bundle should have been removed before xcodebuild ran")
    }

    // MARK: - xcodebuild flag passthrough

    @Test("Emits -enableCodeCoverage, -resultBundlePath, and -testPlan flags")
    func emitsCoverageAndTestPlanFlags() async throws {
        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "Executed 1 test, with 0 failures\n", stderr: "", exitCode: 0)
        }
        let context = ActionContext.mock(executor: executor)

        _ = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                scheme: "MockApp",
                destination: "platform=iOS Simulator,name=iPhone 16",
                enableCodeCoverage: true,
                resultBundlePath: "/tmp/Tests.xcresult",
                testPlan: "Smoke"
            ),
            context: context
        )

        let command = firstXcodebuildTestCommand(from: commands())
        #expect(command.contains("-enableCodeCoverage YES"))
        #expect(command.contains("-resultBundlePath /tmp/Tests.xcresult"))
        #expect(command.contains("-testPlan Smoke"))
    }

    @Test("Emits -only-testing for each target in onlyTesting array")
    func emitsOnlyTestingFlags() async throws {
        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "Executed 2 tests, with 0 failures\n", stderr: "", exitCode: 0)
        }
        let context = ActionContext.mock(executor: executor)

        _ = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                scheme: "MockApp",
                destination: "platform=iOS Simulator,name=iPhone 16",
                onlyTesting: ["MockAppTests/FeatureATests", "MockAppTests/FeatureBTests"]
            ),
            context: context
        )

        let command = firstXcodebuildTestCommand(from: commands())
        #expect(command.contains("-only-testing:MockAppTests/FeatureATests"))
        #expect(command.contains("-only-testing:MockAppTests/FeatureBTests"))
    }

    @Test("Emits -skip-testing for each target in skipTesting array")
    func emitsSkipTestingFlags() async throws {
        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "Executed 4 tests, with 0 failures\n", stderr: "", exitCode: 0)
        }
        let context = ActionContext.mock(executor: executor)

        _ = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                scheme: "MockApp",
                destination: "platform=iOS Simulator,name=iPhone 16",
                skipTesting: ["MockAppTests/SlowTests"]
            ),
            context: context
        )

        let command = firstXcodebuildTestCommand(from: commands())
        #expect(command.contains("-skip-testing:MockAppTests/SlowTests"))
    }

    @Test("Emits -retry-tests-on-failure when retryOnFailure is true")
    func emitsRetryFlag() async throws {
        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "Executed 1 test, with 0 failures\n", stderr: "", exitCode: 0)
        }
        let context = ActionContext.mock(executor: executor)

        _ = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                scheme: "MockApp",
                destination: "platform=iOS Simulator,name=iPhone 16",
                retryOnFailure: true
            ),
            context: context
        )

        let command = firstXcodebuildTestCommand(from: commands())
        #expect(command.contains("-retry-tests-on-failure"))
    }

    @Test("Does not emit -retry-tests-on-failure when retryOnFailure is nil or false")
    func omitsRetryFlagByDefault() async throws {
        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "Executed 1 test, with 0 failures\n", stderr: "", exitCode: 0)
        }
        let context = ActionContext.mock(executor: executor)

        _ = try await TestAction().run(
            with: .init(legacyCombinedTest: true, scheme: "MockApp", destination: "platform=iOS Simulator,name=iPhone 16"),
            context: context
        )

        let command = firstXcodebuildTestCommand(from: commands())
        #expect(!command.contains("-retry-tests-on-failure"))
    }

    @Test("Retries iOS infrastructure failures and succeeds on a later attempt")
    func retriesInfrastructureFailureAndRecovers() async throws {
        let attempts = Mutex(0)
        let (executor, commands) = makeCaptureExecutor { command, _ in
            guard command.arguments.contains("test") else {
                return ShellOutput(stdout: "", stderr: "", exitCode: 0)
            }
            let attempt = attempts.withLock {
                $0 += 1
                return $0
            }

            if attempt == 1 {
                throw ShellError.exitFailure(
                    command: "xcodebuild test",
                    output: ShellOutput(
                        stdout: "",
                        stderr: "Simulator device failed to launch com.example.MyUITests.xctrunner. The process failed to launch.",
                        exitCode: 65
                    )
                )
            }

            return ShellOutput(
                stdout: "Executed 2 tests, with 0 failures (0 unexpected) in 1.0 seconds\n",
                stderr: "",
                exitCode: 0
            )
        }
        let context = ActionContext.mock(executor: executor)

        let result = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                scheme: "MockApp",
                destination: "platform=iOS Simulator,name=iPhone 16",
                infrastructureRetry: .init(maxAttempts: 2, initialDelaySeconds: 0)
            ),
            context: context
        )

        #expect(result.passCount == 2)
        #expect(xcodebuildTestCommands(from: commands()).count == 2)
    }

    @Test("Does not retry normal test assertion failures")
    func doesNotRetryNormalTestFailures() async throws {
        let (executor, commands) = makeCaptureExecutor { command, _ in
            guard command.arguments.contains("test") else {
                return ShellOutput(stdout: "", stderr: "", exitCode: 0)
            }
            throw ShellError.exitFailure(
                command: "xcodebuild test",
                output: ShellOutput(
                    stdout: "** TEST FAILED ** (1 failure)\nMyTests.testFoo: FAILED\n",
                    stderr: "",
                    exitCode: 65
                )
            )
        }
        let context = ActionContext.mock(executor: executor)

        do {
            _ = try await TestAction().run(
                with: .init(
                    legacyCombinedTest: true,
                    scheme: "MockApp",
                    destination: "platform=iOS Simulator,name=iPhone 16",
                    infrastructureRetry: .init(maxAttempts: 3, initialDelaySeconds: 0)
                ),
                context: context
            )
            Issue.record("Expected normal test failure to be thrown")
        } catch let error as ShipItError {
            guard case .testFailed(_, let failureCount, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(failureCount == 1)
            #expect(xcodebuildTestCommands(from: commands()).count == 1)
        }
    }

    @Test("Infrastructure failure classifier matches xctrunner launch errors")
    func infrastructureFailureClassifierMatchesRunnerLaunch() {
        let classifier = IOSInfrastructureClassifier()
        #expect(
            classifier.isRetryable(
                log: "Simulator device failed to launch com.example.UITests.xctrunner."
            )
        )
        #expect(
            !classifier.isRetryable(
                log: "** TEST FAILED ** (2 failures)"
            )
        )
    }

    @Test("Android infrastructure classifier matches emulator disconnects")
    func androidClassifierMatchesEmulatorDisconnect() {
        let classifier = AndroidInfrastructureClassifier()
        #expect(
            classifier.isRetryable(log: "error: device offline\nINSTRUMENTATION_STATUS: Error")
        )
        #expect(
            !classifier.isRetryable(log: "Compilation failed; see the compiler error output for details.")
        )
    }

    @Test("Android infrastructure classifier retries infra signatures inside Gradle wrappers")
    func androidClassifierRetriesInfraInsideGradleWrapper() {
        let classifier = AndroidInfrastructureClassifier()
        #expect(
            classifier.isRetryable(
                log: "Execution failed for task ':app:connectedDebugAndroidTest'.\nCaused by: device offline"
            )
        )
    }

    @Test("Flutter infrastructure classifier matches tool crashes")
    func flutterClassifierMatchesToolCrash() {
        let classifier = FlutterInfrastructureClassifier()
        #expect(
            classifier.isRetryable(log: "The Flutter tool crashed. Report at github.com/flutter/flutter")
        )
        #expect(
            !classifier.isRetryable(log: "Error: Target of URI doesn't exist: 'package:foo/bar.dart'")
        )
    }

    @Test("ReactNative infrastructure classifier matches worker failures")
    func reactNativeClassifierMatchesWorkerFailure() {
        let classifier = ReactNativeInfrastructureClassifier()
        #expect(
            classifier.isRetryable(log: "FATAL ERROR: CALL_AND_RETRY_LAST Allocation failed - JavaScript heap out of memory")
        )
        #expect(
            !classifier.isRetryable(log: "SyntaxError: Unexpected token '<' at module.js:1")
        )
    }

    @Test("InfrastructureRetryScheduler respects backoff and jitter bounds")
    func schedulerBackoffAndJitter() {
        let delay = Duration.seconds(2)
        let cap = Duration.seconds(30)

        let next = InfrastructureRetryScheduler.nextDelay(current: delay, cap: cap)
        #expect(next == .seconds(4))

        // Cap enforcement
        let atCap = InfrastructureRetryScheduler.nextDelay(current: .seconds(20), cap: cap)
        #expect(atCap == cap)

        // Jitter should be within 75%-125% of delay
        for _ in 0..<20 {
            let jittered = InfrastructureRetryScheduler.applyJitter(to: .seconds(10))
            let seconds =
                Double(jittered.components.seconds)
                + Double(jittered.components.attoseconds) / 1_000_000_000_000_000_000
            #expect(seconds >= 7.5 && seconds <= 12.5)
        }
    }

    @Test("InfrastructureRetryScheduler caps jittered delay")
    func schedulerCapsJitteredDelay() {
        for _ in 0..<20 {
            let delay = InfrastructureRetryScheduler.capped(
                InfrastructureRetryScheduler.applyJitter(to: .seconds(10)),
                at: .seconds(5)
            )
            #expect(delay <= .seconds(5))
        }
    }

    @Test("Android test derives flavored unit test task")
    func androidTestDerivesFlavoredUnitTask() async throws {
        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "3 tests completed, 0 failed, 0 skipped\n", stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(
            platform: .android,
            androidModule: "app",
            androidBuildVariant: "prodDebug"
        )
        let claims = try TemporaryDirectory()
        defer { try? claims.remove() }
        let context = makeTestActionContext(
            shell: ShellContext(executor: executor, environment: ["AMOO_LEASE_DIR": claims.url.path]), config: config, platform: .android)

        _ = try await TestAction().run(with: .init(legacyCombinedTest: true, kind: .unit), context: context)

        #expect(commands().contains { $0.contains(":app:testProdDebugUnitTest") })
    }

    @Test("Android instrumented connected test defaults to root scope")
    func androidInstrumentedConnectedDefaultsToRootScope() async throws {
        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(
                stdout: "List of devices attached\nemulator-5554\tdevice\n> Task :app:connectedProdDebugAndroidTest NO-SOURCE\n",
                stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(
            platform: .android,
            androidModule: "app",
            androidBuildVariant: "prodDebug"
        )
        let claims = try TemporaryDirectory()
        defer { try? claims.remove() }
        let context = makeTestActionContext(
            shell: ShellContext(executor: executor, environment: ["AMOO_LEASE_DIR": claims.url.path]), config: config, platform: .android)

        // No explicit scope set — should default to root for connected instrumented tests
        _ = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                kind: .instrumented,
                devices: TestDeviceConfig(strategy: .connected)
            ),
            context: context
        )

        // Root scope: task is unqualified (no :app: prefix)
        #expect(commands().contains { $0.contains("connectedProdDebugAndroidTest") && !$0.contains(":app:") })
    }

    @Test("Android connected strategy falls back to booting a local emulator when none are attached")
    func androidConnectedStrategyFallsBackToLocalEmulator() async throws {
        let deviceListCalls = Mutex(0)
        let (executor, commands) = makeCaptureExecutor { command, _ in
            let description = command.description

            if description.contains("adb devices") {
                // The first listing (is a device attached?) is empty; once the emulator is started it shows up.
                let call = deviceListCalls.withLock { value in
                    value += 1
                    return value
                }
                return call == 1
                    ? ShellOutput(stdout: "List of devices attached\n\n", stderr: "", exitCode: 0)
                    : ShellOutput(
                        stdout:
                            "List of devices attached\nemulator-5554          device product:sdk_gphone64_arm64 model:Medium_Phone_API_35 device:emu64a transport_id:1\n",
                        stderr: "", exitCode: 0)
            }

            if description.contains("emulator -list-avds") {
                return ShellOutput(stdout: "Medium_Phone_API_35\n", stderr: "", exitCode: 0)
            }

            if description.contains("emu avd name") {
                return ShellOutput(stdout: "Medium_Phone_API_35\nOK\n", stderr: "", exitCode: 0)
            }

            if command.isBootCompletedQuery {
                return ShellOutput(stdout: "1\n", stderr: "", exitCode: 0)
            }

            if description.contains("connectedProdDebugAndroidTest") {
                return ShellOutput(stdout: "5 tests completed, 0 failed, 0 skipped\n", stderr: "", exitCode: 0)
            }

            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(
            platform: .android,
            androidModule: "app",
            androidBuildVariant: "prodDebug"
        )
        let claims = try TemporaryDirectory()
        defer { try? claims.remove() }
        let context = makeTestActionContext(
            shell: ShellContext(executor: executor, environment: ["AMOO_LEASE_DIR": claims.url.path]), config: config, platform: .android)

        _ = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                kind: .instrumented,
                devices: TestDeviceConfig(strategy: .connected, emulators: ["Medium_Phone_API_35"], promptLocally: false)
            ),
            context: context
        )

        #expect(commands().contains { $0.contains("emulator -list-avds") })
        #expect(commands().contains { $0.contains("connectedProdDebugAndroidTest") && !$0.contains(":app:") })
    }

    @Test("Android boot detection tolerates missing avd metadata in adb long output")
    func androidBootDetectionToleratesMissingAVDMetadata() async throws {
        let deviceListCalls = Mutex(0)
        let longDeviceListCalls = Mutex(0)
        let (executor, commands) = makeCaptureExecutor { command, _ in
            let description = command.description

            if description.contains("adb devices") && !description.contains("-l") {
                let callIndex = deviceListCalls.withLock {
                    $0 += 1
                    return $0
                }
                if callIndex == 1 {
                    return ShellOutput(stdout: "List of devices attached\n\n", stderr: "", exitCode: 0)
                }
                return ShellOutput(stdout: "List of devices attached\nemulator-5554\tdevice\n", stderr: "", exitCode: 0)
            }

            if description.contains("emulator -list-avds") {
                return ShellOutput(stdout: "Medium_Phone_API_35\n", stderr: "", exitCode: 0)
            }

            if description.contains("emulator @Medium_Phone_API_35") || description.contains("emulator -avd Medium_Phone_API_35") {
                return ShellOutput(stdout: "", stderr: "", exitCode: 0)
            }

            if description.contains("adb devices -l") {
                let callIndex = longDeviceListCalls.withLock {
                    $0 += 1
                    return $0
                }
                if callIndex == 1 {
                    return ShellOutput(stdout: "List of devices attached\n\n", stderr: "", exitCode: 0)
                }
                return ShellOutput(
                    stdout:
                        "List of devices attached\nemulator-5554          device product:sdk_gphone64_arm64 model:sdk_gphone64_arm64 device:emu64a transport_id:1\n",
                    stderr: "",
                    exitCode: 0
                )
            }

            if command.isBootCompletedQuery {
                return ShellOutput(stdout: "1\n", stderr: "", exitCode: 0)
            }

            if description.contains("uninstall com.example.app") {
                return ShellOutput(stdout: "Success\n", stderr: "", exitCode: 0)
            }

            if description.contains("connectedProdDebugAndroidTest") {
                return ShellOutput(stdout: "5 tests completed, 0 failed, 0 skipped\n", stderr: "", exitCode: 0)
            }

            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(
            platform: .android,
            androidModule: "app",
            androidBuildVariant: "prodDebug",
            androidPackageName: "com.example.app"
        )
        let claims = try TemporaryDirectory()
        defer { try? claims.remove() }
        let context = makeTestActionContext(
            shell: ShellContext(executor: executor, environment: ["AMOO_LEASE_DIR": claims.url.path]), config: config, platform: .android)

        _ = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                kind: .instrumented,
                devices: TestDeviceConfig(strategy: .connected, emulators: ["Medium_Phone_API_35"], promptLocally: false)
            ),
            context: context
        )

        // The console port is the first free one on this machine, so read it from the start command.
        let start = try #require(commands().first { $0.contains("Medium_Phone_API_35") && $0.contains("-port ") })
        let port = try #require(start.components(separatedBy: "-port ").last?.split(separator: " ").first)
        #expect(port != "5554", "a connected emulator already has that port")
        #expect(commands().contains { $0.contains("adb -s emulator-\(port) uninstall com.example.app") })
        #expect(commands().contains { $0.contains("connectedProdDebugAndroidTest") && !$0.contains(":app:") })
    }

    @Test("Android named emulators fall back to local prompt when configured AVD is unavailable")
    func androidNamedEmulatorsFallBackToLocalPromptWhenConfiguredAVDUnavailable() async throws {
        let (executor, commands) = makeCaptureExecutor { command, _ in
            let description = command.description

            if description.contains("emulator -list-avds") {
                return ShellOutput(stdout: "Medium_Phone_API_35\nPixel_Tablet_API_35\n", stderr: "", exitCode: 0)
            }

            if description.contains("emulator @Medium_Phone_API_35") {
                return ShellOutput(stdout: "", stderr: "", exitCode: 0)
            }

            if description.contains("adb devices -l") {
                return ShellOutput(
                    stdout:
                        "List of devices attached\nemulator-5554          device product:sdk_gphone64_arm64 model:Medium_Phone_API_35 device:emu64a transport_id:1 avd:Medium_Phone_API_35\n",
                    stderr: "",
                    exitCode: 0
                )
            }

            if command.isBootCompletedQuery {
                return ShellOutput(stdout: "1\n", stderr: "", exitCode: 0)
            }

            if description.contains("connectedProdDebugAndroidTest") {
                return ShellOutput(stdout: "5 tests completed, 0 failed, 0 skipped\n", stderr: "", exitCode: 0)
            }

            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(
            platform: .android,
            androidModule: "app",
            androidBuildVariant: "prodDebug"
        )
        let claims = try TemporaryDirectory()
        defer { try? claims.remove() }
        let context = makeTestActionContext(
            shell: ShellContext(executor: executor, environment: ["AMOO_LEASE_DIR": claims.url.path]), config: config, platform: .android)
        let selectedEmulators = Mutex<[String]>([])
        let action = TestAction(
            promptForAndroidEmulatorsHandler: { available in
                selectedEmulators.withLock { $0 = available }
                return ["Medium_Phone_API_35"]
            },
            isInteractiveTerminalHandler: { true }
        )

        _ = try await action.run(
            with: .init(
                legacyCombinedTest: true,
                kind: .instrumented,
                devices: TestDeviceConfig(
                    strategy: .namedEmulators,
                    emulators: ["Missing_AVD"],
                    promptLocally: true
                )
            ),
            context: context
        )

        #expect(selectedEmulators.withLock { $0 } == ["Medium_Phone_API_35", "Pixel_Tablet_API_35"])
        #expect(commands().contains { $0.contains("emulator -list-avds") })
        #expect(commands().contains { $0.contains("adb devices -l") })
        #expect(commands().contains { $0.contains("connectedProdDebugAndroidTest") && !$0.contains(":app:") })
    }

    @Test("Android named emulators fail clearly when configured AVD is unavailable and prompting is disabled")
    func androidNamedEmulatorsFailClearlyWhenConfiguredAVDUnavailableAndPromptingDisabled() async throws {
        let executor = MockExecutor { command, _ in
            let description = command.description

            if description.contains("emulator -list-avds") {
                return ShellOutput(stdout: "Medium_Phone_API_35\nPixel_Tablet_API_35\n", stderr: "", exitCode: 0)
            }

            Issue.record("Unexpected command: \(description)")
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(
            platform: .android,
            androidModule: "app",
            androidBuildVariant: "prodDebug"
        )
        let claims = try TemporaryDirectory()
        defer { try? claims.remove() }
        let context = makeTestActionContext(
            shell: ShellContext(executor: executor, environment: ["AMOO_LEASE_DIR": claims.url.path]), config: config, platform: .android)

        do {
            _ = try await TestAction().run(
                with: .init(
                    legacyCombinedTest: true,
                    kind: .instrumented,
                    devices: TestDeviceConfig(
                        strategy: .namedEmulators,
                        emulators: ["Missing_AVD"],
                        promptLocally: false
                    )
                ),
                context: context
            )
            Issue.record("Expected TestAction to throw when configured Android emulator is unavailable")
        } catch let error as ShipItError {
            guard case .invalidConfiguration(let reason) = error else {
                Issue.record("Expected .invalidConfiguration, got \(error)")
                return
            }
            #expect(reason.contains("Configured Android emulator(s) not found locally"))
            #expect(reason.contains("Missing_AVD"))
            #expect(reason.contains("Medium_Phone_API_35"))
        }
    }

    @Test("Android connected strategy in CI throws when no device is attached")
    func androidConnectedStrategyInCIThrowsWithoutAttachedDevice() async throws {
        let executor = MockExecutor { command, _ in
            let description = command.description

            if description.contains("adb devices") {
                return ShellOutput(stdout: "List of devices attached\n\n", stderr: "", exitCode: 0)
            }

            Issue.record("Unexpected command: \(description)")
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(
            platform: .android,
            ci: true,
            androidModule: "app",
            androidBuildVariant: "prodDebug"
        )
        let claims = try TemporaryDirectory()
        defer { try? claims.remove() }
        let context = makeTestActionContext(
            shell: ShellContext(executor: executor, environment: ["AMOO_LEASE_DIR": claims.url.path]), config: config, platform: .android)

        do {
            _ = try await TestAction().run(
                with: .init(
                    legacyCombinedTest: true,
                    kind: .instrumented,
                    devices: TestDeviceConfig(strategy: .connected)
                ),
                context: context
            )
            Issue.record("Expected TestAction to throw when CI has no Android device")
        } catch let error as ShipItError {
            guard case .invalidConfiguration(let reason) = error else {
                Issue.record("Expected .invalidConfiguration, got \(error)")
                return
            }
            #expect(reason.contains("connected device or emulator in CI"))
        }
    }

    @Test("Android instrumented connected test respects explicit scope: module")
    func androidInstrumentedConnectedRespectsExplicitModuleScope() async throws {
        let (executor, commands) = makeCaptureExecutor { command, _ in
            if command.description.contains("adb devices") {
                return ShellOutput(stdout: "List of devices attached\nemulator-5554\tdevice\n", stderr: "", exitCode: 0)
            }
            return ShellOutput(stdout: "2 tests completed, 0 failed, 0 skipped\n", stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(
            platform: .android,
            androidModule: "app",
            androidBuildVariant: "prodDebug"
        )
        let claims = try TemporaryDirectory()
        defer { try? claims.remove() }
        let context = makeTestActionContext(
            shell: ShellContext(executor: executor, environment: ["AMOO_LEASE_DIR": claims.url.path]), config: config, platform: .android)

        // Explicit scope: module must be respected
        _ = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                kind: .instrumented,
                scope: .module,
                devices: TestDeviceConfig(strategy: .connected)
            ),
            context: context
        )

        #expect(commands().contains { $0.contains(":app:connectedProdDebugAndroidTest") })
    }

    @Test("Android managed device test derives group variant task")
    func androidManagedDeviceDerivesGroupTask() async throws {
        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "3 tests completed, 0 failed, 0 skipped\n", stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(
            platform: .android,
            androidModule: "app",
            androidBuildVariant: "prodDebug"
        )
        let claims = try TemporaryDirectory()
        defer { try? claims.remove() }
        let context = makeTestActionContext(
            shell: ShellContext(executor: executor, environment: ["AMOO_LEASE_DIR": claims.url.path]), config: config, platform: .android)

        _ = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                kind: .instrumented,
                devices: TestDeviceConfig(strategy: .managed, group: "pixel2api30")
            ),
            context: context
        )

        #expect(commands().contains { $0.contains(":app:pixel2api30ProdDebugAndroidTest") })
    }

    // MARK: - Auto-discovery of simulator destinations

    @Test("Auto-discovers iPhone simulator when no destinations configured")
    func autoDiscoversiPhoneSimulator() async throws {
        nonisolated(unsafe) var callIndex = 0
        let executor = MockExecutor { command, _ in
            let desc = command.description
            callIndex += 1
            // First call: xcodebuild -showdestinations (from DestinationDiscovery)
            if desc.contains("-showdestinations") || desc.contains("showDestinations") {
                return ShellOutput(
                    stdout: """
                        Available destinations for the "MockApp" scheme:
                            { platform:iOS Simulator, id:SIM-1, OS:18.2, name:iPhone 16 Pro }
                            { platform:iOS Simulator, id:SIM-2, OS:18.2, name:iPhone 16 }
                            { platform:iOS Simulator, id:SIM-3, OS:17.5, name:iPhone 15 }
                        """,
                    stderr: "",
                    exitCode: 0
                )
            }
            // Second call: xcodebuild test (the actual test run)
            return ShellOutput(
                stdout: "Executed 5 tests, with 0 failures (0 unexpected) in 1.234 (1.567) seconds\n",
                stderr: "",
                exitCode: 0
            )
        }
        let context = ActionContext.mock(executor: executor)

        // No destinations or destination in options — should auto-discover
        let result = try await TestAction().run(
            with: .init(legacyCombinedTest: true, scheme: "MockApp"),
            context: context
        )

        #expect(result.passCount == 5)
        #expect(result.failCount == 0)
    }

    @Test("Auto-discovery asks again when only placeholder destinations are listed")
    func autoDiscoveryRetriesPlaceholderOnlyList() async throws {
        let queries = Mutex(0)
        let (executor, commands) = makeCaptureExecutor { command, _ in
            guard command.description.contains("-showdestinations") else {
                return ShellOutput(stdout: "{}", stderr: "", exitCode: 0)
            }
            let query = queries.withLock { count in
                count += 1
                return count
            }
            // A cold CoreSimulator lists only placeholders the first time.
            let simulators =
                query == 1 ? "" : "        { platform:iOS Simulator, arch:arm64, id:SIM-1, OS:27.2, name:iPhone 18 Pro }\n"
            return ShellOutput(
                stdout: """
                    \tDestinations compatible with the "MockApp" scheme:
                    \t\t{ platform:iOS, id:dvtdevice-DVTiPhonePlaceholder-iphoneos:placeholder, name:Any iOS Device }
                    \t\t{ platform:iOS Simulator, id:dvtdevice-DVTiOSDeviceSimulatorPlaceholder-iphonesimulator:placeholder, name:Any iOS Simulator Device }
                    \(simulators)
                    """,
                stderr: "", exitCode: 0)
        }
        let destination = try await TestAction().autoDiscoverDestination(
            scheme: "MockApp", context: .mock(executor: executor), retryDelay: .zero)
        #expect(destination.contains("SIM-1") || destination.contains("iPhone 18 Pro"))
        #expect(queries.withLock { $0 } == 2)
        #expect(commands().contains { $0.contains("simctl") && $0.contains("list") }, "listing the devices loads them")
    }

    @Test("Auto-discovery gives up after three placeholder-only lists")
    func autoDiscoveryGivesUp() async throws {
        let queries = Mutex(0)
        let executor = MockExecutor { command, _ in
            if command.description.contains("-showdestinations") { queries.withLock { $0 += 1 } }
            return ShellOutput(
                stdout: "\t\t{ platform:iOS Simulator, id:dvtdevice-placeholder, name:Any iOS Simulator Device }\n", stderr: "",
                exitCode: 0)
        }
        await #expect(throws: ShipItError.self) {
            _ = try await TestAction().autoDiscoverDestination(scheme: "MockApp", context: .mock(executor: executor), retryDelay: .zero)
        }
        #expect(queries.withLock { $0 } == 3)
    }

    @Test("Auto-discovery prefers highest OS version and Pro models")
    func autoDiscoveryPrefersBestSimulator() async throws {
        let (executor, commands) = makeCaptureExecutor { command, _ in
            let desc = command.description
            if desc.contains("-showdestinations") || desc.contains("showDestinations") {
                return ShellOutput(
                    stdout: """
                            { platform:iOS Simulator, id:SIM-1, OS:17.5, name:iPhone 15 Pro }
                            { platform:iOS Simulator, id:SIM-2, OS:18.2, name:iPhone 16 }
                            { platform:iOS Simulator, id:SIM-3, OS:18.2, name:iPhone 16 Pro }
                        """,
                    stderr: "",
                    exitCode: 0
                )
            }
            return ShellOutput(
                stdout: "Executed 1 test, with 0 failures\n",
                stderr: "",
                exitCode: 0
            )
        }
        let context = ActionContext.mock(executor: executor)

        _ = try await TestAction().run(with: .init(legacyCombinedTest: true, scheme: "MockApp"), context: context)

        let testCommand = firstXcodebuildTestCommand(from: commands())
        #expect(testCommand.contains("id=SIM-3"))
    }

    @Test("Auto-discovery throws when only non-iPhone simulators are available")
    func autoDiscoveryThrowsWhenNoiPhones() async throws {
        let executor = MockExecutor { command, _ in
            let desc = command.description
            if desc.contains("-showdestinations") || desc.contains("showDestinations") {
                return ShellOutput(
                    stdout: """
                            { platform:iOS Simulator, id:SIM-1, OS:18.2, name:Apple Watch Series 9 }
                            { platform:macOS, id:MAC-1, name:My Mac }
                        """,
                    stderr: "",
                    exitCode: 0
                )
            }
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        let context = ActionContext.mock(executor: executor)

        do {
            _ = try await TestAction().run(with: .init(legacyCombinedTest: true, scheme: "MockApp"), context: context)
            Issue.record("Expected TestAction to throw when no iPhone simulators found")
        } catch let error as ShipItError {
            guard case .invalidConfiguration(let reason) = error else {
                Issue.record("Expected .invalidConfiguration, got \(error)")
                return
            }
            #expect(reason.contains("Could not auto-discover"))
        }
    }

    @Test("Auto-discovery skips when explicit destinations are provided")
    func autoDiscoverySkippedWithExplicitDestinations() async throws {
        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(
                stdout: "Executed 1 test, with 0 failures\n",
                stderr: "",
                exitCode: 0
            )
        }
        let context = ActionContext.mock(executor: executor)

        _ = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                scheme: "MockApp",
                destinations: ["platform=iOS Simulator,name=iPhone 15,OS=17.5"]
            ),
            context: context
        )

        // Explicit destinations should still drive the xcodebuild test invocation.
        // A preflight simulator lookup may run now to resolve the uninstall target.
        #expect(xcodebuildTestCommands(from: commands()).contains { $0.contains("iPhone 15") })
    }

    /// Rows as Xcode lists them: the Mac once per variant, generic rows, and one simulator once per architecture.
    private static let duplicateRowListing = """
        \tDestinations compatible with the "MockApp" scheme:
        \t\t{ platform:macOS, arch:arm64, id:MAC-1, name:My Mac }
        \t\t{ platform:macOS, arch:arm64, variant:Mac Catalyst, id:MAC-1, name:My Mac }
        \t\t{ platform:iOS Simulator, id:dvtdevice-DVTiOSDeviceSimulatorPlaceholder-iphonesimulator:placeholder, name:Any iOS Simulator Device }
        \t\t{ platform:macOS, name:Any Mac }
        \t\t{ platform:iOS Simulator, arch:arm64, id:SIM-PRO, OS:27.3, name:iPhone 18 Pro }
        \t\t{ platform:iOS Simulator, arch:x86_64, id:SIM-PRO, OS:27.3, name:iPhone 18 Pro }
        \t\t{ platform:iOS Simulator, arch:arm64, id:SIM-17, OS:27.3, name:iPhone 17 }
        """

    @Test("Auto-discovery passes one simulator by id when it is listed once per architecture")
    func autoDiscoveryCollapsesDuplicateArchitectures() async throws {
        let (executor, commands) = makeCaptureExecutor { command, _ in
            if command.description.contains("-showdestinations") {
                return ShellOutput(stdout: Self.duplicateRowListing, stderr: "", exitCode: 0)
            }
            return ShellOutput(stdout: "Executed 1 test, with 0 failures\n", stderr: "", exitCode: 0)
        }

        _ = try await TestAction().run(with: .init(legacyCombinedTest: true, scheme: "MockApp"), context: .mock(executor: executor))

        let testCommand = firstXcodebuildTestCommand(from: commands())
        #expect(testCommand.contains("platform=iOS Simulator,id=SIM-PRO"))
        #expect(!testCommand.contains("arch="))
        #expect(!testCommand.contains("MAC-1"))
    }

    @Test("Auto-discovery keeps destinations xcodebuild lists even when it exits non-zero")
    func autoDiscoveryUsesListingFromFailedRun() async throws {
        let executor = MockExecutor { _, _ in
            ShellOutput(stdout: Self.duplicateRowListing, stderr: "xcodebuild: error: some destinations are ineligible", exitCode: 70)
        }

        let destination = try await TestAction().autoDiscoverDestination(
            scheme: "MockApp", context: .mock(executor: executor), retryDelay: .zero)

        #expect(destination == "platform=iOS Simulator,id=SIM-PRO")
    }

    @Test("A failed destination listing stops the run with invalidConfiguration naming the exit status")
    func autoDiscoveryCommandFailure() async throws {
        let (executor, commands) = makeCaptureExecutor { command, _ in
            if command.description.contains("-showdestinations") {
                return ShellOutput(
                    stdout: "",
                    stderr: "xcodebuild: error: The project named \"MockApp\" does not contain a scheme named \"Missing\".",
                    exitCode: 65
                )
            }
            return ShellOutput(stdout: "Executed 1 test, with 0 failures\n", stderr: "", exitCode: 0)
        }

        await #expect {
            _ = try await TestAction().run(with: .init(legacyCombinedTest: true, scheme: "Missing"), context: .mock(executor: executor))
        } throws: { error in
            guard case ShipItError.invalidConfiguration(let reason) = error else { return false }
            return reason.contains("Could not list destinations for scheme 'Missing'") && reason.contains("exited 65")
                && reason.contains("does not contain a scheme named")
        }
        #expect(xcodebuildTestCommands(from: commands()).isEmpty)
    }

    @Test("A named simulator destination resolves to one id when the simulator is listed once per architecture")
    func resolveNamedSimulatorWithDuplicateArchitectures() async throws {
        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: Self.duplicateRowListing, stderr: "", exitCode: 0)
        }
        let context = ActionContext.mock(executor: executor)

        let named = try await TestAction().resolveSimulatorUDID(
            scheme: "MockApp", destination: "platform=iOS Simulator,name=iPhone 18 Pro", context: context)
        let missing = try await TestAction().resolveSimulatorUDID(
            scheme: "MockApp", destination: "platform=iOS Simulator,name=iPhone 99", context: context)
        let mac = try await TestAction().resolveSimulatorUDID(scheme: "MockApp", destination: "platform=macOS,arch=arm64", context: context)

        #expect(named == "SIM-PRO")
        #expect(missing == nil)
        #expect(mac == nil)
        #expect(commands().filter { $0.contains("-showdestinations") }.count == 2, "a macOS destination needs no listing")
    }

    @Test("Resolving a named simulator surfaces a failed listing as invalidConfiguration")
    func resolveNamedSimulatorCommandFailure() async throws {
        let executor = MockExecutor { _, _ in
            ShellOutput(stdout: "", stderr: "xcodebuild: error: Could not resolve package dependencies.", exitCode: 74)
        }

        await #expect {
            _ = try await TestAction().resolveSimulatorUDID(
                scheme: "MockApp", destination: "platform=iOS Simulator,name=iPhone 18 Pro", context: .mock(executor: executor))
        } throws: { error in
            guard case ShipItError.invalidConfiguration(let reason) = error else { return false }
            return reason.contains("exited 74")
        }
    }

    // MARK: - Missing scheme

    #if os(macOS)
    @Test("Throws invalidConfiguration when no scheme is resolvable")
    func throwsWhenNoScheme() async throws {
        // Build a context whose config has no appScheme so the guard in TestAction fires.
        let executor = MockExecutor { _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
        let shell = ShellContext(executor: executor)
        let config = ResolvedConfig(appScheme: nil, bundleID: "com.example.mock", teamID: "T123")
        let dummyKeyData = Data(
            "-----BEGIN EC PRIVATE KEY-----\nMHQCAQEEIBkg4DUVQ1fIFUHBABCLRrFwNVm7MAkGByqGSM49AgEFoWQDYgAE\n-----END EC PRIVATE KEY-----"
                .utf8)
        let ascClient = AppStoreConnectClient(keyID: "K", issuerID: "I", privateKeyData: dummyKeyData)
        let context = ActionContext(
            shell: shell,
            logger: .forType(subsystem: "ShipItSwiftyTests", TestAction.self),
            config: config,
            appStoreConnect: ascClient
        )

        do {
            _ = try await TestAction().run(with: .init(legacyCombinedTest: true, ), context: context)
            Issue.record("Expected TestAction to throw")
        } catch let error as ShipItError {
            guard case .invalidConfiguration = error else {
                Issue.record("Expected .invalidConfiguration, got \(error)")
                return
            }
        }
    }

    @Test("Android JUnit XML fallback includes named passed and failed tests")
    func androidJUnitXMLFallbackIncludesNamedTests() async throws {
        let scratch = try TemporaryDirectory(prefix: "ShipItJUnitNamed")
        defer { try? scratch.remove() }
        let tempDirectory = scratch.url

        let reportsDirectory =
            tempDirectory
            .appendingPathComponent("app/build/test-results/testProdDebugUnitTest", isDirectory: true)
        try FileManager.default.createDirectory(at: reportsDirectory, withIntermediateDirectories: true)

        let passingXML = """
            <?xml version="1.0" encoding="UTF-8"?>
            <testsuite name="com.example.FeatureTests" tests="1" skipped="0" failures="0" errors="0">
              <testcase name="testHappyPath" classname="com.example.FeatureTests" time="0.01"/>
            </testsuite>
            """
        let failingXML = """
            <?xml version="1.0" encoding="UTF-8"?>
            <testsuite name="com.example.FeatureTests" tests="1" skipped="0" failures="1" errors="0">
              <testcase name="testOfflineMode" classname="com.example.FeatureTests" time="0.02">
                <failure message="boom"/>
              </testcase>
            </testsuite>
            """

        // Stale results are cleared before a run, so the reports must be written by the (mock) Gradle run.
        let (executor, _) = makeCaptureExecutor { _, _ in
            try FileManager.default.createDirectory(at: reportsDirectory, withIntermediateDirectories: true)
            try passingXML.write(
                to: reportsDirectory.appendingPathComponent("TEST-com.example.FeatureTests-passing.xml"),
                atomically: true,
                encoding: .utf8
            )
            try failingXML.write(
                to: reportsDirectory.appendingPathComponent("TEST-com.example.FeatureTests-failing.xml"),
                atomically: true,
                encoding: .utf8
            )
            return ShellOutput(stdout: "", stderr: "", exitCode: 1)
        }
        let config = ResolvedConfig(
            platform: .android,
            androidModule: "app",
            androidBuildVariant: "prodDebug",
            gradleProjectDir: tempDirectory.path
        )
        let claims = try TemporaryDirectory()
        defer { try? claims.remove() }
        let context = makeTestActionContext(
            shell: ShellContext(executor: executor, environment: ["AMOO_LEASE_DIR": claims.url.path]), config: config, platform: .android)

        let reportPath = tempDirectory.appendingPathComponent("report.json").path
        await #expect(throws: ShipItError.self) {
            try await TestAction().run(
                with: .init(legacyCombinedTest: true, reportPath: reportPath, kind: .unit), context: context)
        }

        let report = try JSONDecoder().decode(TestRunReport.self, from: Data(contentsOf: URL(fileURLWithPath: reportPath)))
        #expect(report.summary.passed == 1)
        #expect(report.summary.failed == 1)
        #expect(report.persistentFailedTests.map(\.name) == ["testOfflineMode"])
    }

    @Test("Android unit rerun uses --tests filters and writes report")
    func androidUnitRerunUsesGradleTestFilters() async throws {
        let scratch = try TemporaryDirectory(prefix: "AndroidRerun")
        defer { try? scratch.remove() }
        let tempDirectory = scratch.url

        let reportPath = tempDirectory.appendingPathComponent("android-test-report.json").path
        let (executor, commands) = makeCaptureExecutor { command, _ in
            let description = command.description
            if description.contains("--tests com.example.FeatureTests.testOfflineMode") {
                return ShellOutput(stdout: "1 tests completed, 0 failed, 0 skipped\n", stderr: "", exitCode: 0)
            }
            return ShellOutput(
                stdout:
                    "2 tests completed, 1 failed, 0 skipped\ncom.example.FeatureTests.testHappyPath PASSED\ncom.example.FeatureTests.testOfflineMode FAILED\n",
                stderr: "",
                exitCode: 0
            )
        }

        let config = ResolvedConfig(
            platform: .android,
            androidModule: "app",
            androidBuildVariant: "debug",
            gradleProjectDir: tempDirectory.path
        )
        let claims = try TemporaryDirectory()
        defer { try? claims.remove() }
        let context = makeTestActionContext(
            shell: ShellContext(executor: executor, environment: ["AMOO_LEASE_DIR": claims.url.path]), config: config, platform: .android)

        let result = try await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                rerunFailedTests: .init(enabled: true, maxAttempts: 2),
                reportPath: reportPath,
                kind: .unit
            ),
            context: context
        )

        #expect(result.failCount == 0)
        #expect(result.report?.flakyTests.count == 1)
        #expect(FileManager.default.fileExists(atPath: reportPath))
        #expect(commands().contains { $0.contains("--tests") && $0.contains("com.example.FeatureTests.testOfflineMode") })
    }
    #endif
}
#endif
