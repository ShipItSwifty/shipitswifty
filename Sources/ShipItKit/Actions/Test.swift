import FlutterKit
import Foundation
import GradleKit
import Logging
import MobileBuild
import MobileCore
import MobileDevices
import MobileTesting
import NodeCLIKit
import SwiftyShell
import XcodeBuildKit
import XcrunKit

/// What category of test is being run.
///
/// This drives whether ShipIt needs to orchestrate devices before executing.
/// - `unit`: JVM/host tests — no device needed.
/// - `instrumented`: Tests requiring the Android framework (emulator or physical device).
/// - `e2e`: Full user-journey tests via an external tool (Maestro, Detox, etc.) — reserved for future use.
public enum TestKind: String, Codable, Sendable, CaseIterable {
    case unit
    case instrumented
    case e2e
}

extension ParsedTestCase {
    fileprivate var legacyOutputName: String {
        switch rerunSelector {
        case .xcodeOnlyTesting(let value):
            return Self.formatXCTestName(value)
        case .swiftTestFilter(let value):
            return value
        case .gradleTestFilter(let value):
            return Self.formatGradleTestName(value)
        case .jest(_, let fullName):
            return Self.formatJestName(fullName)
        case .flutter(let name):
            return name
        case .unsupported(let rawIdentifier):
            return rawIdentifier
        case .none:
            return name
        }
    }

    /// `-[Module.Class testMethod]` → `Class.testMethod`
    fileprivate static func formatXCTestName(_ raw: String) -> String {
        // Strip leading `-[` and trailing `]`
        var s = raw
        if s.hasPrefix("-[") { s = String(s.dropFirst(2)) }
        if s.hasSuffix("]") { s = String(s.dropLast()) }
        // Split on the first space: left = "Module.ClassName", right = "testMethod"
        guard let spaceIdx = s.firstIndex(of: " ") else { return raw }
        let classPath = String(s[s.startIndex..<spaceIdx])
        let method = String(s[s.index(after: spaceIdx)...])
        let className = classPath.split(separator: ".").last.map(String.init) ?? classPath
        return "\(className).\(method)"
    }

    /// `com.example.SomeTest.someMethod` → `SomeTest.someMethod`
    private static func formatGradleTestName(_ raw: String) -> String {
        let parts = raw.split(separator: ".")
        guard parts.count >= 2 else { return raw }
        return parts.suffix(2).joined(separator: ".")
    }

    /// Jest fullName is already readable ("Suite testName") — reformat as "Suite > testName"
    private static func formatJestName(_ fullName: String) -> String {
        // Jest concatenates describe + test with a space: "SuiteName test name here"
        // Split on first space to separate suite from test description.
        guard let spaceIdx = fullName.firstIndex(of: " ") else { return fullName }
        let suite = String(fullName[fullName.startIndex..<spaceIdx])
        let test = String(fullName[fullName.index(after: spaceIdx)...])
        return "\(suite) > \(test)"
    }
}

private struct TestExecutionSnapshot: Sendable {
    let summary: TestSummary
    let passedTests: [String]
    let failedTests: [String]
    let parsedRun: ParsedTestRun?

    init(
        summary: TestSummary,
        passedTests: [String] = [],
        failedTests: [String] = [],
        parsedRun: ParsedTestRun? = nil
    ) {
        self.summary = summary
        self.passedTests = passedTests
        self.failedTests = failedTests
        self.parsedRun = parsedRun
    }
}

extension TestExecutionSnapshot {
    fileprivate var failedParsedTests: [ParsedTestCase] {
        if let parsedRun {
            return parsedRun.testCases.filter { $0.status == .failed || $0.status == .errored }
        }
        return failedTests.map {
            ParsedTestCase(
                stableID: $0,
                name: $0,
                status: .failed,
                rerunSelector: .unsupported(rawIdentifier: $0)
            )
        }
    }

    /// Failures the run counted without naming a test. They cannot be re-run, so nothing can clear them.
    fileprivate var unnamedFailures: Int {
        max(0, summary.failed + summary.errored - failedParsedTests.count)
    }
}

/// Where the Gradle task is qualified from.
///
/// - `module`: Task is prefixed with the module path, e.g. `:app:testDebugUnitTest`.
/// - `root`: Task runs from the Gradle root without qualification, e.g. `testDebugUnitTest`.
public enum GradleTaskScope: String, Codable, Sendable, CaseIterable {
    case module
    case root
}

/// How devices are provisioned for instrumented or e2e tests.
public enum TestDeviceStrategy: String, Codable, Sendable, CaseIterable {
    /// No device needed (unit tests).
    case none
    /// Use whatever device/emulator is already connected.
    case connected
    /// Boot specific AVDs by name.
    case namedEmulators = "named_emulators"
    /// Use Gradle Managed Devices (task name encodes the device).
    case managed
}

/// Device configuration for test runs requiring a device.
///
/// ## Shipfile.yml Example
/// ```yaml
/// devices:
///   strategy: named_emulators
///   emulators:
///     - Pixel_9_API_35
///   prompt_locally: true
/// ```
public struct TestDeviceConfig: Codable, Sendable {
    /// How devices are provisioned.
    public var strategy: TestDeviceStrategy

    /// AVD names to boot (only for ``TestDeviceStrategy/namedEmulators``).
    public var emulators: [String]?

    /// Gradle managed device group name (only for ``TestDeviceStrategy/managed``).
    public var group: String?

    /// Allow interactive emulator selection when not in CI (only for ``TestDeviceStrategy/namedEmulators``).
    public var promptLocally: Bool?

    enum CodingKeys: String, CodingKey {
        case strategy
        case emulators
        case group
        case promptLocally = "prompt_locally"
    }

    /// The spelling a workflow step's options arrive in, after their snake_case keys were converted.
    private enum StepOptionKeys: String, CodingKey {
        case promptLocally
    }

    /// Decodes the `android.test_devices` block of a Shipfile (snake_case) or a step's `devices` option (converted).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        strategy = try container.decode(TestDeviceStrategy.self, forKey: .strategy)
        emulators = try container.decodeIfPresent([String].self, forKey: .emulators)
        group = try container.decodeIfPresent(String.self, forKey: .group)
        promptLocally =
            try container.decodeIfPresent(Bool.self, forKey: .promptLocally)
            ?? decoder.container(keyedBy: StepOptionKeys.self).decodeIfPresent(Bool.self, forKey: .promptLocally)
    }

    /// Creates a `TestDeviceConfig`.
    public init(
        strategy: TestDeviceStrategy = .none,
        emulators: [String]? = nil,
        group: String? = nil,
        promptLocally: Bool? = nil
    ) {
        self.strategy = strategy
        self.emulators = emulators
        self.group = group
        self.promptLocally = promptLocally
    }
}

/// Runs unit and UI tests.
///
/// - **iOS**: Uses `xcodebuild test`. Supports running against one or more destinations
///   in a single invocation, aggregating pass/fail/skip counts.
/// - **Android**: Uses `./gradlew test` (JVM unit tests) or `connectedAndroidTest`
///   (instrumented on-device tests).
///
/// When multiple destinations are provided (iOS), ShipIt runs a separate `xcodebuild test`
/// pass for each destination, aggregating pass/fail/skip counts across all runs.
///
/// If `destinations` is empty or `nil` and no `destination` fallback is provided (iOS),
/// the action throws `ShipItError.invalidConfiguration` rather than inventing a
/// simulator name that may not exist on the current machine. Use
/// `DestinationDiscovery` to enumerate valid destinations before configuring this action.
///
/// ## Usage
/// ```swift
/// // iOS
/// let result = try await TestAction().run(
///     with: .init(
///         scheme: "MyApp",
///         destinations: ["platform=iOS Simulator,name=iPhone 16 Pro,OS=18.2"],
///         enableCodeCoverage: true
///     ),
///     context: context
/// )
/// print("Passed: \(result.passCount), Failed: \(result.failCount), Skipped: \(result.skipCount)")
///
/// // Android
/// let result = try await TestAction().run(
///     with: .init(kind: .unit, scope: .module, module: "app"),
///     context: androidContext
/// )
/// print("Passed: \(result.passCount), Failed: \(result.failCount)")
/// ```
public struct TestAction: Action {
    public static let name = "test"
    public static let description = "Run unit and UI tests (iOS: xcodebuild test, Android: gradlew test)"

    private let logger = Logger.forType(subsystem: "ShipItSwifty", TestAction.self)
    private let promptForAndroidEmulatorsHandler: @Sendable ([String]) -> [String]
    private let isInteractiveTerminalHandler: @Sendable () -> Bool

    /// Cross-platform infrastructure retry options.
    ///
    /// This is a typealias to `InfrastructureRetryScheduler.Options` which provides
    /// retry configuration shared across all platforms (iOS, Android, Flutter, RN, KMP).
    public typealias InfrastructureRetryOptions = InfrastructureRetryScheduler.Options

    /// Selective failed-test rerun options.
    public struct FailedTestRerunOptions: Codable, Sendable {
        /// Enable selective reruns for failing tests when the runner supports it.
        public var enabled: Bool

        /// Maximum attempts including the initial run. Default: 2.
        public var maxAttempts: Int

        public init(enabled: Bool = false, maxAttempts: Int = 2) {
            self.enabled = enabled
            self.maxAttempts = maxAttempts
        }
    }

    /// Creates a `TestAction`.
    public init() {
        self.promptForAndroidEmulatorsHandler = AndroidDeviceProvisioner.defaultPromptForEmulators
        self.isInteractiveTerminalHandler = AndroidDeviceProvisioner.defaultIsInteractiveTerminal
    }

    init(
        promptForAndroidEmulatorsHandler: @escaping @Sendable ([String]) -> [String],
        isInteractiveTerminalHandler: @escaping @Sendable () -> Bool
    ) {
        self.promptForAndroidEmulatorsHandler = promptForAndroidEmulatorsHandler
        self.isInteractiveTerminalHandler = isInteractiveTerminalHandler
    }

    /// Configuration for the test action.
    public struct Options: Codable, Sendable {
        // MARK: iOS options

        /// Xcode scheme containing the test targets.
        public var scheme: String?

        /// One or more xcodebuild destination strings.
        ///
        /// Each entry is passed as `-destination <value>` to a separate `xcodebuild test`
        /// invocation. Results are aggregated across all destinations.
        ///
        /// Example entries:
        /// - `"platform=iOS Simulator,name=iPhone 16 Pro,OS=18.2"`
        /// - `"platform=iOS,name=My iPhone"`
        ///
        /// When non-nil and non-empty this field takes precedence over `destination`.
        /// Use `DestinationDiscovery` to populate this from available devices rather
        /// than constructing strings by hand.
        public var destinations: [String]?

        /// Single simulator or device destination string.
        ///
        /// Kept for backward compatibility with existing Shipfiles that set a single
        /// destination. When both `destinations` and `destination` are set, `destinations`
        /// wins. When only `destination` is set it is promoted to a one-element
        /// `destinations` list internally.
        ///
        /// Prefer `destinations` for new configuration.
        public var destination: String?

        /// Build configuration. Default: `Debug`.
        public var configuration: String?

        /// Whether to enable code coverage collection. (iOS only)
        /// When `true` and `resultBundlePath` is not set, a default path of
        /// `./build/<scheme>-tests.xcresult` is used automatically.
        public var enableCodeCoverage: Bool?

        /// Path to write the `.xcresult` bundle. Auto-derived when
        /// `enableCodeCoverage` is `true` and this is `nil`. (iOS only)
        ///
        /// If the bundle already exists at this path it is removed before
        /// `xcodebuild test` is invoked, making repeated runs safe without
        /// requiring manual cleanup between runs.
        public var resultBundlePath: String?

        /// Test plan name to run (if multiple plans exist). (iOS only)
        public var testPlan: String?
        public var testPlans: [String]?
        public var testProductsPath: String?
        /// Build once into `testProductsPath` and stop, so separate jobs can run the tests without rebuilding.
        /// Native iOS only; exclusive with `useTestProducts` and `legacyCombinedTest`.
        public var buildForTestingOnly: Bool?
        /// An existing `.xctestproducts` bundle to run with `test-without-building`, skipping the build.
        /// Native iOS only; exclusive with `buildForTestingOnly`, `testProductsPath` and `legacyCombinedTest`.
        public var useTestProducts: String?
        public var legacyCombinedTest: Bool?
        public var serial: Bool?
        public var skipMacroValidation: Bool?
        public var eraseSimulator: Bool?

        /// Restrict the run to specific test targets or test cases. (iOS only)
        /// Each entry maps to a separate `-only-testing` argument.
        /// Example: `["MyAppTests/MyFeatureTests", "MyAppTests/MyFeatureTests/testSomething"]`
        public var onlyTesting: [String]?

        /// Skip specific test targets or test cases. (iOS only)
        /// Each entry maps to a separate `-skip-testing` argument.
        public var skipTesting: [String]?

        /// Automatically retry failing tests once before reporting failure. (iOS only)
        public var retryOnFailure: Bool?

        /// Selectively rerun only the failed tests when the runner supports it.
        public var rerunFailedTests: FailedTestRerunOptions?

        /// Optional path to write a structured JSON test report.
        public var reportPath: String?

        /// Retries the entire iOS test invocation for transient simulator/runner failures.
        public var infrastructureRetry: InfrastructureRetryOptions?

        // MARK: Android options

        /// What category of test to run. Drives device orchestration behavior. (Android only)
        ///
        /// - `unit`: JVM tests — no device needed. Default when `devices` is nil.
        /// - `instrumented`: Requires an emulator or device.
        /// - `e2e`: Reserved for future external-tool tests (Maestro, Detox).
        public var kind: TestKind?

        /// Where to qualify the Gradle task from. (Android only)
        ///
        /// - `module`: Prefix with module path, e.g. `:app:testDebugUnitTest`.
        /// - `root`: Run unqualified from Gradle root.
        public var scope: GradleTaskScope?

        /// Gradle module to test (e.g. `"app"`). Defaults to `config.androidModule`. (Android only)
        public var module: String?

        /// Build variant to test (e.g. `"debug"`, `"release"`). Default: `debug`. (Android only)
        public var buildVariant: String?

        /// Explicit Gradle task name to run (e.g. `"testDebugUnitTest"`). (Android only)
        ///
        /// When set, this overrides the automatic task selection based on `buildVariant`
        /// and `kind`. Useful for running aggregate root-level tasks or
        /// flavor-specific test tasks like `testProdDebugUnitTest`.
        public var task: String?

        /// Device configuration for instrumented test runs. (Android only)
        ///
        /// When `kind` is `.instrumented`, this controls how devices are provisioned.
        /// If nil and kind is `.instrumented`, defaults to `.connected` strategy.
        public var devices: TestDeviceConfig?

        /// Creates `Options` for the test action.
        ///
        /// All parameters are optional; unset values fall back to `ResolvedConfig`.
        public init(
            legacyCombinedTest: Bool? = nil,
            scheme: String? = nil,
            destinations: [String]? = nil,
            destination: String? = nil,
            configuration: String? = nil,
            enableCodeCoverage: Bool? = nil,
            resultBundlePath: String? = nil,
            testPlan: String? = nil,
            testPlans: [String]? = nil,
            testProductsPath: String? = nil,
            buildForTestingOnly: Bool? = nil,
            useTestProducts: String? = nil,
            serial: Bool? = nil,
            skipMacroValidation: Bool? = nil,
            eraseSimulator: Bool? = nil,
            onlyTesting: [String]? = nil,
            skipTesting: [String]? = nil,
            retryOnFailure: Bool? = nil,
            rerunFailedTests: FailedTestRerunOptions? = nil,
            reportPath: String? = nil,
            infrastructureRetry: InfrastructureRetryOptions? = nil,
            kind: TestKind? = nil,
            scope: GradleTaskScope? = nil,
            module: String? = nil,
            buildVariant: String? = nil,
            task: String? = nil,
            devices: TestDeviceConfig? = nil
        ) {
            self.scheme = scheme
            self.destinations = destinations
            self.destination = destination
            self.configuration = configuration
            self.enableCodeCoverage = enableCodeCoverage
            self.resultBundlePath = resultBundlePath
            self.testPlan = testPlan
            self.testPlans = testPlans
            self.testProductsPath = testProductsPath
            self.buildForTestingOnly = buildForTestingOnly
            self.useTestProducts = useTestProducts
            self.legacyCombinedTest = legacyCombinedTest
            self.serial = serial
            self.skipMacroValidation = skipMacroValidation
            self.eraseSimulator = eraseSimulator
            self.onlyTesting = onlyTesting
            self.skipTesting = skipTesting
            self.retryOnFailure = retryOnFailure
            self.rerunFailedTests = rerunFailedTests
            self.reportPath = reportPath
            self.infrastructureRetry = infrastructureRetry
            self.kind = kind
            self.scope = scope
            self.module = module
            self.buildVariant = buildVariant
            self.task = task
            self.devices = devices
        }

        /// Returns the effective list of destination strings to use (iOS).
        ///
        /// Resolution order:
        /// 1. `destinations` when non-nil and non-empty
        /// 2. `[destination]` when `destination` is non-nil (backward compat)
        /// 3. `nil` — caller must treat as "no destinations configured"
        var resolvedDestinations: [String]? {
            if let destinations, !destinations.isEmpty { return destinations }
            if let destination { return [destination] }
            return nil
        }
    }

    /// Result of a test run.
    public struct Result: Codable, Sendable {
        /// Number of tests that passed (summed across all destinations).
        public let passCount: Int

        /// Number of tests that failed (summed across all destinations).
        public let failCount: Int

        /// Number of tests that were skipped (summed across all destinations).
        public let skipCount: Int

        /// Names of tests that passed when they can be extracted from tool output.
        public let passedTests: [String]

        /// Names of tests that failed when they can be extracted from tool output.
        public let failedTests: [String]

        /// Path to the `.xcresult` bundle (present when `resultBundlePath` was set
        /// or auto-derived because `enableCodeCoverage` was `true`). (iOS only)
        public let resultBundlePath: String?

        /// Structured multi-attempt report for this test run.
        public let report: TestRunReport?
        public let outputDirectory: String?

        /// The `.xctestproducts` bundle the tests ran from, or that `buildForTestingOnly` wrote. (native iOS only)
        public let testProductsPath: String?

        /// Whether all executed tests passed (no failures).
        public var succeeded: Bool { failCount == 0 }

        /// Creates a `Result`.
        public init(
            passCount: Int = 0,
            failCount: Int = 0,
            skipCount: Int = 0,
            passedTests: [String] = [],
            failedTests: [String] = [],
            resultBundlePath: String? = nil,
            report: TestRunReport? = nil,
            outputDirectory: String? = nil,
            testProductsPath: String? = nil
        ) {
            self.testProductsPath = testProductsPath
            self.passCount = passCount
            self.failCount = failCount
            self.skipCount = skipCount
            self.passedTests = passedTests
            self.failedTests = failedTests
            self.resultBundlePath = resultBundlePath
            self.report = report
            self.outputDirectory = outputDirectory
        }
    }

    public func run(with options: Options, context suppliedContext: ActionContext) async throws -> Result {
        var context = suppliedContext
        let root = URL(
            fileURLWithPath: (context.evidenceRoot.map { $0 + "/test-runs/" } ?? "build/test-runs/") + context.platform.rawValue + "-"
                + UUID().uuidString)
        context.testEvidence = TestEvidenceRecorder(root: root, redactor: ArgumentRedactor(config: context.config))
        do {
            let result = try await runRecorded(options: options, context: context)
            if let report = result.report, FileManager.default.fileExists(atPath: root.path) {
                saveEvidence("test report", logger: logger) { try writeJSON(report, to: root.appendingPathComponent("report.json")) }
            }
            return Result(
                passCount: result.passCount, failCount: result.failCount, skipCount: result.skipCount,
                passedTests: result.passedTests, failedTests: result.failedTests, resultBundlePath: result.resultBundlePath,
                report: result.report,
                outputDirectory: result.outputDirectory
                    ?? (FileManager.default.fileExists(atPath: root.path) ? root.path : result.report?.source),
                testProductsPath: result.testProductsPath)
        } catch {
            if FileManager.default.fileExists(atPath: root.path) { logger.error("Test evidence: \(root.path)") }
            // The action did not finish, so no final report exists yet. Failing tests are an outcome in their
            // own right; anything else (cancellation, I/O, configuration) means the run is incomplete.
            if let evidence = context.testEvidence {
                var testFailure = false
                if case ShipItError.testFailed = error { testFailure = true }
                do { try await evidence.writeProvisionalReport(executionError: !testFailure) } catch {
                    logger.warning("Could not save provisional test report: \(error)")
                }
            }
            if let path = options.reportPath, let data = try? Data(contentsOf: root.appendingPathComponent("report.json")) {
                let target = URL(fileURLWithPath: path)
                try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: target, options: .atomic)
            }
            throw error
        }
    }

    private func runRecorded(options: Options, context: ActionContext) async throws -> Result {
        let buildSystem: AppFramework =
            context.platform == .ios
            ? context.config.iosBuildSystem
            : context.config.androidBuildSystem
        try Self.validateProductReuse(options: options, platform: context.platform, buildSystem: buildSystem)

        switch (context.platform, buildSystem) {
        case (.ios, .native):
            #if os(macOS)
            return try await runIOS(options: options, context: context)
            #else
            throw ShipItError.invalidConfiguration(reason: "iOS tests require macOS.")
            #endif
        case (.android, .native):
            return try await runAndroid(options: options, context: context)
        case (.ios, .kmp):
            #if os(macOS)
            return try await runKMPiOSTests(options: options, context: context)
            #else
            throw ShipItError.invalidConfiguration(reason: "KMP iOS tests require macOS.")
            #endif
        case (.android, .kmp):
            // KMP Android target is a regular Android Gradle module — reuse the native path.
            return try await runAndroid(options: options, context: context)
        case (_, .flutter):
            return try await runFlutterTests(options: options, context: context)
        case (.ios, .reactNative):
            // Explicit native options (scheme, destinations, or kind) bypass Jest and run
            // xcodebuild test directly — useful for running XCTest alongside Jest in a workflow.
            #if os(macOS)
            if options.scheme != nil || !(options.destinations ?? []).isEmpty || options.kind != nil {
                return try await runIOS(options: options, context: context)
            }
            #endif
            return try await runReactNativeTests(options: options, context: context)
        case (.android, .reactNative):
            // Explicit kind bypasses Jest and runs Gradle unit/instrumented tests directly.
            // For RN projects the gradlew lives in `android/`, not the project root — patch
            // the context so runAndroid finds the right Gradle wrapper.
            if options.kind != nil {
                let rnContext = reactNativeAndroidContext(context: context)
                return try await runAndroid(options: options, context: rnContext)
            }
            return try await runReactNativeTests(options: options, context: context)
        }
    }

    // MARK: - Flutter Tests (flutter test)

    /// Runs `flutter test` for Flutter projects (both iOS and Android platforms).
    private func runFlutterTests(options: Options, context: ActionContext) async throws -> Result {
        // `flutter test` runs in the Dart VM on this machine.
        let destination = TestDestination.host()
        let limit = options.rerunFailedTests?.enabled == true ? max(1, options.rerunFailedTests?.maxAttempts ?? 2) : 1
        var attempts: [TestAttempt] = []
        var initial: ParsedTestRun?
        var remaining: [ParsedTestCase] = []
        var flaky: [ParsedTestCase] = []
        var lastOutput: ShellOutput?
        var unnamedFailures = 0
        for number in 1...limit {
            let names =
                number == 1
                ? []
                : remaining.compactMap { test -> String? in
                    guard case .flutter(let name) = test.rerunSelector else { return nil }
                    return NSRegularExpression.escapedPattern(for: name)
                }
            if number > 1 && names.isEmpty { break }
            let command = Flutter(context: context.shell).test(
                machine: true,
                coverage: options.enableCodeCoverage == true && number == 1,
                name: names.isEmpty ? nil : "^(?:" + names.joined(separator: "|") + ")$")
            let output = try await InfrastructureRetryScheduler.executeIfConfigured(
                options: options.infrastructureRetry,
                classifier: FlutterInfrastructureClassifier(), label: "flutter test"
            ) {
                let output = try await executeRecordedTest(
                    command, context: context, reason: number == 1 ? "initial" : "failed_tests",
                    parse: { output in try await FlutterMachineOutputParser().parse(machineOutput: output.stdout, destination: destination)
                    },
                    sources: {
                        options.enableCodeCoverage == true && number == 1
                            ? [URL(fileURLWithPath: context.config.projectRoot).appendingPathComponent("coverage/lcov.info")] : []
                    })
                if output.exitCode != 0, FlutterInfrastructureClassifier().isRetryable(log: output.stdout + output.stderr) {
                    throw ShipItError.testFailed(exitCode: Int(output.exitCode), failureCount: 0, log: output.stdout + output.stderr)
                }
                return output
            } extractContext: { error in
                if let error = error as? ShipItError, case .testFailed(_, _, let log) = error { return .init(log: log) }
                return nil
            }
            lastOutput = output
            let run: ParsedTestRun
            if let parsed = try? await FlutterMachineOutputParser().parse(machineOutput: output.stdout, destination: destination),
                !parsed.testCases.isEmpty
            {
                run = parsed
            } else {
                let counts = parseFlutterCounts(from: output.stdout)
                run = ParsedTestRun(
                    runner: .flutterTest, framework: .flutter, source: "stdout", destinations: [destination],
                    summary: .init(passed: counts.pass, failed: counts.fail, skipped: counts.skip),
                    testCases: counts.failedTests.map {
                        .init(stableID: $0, name: $0, status: .failed, rerunSelector: .flutter(name: $0), destinationID: destination.id)
                    })
            }
            // An initial run that reported no outcomes is an execution failure, never a passing zero-test run.
            // (A selective rerun that matches nothing keeps the original failures instead.)
            if initial == nil && !run.hasResults {
                let report = TestRunReport(
                    runner: .flutterTest, buildSystem: .flutter, source: context.testEvidence?.root.path ?? "flutter",
                    destinations: [destination], attempts: attempts, summary: .init(errored: 1))
                try writeTestReportIfNeeded(report, to: options.reportPath)
                if let root = context.testEvidence?.root { try writeJSON(report, to: root.appendingPathComponent("report.json")) }
                throw ShipItError.testFailed(
                    exitCode: Int(output.exitCode == 0 ? 1 : output.exitCode), failureCount: 0,
                    log: "Flutter test produced no test results.\n" + output.stdout + output.stderr)
            }
            let failures = run.failures
            unnamedFailures = max(unnamedFailures, run.unnamedFailures)
            attempts.append(
                .init(attemptNumber: number, reason: number == 1 ? "initial" : "failed_tests", summary: run.summary, failedTests: failures))
            if initial == nil {
                initial = run
                remaining = failures
            } else {
                let passedIDs = Set(run.testCases.filter { $0.status == .passed }.map(\.stableID))
                flaky += remaining.filter { passedIDs.contains($0.stableID) }
                remaining = remaining.filter { !passedIDs.contains($0.stableID) }
                for test in failures where !remaining.contains(where: { $0.stableID == test.stableID }) { remaining.append(test) }
            }
            if remaining.isEmpty { break }
        }
        guard let initial else { throw ShipItError.invalidConfiguration(reason: "Flutter produced no results") }
        if unnamedFailures > 0 {
            logger.error("The results count \(unnamedFailures) failure(s) that they do not name")
        }
        let executionError = remaining.isEmpty && unnamedFailures == 0 && lastOutput?.exitCode != 0
        let report = TestRunReport(
            runner: .flutterTest, buildSystem: .flutter, source: context.testEvidence?.root.path ?? "flutter",
            destinations: [destination], attempts: attempts,
            initialFailedTests: initial.testCases.filter { $0.status == .failed || $0.status == .errored },
            flakyTests: flaky, persistentFailedTests: remaining,
            summary: .init(
                passed: initial.summary.passed + flaky.count,
                failed: remaining.filter { $0.status == .failed }.count, skipped: initial.summary.skipped, flaky: flaky.count,
                errored: remaining.filter { $0.status == .errored }.count + unnamedFailures + (executionError ? 1 : 0)),
            testCases: finalTestCases(initial.testCases, remaining: remaining, flaky: flaky, attempts: attempts)
        ).unifyingFlaky()
        try writeTestReportIfNeeded(report, to: options.reportPath)
        if let root = context.testEvidence?.root { try writeJSON(report, to: root.appendingPathComponent("report.json")) }
        if !remaining.isEmpty || unnamedFailures > 0 || executionError {
            throw ShipItError.testFailed(
                exitCode: max(1, Int(lastOutput?.exitCode ?? 1)),
                failureCount: max(1, remaining.count + unnamedFailures),
                log: lastOutput.map { $0.stdout + $0.stderr } ?? "Flutter tests failed")
        }
        let named = legacyNamedResults(from: initial)
        return .init(
            passCount: report.summary.passed, failCount: 0, skipCount: report.summary.skipped, passedTests: named.passedTests,
            failedTests: [], report: report)
    }

    /// Returns a context whose `gradleProjectDir` points to `./android` when the project root
    /// has no `gradlew` at the top level (standard React Native layout).
    private func reactNativeAndroidContext(context: ActionContext) -> ActionContext {
        let root = context.config.projectRoot
        let gradleDir = context.config.gradleProjectDir
        guard gradleDir == root else { return context }
        let androidDir = "\(root)/android"
        guard FileManager.default.fileExists(atPath: "\(androidDir)/gradlew") else { return context }
        return context.withGradleProjectDir(androidDir)
    }

    // MARK: - React Native Tests (package manager run test)

    /// Runs the `test` script from `package.json` using the detected JS package manager.
    ///
    /// The package manager is auto-detected from lockfiles (`pnpm-lock.yaml` → pnpm,
    /// `yarn.lock` → yarn, otherwise npm). Throws a clear error when the `test` script
    /// is not declared in `package.json`.
    private func runReactNativeTests(
        options: Options, context: ActionContext
    ) async throws -> Result {
        let projectRoot = context.config.projectRoot
        logger.info("Running React Native tests via JS package manager")
        let runner = JSScriptRunner(context: context.shell, projectRoot: projectRoot)
        logger.info("Detected package manager: \(runner.resolvedPackageManager.rawValue)")
        // Jest runs in Node on this machine.
        let destination = TestDestination(platform: .js, kind: .host)
        let outputFile = URL(fileURLWithPath: projectRoot).appendingPathComponent(".shipit-jest-results.json")
        let usesJest = runner.scriptUsesJest("test")
        // Selective reruns need Jest's `--testNamePattern`, so a `test` script that is not Jest cannot be rerun.
        let limit = usesJest && options.rerunFailedTests?.enabled == true ? max(1, options.rerunFailedTests?.maxAttempts ?? 2) : 1
        var attempts: [TestAttempt] = []
        var initial: ParsedTestRun?
        var remaining: [ParsedTestCase] = []
        var flaky: [ParsedTestCase] = []
        var lastOutput: ShellOutput?
        var unnamedFailures = 0
        for number in 1...limit {
            var jestOptions: [JestOption] = usesJest ? [.json, .outputFile(outputFile.path)] : []
            if number > 1 {
                let selected = remaining.compactMap { test -> (file: String, name: String)? in
                    guard case .jest(let file?, let fullName) = test.rerunSelector else { return nil }
                    return (file, fullName)
                }
                // Nothing selectable (a failure recovered from console output only): the failures stay as they are.
                guard !selected.isEmpty else { break }
                jestOptions += [
                    .runTestsByPath(Array(Set(selected.map(\.file))).sorted()),
                    .testNamePattern(
                        "^(?:" + selected.map { NSRegularExpression.escapedPattern(for: $0.name) }.joined(separator: "|") + ")$"),
                ]
            }
            let runArguments = jestOptions.flatMap(\.arguments)
            let output = try await InfrastructureRetryScheduler.executeIfConfigured(
                options: options.infrastructureRetry,
                classifier: ReactNativeInfrastructureClassifier(),
                label: "npm test"
            ) {
                // A previous run's results must never be mistaken for this run's if Jest dies before writing its own.
                try? FileManager.default.removeItem(at: outputFile)
                // Failing tests are a result, not a build failure, so a non-zero exit is not thrown here.
                let output = try await runner.run(
                    script: "test", arguments: runArguments, evidence: context.testEvidence,
                    reason: number == 1 ? "initial" : "failed_tests", failOnNonZeroExit: false)
                if output.exitCode != 0, ReactNativeInfrastructureClassifier().isRetryable(log: output.stdout + output.stderr) {
                    throw ShipItError.testFailed(exitCode: Int(output.exitCode), failureCount: 0, log: output.stdout + output.stderr)
                }
                return output
            } extractContext: { error in
                if let shipItError = error as? ShipItError, case .testFailed(_, _, let log) = shipItError { return .init(log: log) }
                return .init(log: error.localizedDescription)
            }
            lastOutput = output

            let run: ParsedTestRun
            if usesJest, FileManager.default.fileExists(atPath: outputFile.path),
                let parsed = try? await JestJSONTestParser(logger: logger).parse(jsonFilePath: outputFile.path, framework: .reactNative),
                parsed.hasResults
            {
                run = parsed
            } else {
                let counts = parseJSTestCounts(from: output.stdout + output.stderr)
                run = ParsedTestRun(
                    runner: .jest, framework: .reactNative, source: "stdout", destinations: [destination],
                    summary: .init(passed: counts.pass, failed: counts.fail, skipped: counts.skip),
                    testCases: counts.failedTests.map {
                        .init(
                            stableID: $0, name: $0, status: .failed, rerunSelector: .unsupported(rawIdentifier: $0), attempts: 1,
                            destinationID: destination.id)
                    })
            }
            // An initial run that reported no outcomes is an execution failure, never a passing zero-test run.
            if initial == nil && !run.hasResults {
                let report = TestRunReport(
                    runner: .jest, buildSystem: .reactNative, source: context.testEvidence?.root.path ?? projectRoot,
                    destinations: [destination], attempts: attempts, summary: .init(errored: 1))
                try writeTestReportIfNeeded(report, to: options.reportPath)
                if let root = context.testEvidence?.root { try writeJSON(report, to: root.appendingPathComponent("report.json")) }
                throw ShipItError.testFailed(
                    exitCode: Int(output.exitCode == 0 ? 1 : output.exitCode), failureCount: 0,
                    log: "Jest produced no test results.\n" + output.stdout + output.stderr)
            }
            let failures = run.failures
            unnamedFailures = max(unnamedFailures, run.unnamedFailures)
            attempts.append(
                .init(
                    attemptNumber: number, reason: number == 1 ? "initial" : "failed_tests", summary: run.summary, failedTests: failures))
            if initial == nil {
                initial = run
                remaining = failures
            } else {
                let passedIDs = Set(run.testCases.filter { $0.status == .passed }.map(\.stableID))
                flaky += remaining.filter { passedIDs.contains($0.stableID) }
                remaining = remaining.filter { !passedIDs.contains($0.stableID) }
                for test in failures where !remaining.contains(where: { $0.stableID == test.stableID }) { remaining.append(test) }
            }
            if remaining.isEmpty { break }
        }
        guard let initial else { throw ShipItError.invalidConfiguration(reason: "Jest produced no results") }
        if unnamedFailures > 0 {
            logger.error("The results count \(unnamedFailures) failure(s) that they do not name")
        }
        let executionError = remaining.isEmpty && unnamedFailures == 0 && lastOutput?.exitCode != 0
        let report = TestRunReport(
            runner: .jest, buildSystem: .reactNative, source: context.testEvidence?.root.path ?? outputFile.path,
            destinations: [destination], attempts: attempts,
            initialFailedTests: initial.testCases.filter { $0.status == .failed || $0.status == .errored },
            flakyTests: flaky, persistentFailedTests: remaining,
            summary: .init(
                passed: initial.summary.passed + flaky.count, failed: remaining.filter { $0.status == .failed }.count,
                skipped: initial.summary.skipped, flaky: flaky.count,
                errored: remaining.filter { $0.status == .errored }.count + unnamedFailures + (executionError ? 1 : 0)),
            testCases: finalTestCases(initial.testCases, remaining: remaining, flaky: flaky, attempts: attempts)
        ).unifyingFlaky()
        try writeTestReportIfNeeded(report, to: options.reportPath)
        if let root = context.testEvidence?.root { try writeJSON(report, to: root.appendingPathComponent("report.json")) }
        logger.info(
            "React Native tests complete — pass: \(report.summary.passed), fail: \(report.summary.failed), skip: \(report.summary.skipped)")
        if !remaining.isEmpty || unnamedFailures > 0 || executionError {
            throw ShipItError.testFailed(
                exitCode: max(1, Int(lastOutput?.exitCode ?? 1)),
                failureCount: max(1, remaining.count + unnamedFailures),
                log: lastOutput.map { $0.stdout + $0.stderr } ?? "React Native tests failed")
        }
        let named = legacyNamedResults(from: initial)
        return Result(
            passCount: report.summary.passed, failCount: 0, skipCount: report.summary.skipped, passedTests: named.passedTests,
            failedTests: [], report: report)
    }

    // MARK: - Flutter / RN parse helpers

    static func parseFlutterTestCountsForTesting(from output: String) -> (pass: Int, fail: Int, skip: Int) {
        let parsed = Self().parseFlutterCounts(from: output)
        return (pass: parsed.pass, fail: parsed.fail, skip: parsed.skip)
    }

    static func parseJSTestCountsForTesting(from output: String) -> (pass: Int, fail: Int, skip: Int) {
        let parsed = Self().parseJSTestCounts(from: output)
        return (pass: parsed.pass, fail: parsed.fail, skip: parsed.skip)
    }

    private func legacyNamedResults(from parsed: ParsedTestRun) -> (passedTests: [String], failedTests: [String]) {
        (
            passedTests: parsed.testCases.filter { $0.status == .passed }.map(\.legacyOutputName),
            failedTests: parsed.testCases.filter { $0.status == .failed || $0.status == .errored }.map(\.legacyOutputName)
        )
    }

    private func parseFlutterCounts(from output: String) -> (pass: Int, fail: Int, skip: Int, passedTests: [String], failedTests: [String])
    {
        // Flutter test output format (one status line per test result, final line is summary):
        //   "00:01 +12: All tests passed!"       → 12 passed
        //   "00:02 +11 -2: Some tests failed."   → 11 passed (cumulative), 2 failed
        var bestPass = 0
        var bestFail = 0
        var bestSkip = 0
        var passedTests: [String] = []
        var failedTests: [String] = []
        for line in output.components(separatedBy: "\n") {
            let tokens = line.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            var lineHasCount = false
            var lineFail = 0
            var lineSkip = 0
            for token in tokens {
                let stripped = token.trimmingCharacters(in: CharacterSet(charactersIn: ":,"))
                if stripped.hasPrefix("+"), let pass = Int(stripped.dropFirst()) {
                    bestPass = pass
                    lineHasCount = true
                } else if stripped.hasPrefix("-"), let fail = Int(stripped.dropFirst()) {
                    lineFail = fail
                    lineHasCount = true
                } else if stripped.hasPrefix("~"), let skip = Int(stripped.dropFirst()) {
                    lineSkip = skip
                    lineHasCount = true
                }
            }
            guard lineHasCount else { continue }
            bestFail = lineFail
            bestSkip = lineSkip

            if let bracketIndex = line.firstIndex(of: ":") {
                let candidate = line[line.index(after: bracketIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty,
                    !candidate.contains("All tests passed"),
                    !candidate.contains("Some tests failed")
                {
                    if lineFail > 0 {
                        failedTests.append(candidate)
                    } else if lineSkip == 0 {
                        passedTests.append(candidate)
                    }
                }
            }
        }
        return (
            pass: bestPass,
            fail: bestFail,
            skip: bestSkip,
            passedTests: passedTests,
            failedTests: failedTests
        )
    }

    private func parseFlutterFailureCount(from output: String) -> Int {
        parseFlutterCounts(from: output).fail
    }

    private func parseJSTestCounts(from output: String) -> (pass: Int, fail: Int, skip: Int, passedTests: [String], failedTests: [String]) {
        // Jest output: "Tests: 1 failed, 2 skipped, 12 passed, 15 total"
        var pass = 0
        var fail = 0
        var skip = 0
        var passedTests: [String] = []
        var failedTests: [String] = []
        for line in output.components(separatedBy: "\n") {
            guard line.contains("Tests:") else { continue }
            let words =
                line
                .components(separatedBy: CharacterSet.whitespacesAndNewlines)
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",")) }
                .filter { !$0.isEmpty }
            for (i, word) in words.enumerated() {
                guard i > 0 else { continue }
                if word == "passed",
                    let n = Int(words[i - 1])
                {
                    pass = n
                }
                if word == "failed",
                    let n = Int(words[i - 1])
                {
                    fail = n
                }
                if word == "skipped" || word == "todo",
                    let n = Int(words[i - 1])
                {
                    skip = n
                }
            }
        }
        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("PASS ") {
                passedTests.append(String(trimmed.dropFirst(5)))
            } else if trimmed.hasPrefix("FAIL ") {
                failedTests.append(String(trimmed.dropFirst(5)))
            }
        }
        return (pass: pass, fail: fail, skip: skip, passedTests: passedTests, failedTests: failedTests)
    }

    // MARK: - KMP iOS Test (gradlew iosSimulatorArm64Test)

    /// Runs Kotlin-side KMP tests for the iOS target.
    ///
    /// Defaults to `iosSimulatorArm64Test`; consumers can override via `options.module`
    /// (interpreted as the Gradle module containing the KMP `iosX64Test`/`iosArm64Test` tasks)
    /// when their shared module lives at a non-default path.
    private func runKMPiOSTests(options: Options, context: ActionContext) async throws -> Result {
        let module = options.module ?? context.config.kmpSharedModule
        let task = GradleTask(context.config.kmpTestTask).qualified(module: module)

        logger.info("Running KMP iOS test task '\(task.name)'")

        return try await InfrastructureRetryScheduler.executeIfConfigured(
            options: options.infrastructureRetry,
            classifier: KMPInfrastructureClassifier(),
            label: task.name
        ) {
            let gradle = context.gradleTestCommand(streaming: false)
                .task(task)

            let output: ShellOutput
            do {
                output = try await executeRecordedTest(
                    gradle, context: context,
                    parse: { output in
                        try await self.parseJUnitReports(projectDir: context.config.gradleProjectDir, task: task.name, buildSystem: .kmp)
                            ?? self.noSourceRun(output, buildSystem: .kmp, task: task.name)
                    }, sources: { junitReportDirectories(projectDir: context.config.gradleProjectDir, task: task.name) },
                    staleResults: { junitReportDirectories(projectDir: context.config.gradleProjectDir, task: task.name) })
            } catch let ShellError.exitFailure(_, shellOutput) {
                let combinedLog = [shellOutput.stdout, shellOutput.stderr]
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
                let failCount = self.parseGradleFailureCount(from: combinedLog)
                self.logger.error("KMP iOS tests failed with \(failCount) failure(s)")
                throw ShipItError.testFailed(
                    exitCode: Int(shellOutput.exitCode),
                    failureCount: failCount,
                    log: combinedLog
                )
            }

            if output.exitCode != 0 {
                let combinedLog = output.stdout + "\n" + output.stderr
                let failCount = self.parseGradleFailureCount(from: combinedLog)
                throw ShipItError.testFailed(
                    exitCode: Int(output.exitCode),
                    failureCount: failCount,
                    log: combinedLog
                )
            }

            if let parsedRun = try await self.parseJUnitReports(
                projectDir: context.config.gradleProjectDir, task: task.name, buildSystem: .kmp)
            {
                let failures = parsedRun.testCases.filter { $0.status == .failed || $0.status == .errored }
                let report = TestRunReport(
                    runner: .gradle, buildSystem: .kmp, source: parsedRun.source, destinations: parsedRun.destinations,
                    attempts: [.init(attemptNumber: 1, reason: "initial", summary: parsedRun.summary, failedTests: failures)],
                    initialFailedTests: failures, persistentFailedTests: failures, summary: parsedRun.summary,
                    testCases: parsedRun.testCases
                ).unifyingFlaky()
                try self.writeTestReportIfNeeded(report, to: options.reportPath)
                let named = self.legacyNamedResults(from: parsedRun)
                let failureCount = parsedRun.summary.failed + parsedRun.summary.errored
                if failureCount > 0 {
                    if let root = context.testEvidence?.root { try writeJSON(report, to: root.appendingPathComponent("report.json")) }
                    try self.failOnReportedFailures(failureCount, names: named.failedTests, step: "Gradle task '\(task.name)'")
                }
                return Result(
                    passCount: parsedRun.summary.passed, failCount: parsedRun.summary.failed + parsedRun.summary.errored,
                    skipCount: parsedRun.summary.skipped, passedTests: named.passedTests, failedTests: named.failedTests, report: report)
            }
            let parsed = self.parseGradleCounts(from: output.stdout)
            let pass = parsed.pass
            let fail = parsed.fail
            let skip = parsed.skip
            // No XML and no console counts means the task reported nothing; Gradle's `NO-SOURCE` is the one
            // legitimate exception because no test source exists for the target.
            guard pass + fail + skip > 0 || self.gradleTaskHadNothingToRun(output.stdout + "\n" + output.stderr, task: task.name) else {
                let report = TestRunReport(
                    runner: .gradle, buildSystem: .kmp, source: context.config.gradleProjectDir, summary: .init(errored: 1))
                try self.writeTestReportIfNeeded(report, to: options.reportPath)
                if let root = context.testEvidence?.root { try writeJSON(report, to: root.appendingPathComponent("report.json")) }
                throw ShipItError.testFailed(
                    exitCode: 1, failureCount: 0,
                    log: "KMP test task '\(task.name)' produced no JUnit XML and no test counts.\n" + output.stdout + output.stderr)
            }
            let snapshot = TestExecutionSnapshot(
                summary: .init(passed: pass, failed: fail, skipped: skip), passedTests: parsed.passedTests,
                failedTests: parsed.failedTests)
            let named = snapshot.failedParsedTests
            if named.count + snapshot.unnamedFailures > 0 {
                let report = TestRunReport(
                    runner: .gradle, buildSystem: .kmp, source: context.config.gradleProjectDir,
                    attempts: [.init(attemptNumber: 1, reason: "initial", summary: snapshot.summary, failedTests: named)],
                    initialFailedTests: named, persistentFailedTests: named,
                    summary: .init(passed: pass, failed: named.count, skipped: skip, errored: snapshot.unnamedFailures))
                try self.writeTestReportIfNeeded(report, to: options.reportPath)
                if let root = context.testEvidence?.root { try writeJSON(report, to: root.appendingPathComponent("report.json")) }
                try self.failOnReportedFailures(
                    named.count + snapshot.unnamedFailures, names: parsed.failedTests, step: "Gradle task '\(task.name)'")
            }
            self.logger.info("KMP iOS tests complete — pass: \(pass), fail: \(fail), skip: \(skip)")
            return Result(
                passCount: pass,
                failCount: fail,
                skipCount: skip,
                passedTests: parsed.passedTests,
                failedTests: parsed.failedTests
            )
        } extractContext: { error in
            if let shipItError = error as? ShipItError,
                case .testFailed(_, _, let log) = shipItError
            {
                return .init(log: log)
            }
            return nil
        }
    }

    /// `buildForTestingOnly` and `useTestProducts` split one native iOS run across jobs, so they cannot be combined with
    /// each other, with the old single-invocation test, or with a platform that has no `.xctestproducts` bundle.
    static func validateProductReuse(options: Options, platform: Platform, buildSystem: AppFramework) throws {
        let buildOnly = options.buildForTestingOnly == true
        let reusing = options.useTestProducts != nil
        guard buildOnly || reusing else { return }
        guard platform == .ios, buildSystem == .native else {
            throw ShipItError.invalidConfiguration(
                reason: "build_for_testing_only and use_test_products are supported for native iOS tests only")
        }
        guard !(buildOnly && reusing) else {
            throw ShipItError.invalidConfiguration(reason: "Use build_for_testing_only or use_test_products, not both")
        }
        guard options.legacyCombinedTest != true else {
            throw ShipItError.invalidConfiguration(
                reason: "build_for_testing_only and use_test_products cannot be combined with legacy_combined_test")
        }
        guard !(reusing && options.testProductsPath != nil) else {
            throw ShipItError.invalidConfiguration(
                reason: "use_test_products names the existing bundle; test_products_path is where a new one is written")
        }
    }

    #if os(macOS)
    // MARK: - iOS Test (xcodebuild test)

    private func runIOS(options: Options, context: ActionContext) async throws -> Result {
        if options.legacyCombinedTest != true { return try await NativeTestExecution(action: self, context: context).run(options: options) }
        let scheme = options.scheme ?? context.config.appScheme
        guard let scheme else {
            throw ShipItError.invalidConfiguration(
                reason: "Test requires a scheme. Set app.scheme in Shipfile.yml or pass --scheme."
            )
        }

        // Resolve destinations — auto-discover if none configured
        let effectiveDestinations: [String]
        if let configured = options.resolvedDestinations, !configured.isEmpty {
            effectiveDestinations = configured
        } else {
            // Attempt auto-discovery of a suitable iPhone simulator
            logger.info("No test destinations configured — auto-discovering available simulators for scheme '\(scheme)'")
            let discovered = try await autoDiscoverDestination(scheme: scheme, context: context)
            effectiveDestinations = [discovered]
        }

        let configuration = options.configuration ?? "Debug"

        // Auto-derive a result bundle path when coverage is requested but no path was given.
        let effectiveResultBundlePath: String?
        if options.enableCodeCoverage == true, options.resultBundlePath == nil {
            effectiveResultBundlePath = "./build/\(scheme)-tests.xcresult"
        } else {
            effectiveResultBundlePath = options.resultBundlePath
        }

        let rerunOptions = options.rerunFailedTests ?? .init()
        let maxAttempts = max(rerunOptions.maxAttempts, 1)
        // xcodebuild exits non-zero (65) when a test fails. Capture that failure from the result
        // bundle so the failed tests can be re-run. Limited to a single destination: with several,
        // the first failing destination stops the loop, so later ones never ran and a passing
        // rerun of just the failed tests would overstate what was verified.
        let canRerunFailedTests =
            rerunOptions.enabled && maxAttempts > 1 && effectiveResultBundlePath != nil && effectiveDestinations.count == 1

        let (initialSnapshot, initialFailure) = try await runCapturingTestFailure(enabled: canRerunFailedTests) {
            try await self.runIOSAttempt(
                scheme: scheme,
                destinations: effectiveDestinations,
                configuration: configuration,
                resultBundlePath: effectiveResultBundlePath,
                options: options,
                context: context,
                overrideOnlyTesting: nil
            )
        } snapshot: { _ in
            await self.iosFailureSnapshot(resultBundlePath: effectiveResultBundlePath, context: context)
        }
        var lastFailure = initialFailure

        var attempts = [
            TestAttempt(
                attemptNumber: 1,
                reason: "initial",
                summary: initialSnapshot.summary,
                failedTests: initialSnapshot.failedParsedTests,
                source: effectiveResultBundlePath
            )
        ]

        var flakyTests: [ParsedTestCase] = []
        var persistentFailedTests = initialSnapshot.failedParsedTests
        var unnamedFailures = initialSnapshot.unnamedFailures

        if canRerunFailedTests {
            for attemptNumber in 2...maxAttempts {
                let selectors = persistentFailedTests.compactMap { test -> String? in
                    guard case .xcodeOnlyTesting(let selector) = test.rerunSelector else { return nil }
                    return selector
                }
                guard !selectors.isEmpty else { break }
                let rerunSnapshot: TestExecutionSnapshot
                (rerunSnapshot, lastFailure) = try await runCapturingTestFailure(enabled: canRerunFailedTests) {
                    try await self.runIOSAttempt(
                        scheme: scheme,
                        destinations: effectiveDestinations,
                        configuration: configuration,
                        resultBundlePath: effectiveResultBundlePath,
                        options: options,
                        context: context,
                        overrideOnlyTesting: selectors
                    )
                } snapshot: { _ in
                    await self.iosFailureSnapshot(resultBundlePath: effectiveResultBundlePath, context: context)
                }
                attempts.append(
                    TestAttempt(
                        attemptNumber: attemptNumber,
                        reason: "failed_tests",
                        summary: rerunSnapshot.summary,
                        failedTests: rerunSnapshot.failedParsedTests,
                        source: effectiveResultBundlePath
                    )
                )

                let reconciled = Self.reconcileRerun(
                    previousFailures: persistentFailedTests, snapshot: rerunSnapshot, failure: lastFailure)
                flakyTests += reconciled.passed
                persistentFailedTests = reconciled.failed
                unnamedFailures = max(unnamedFailures, rerunSnapshot.unnamedFailures)
            }
        }

        let finalPassedTests =
            persistentFailedTests.isEmpty
            ? Array(Set(initialSnapshot.passedTests + flakyTests.map(\.legacyOutputName))).sorted()
            : initialSnapshot.passedTests
        let finalFailedTests = persistentFailedTests.map(\.legacyOutputName)
        let finalPassCount =
            persistentFailedTests.isEmpty
            ? initialSnapshot.summary.passed + flakyTests.count
            : initialSnapshot.summary.passed
        let finalFailCount = persistentFailedTests.count + unnamedFailures

        let report = TestRunReport(
            runner: .xcodebuild,
            buildSystem: context.config.iosBuildSystem,
            source: effectiveResultBundlePath ?? scheme,
            destinations: initialSnapshot.parsedRun?.destinations ?? [],
            attempts: attempts,
            initialFailedTests: initialSnapshot.failedParsedTests,
            flakyTests: flakyTests,
            persistentFailedTests: persistentFailedTests,
            summary: TestSummary(
                passed: finalPassCount,
                failed: persistentFailedTests.filter { $0.status == .failed }.count,
                skipped: initialSnapshot.summary.skipped,
                flaky: flakyTests.count,
                errored: persistentFailedTests.filter { $0.status == .errored }.count + unnamedFailures
            )
        )

        try writeTestReportIfNeeded(report, to: options.reportPath)
        try Self.rethrowPersistentFailure(
            lastFailure ?? (finalFailCount > 0 ? initialFailure : nil), persistentFailureCount: finalFailCount)
        try failOnReportedFailures(finalFailCount, names: finalFailedTests, step: "xcodebuild")

        logger.info("Tests complete — pass: \(finalPassCount), fail: \(finalFailCount), skip: \(initialSnapshot.summary.skipped)")

        return Result(
            passCount: finalPassCount,
            failCount: finalFailCount,
            skipCount: initialSnapshot.summary.skipped,
            passedTests: finalPassedTests,
            failedTests: finalFailedTests,
            resultBundlePath: effectiveResultBundlePath,
            report: report
        )
    }

    private func runIOSAttempt(
        scheme: String,
        destinations: [String],
        configuration: String,
        resultBundlePath: String?,
        options: Options,
        context: ActionContext,
        overrideOnlyTesting: [String]?
    ) async throws -> TestExecutionSnapshot {
        var totalPass = 0
        var totalFail = 0
        var totalSkip = 0
        var passedTests: [String] = []
        var failedTests: [String] = []
        var destinationResultBundlePaths: [String] = []

        for (index, destination) in destinations.enumerated() {
            logger.info("Testing scheme '\(scheme)' on '\(destination)'")
            let destinationResultBundlePath = resultBundlePath.map {
                destinations.count == 1 ? $0 : indexedResultBundlePath(basePath: $0, index: index)
            }

            let singleResult = try await runSingle(
                scheme: scheme,
                destination: destination,
                configuration: configuration,
                resultBundlePath: destinationResultBundlePath,
                options: options,
                context: context,
                overrideOnlyTesting: overrideOnlyTesting
            )
            totalPass += singleResult.pass
            totalFail += singleResult.fail
            totalSkip += singleResult.skip
            passedTests += singleResult.passedTests
            failedTests += singleResult.failedTests
            if let destinationResultBundlePath {
                destinationResultBundlePaths.append(destinationResultBundlePath)
            }
        }

        let parsedRun: ParsedTestRun?
        if let resultBundlePath {
            if destinationResultBundlePaths.count > 1 {
                try await mergeResultBundles(
                    destinationResultBundlePaths,
                    outputPath: resultBundlePath,
                    context: context
                )
            }
            parsedRun = try? await parseResultBundle(resultBundlePath, context: context)
        } else {
            parsedRun = nil
        }

        if let parsedRun {
            let named = legacyNamedResults(from: parsedRun)
            return TestExecutionSnapshot(
                summary: parsedRun.summary,
                passedTests: named.passedTests,
                failedTests: named.failedTests,
                parsedRun: parsedRun
            )
        }

        return TestExecutionSnapshot(
            summary: TestSummary(passed: totalPass, failed: totalFail, skipped: totalSkip),
            passedTests: passedTests,
            failedTests: failedTests,
            parsedRun: nil
        )
    }

    /// Reads the failed tests of a failed `xcodebuild test` run back from its result bundle.
    /// Returns `nil` when there is no bundle or it records no failed tests (e.g. a build error).
    private func iosFailureSnapshot(resultBundlePath: String?, context: ActionContext) async -> TestExecutionSnapshot? {
        guard let resultBundlePath,
            let parsedRun = try? await parseResultBundle(resultBundlePath, context: context),
            parsedRun.summary.failed + parsedRun.summary.errored > 0
        else { return nil }

        let named = legacyNamedResults(from: parsedRun)
        return TestExecutionSnapshot(
            summary: parsedRun.summary,
            passedTests: named.passedTests,
            failedTests: named.failedTests,
            parsedRun: parsedRun
        )
    }

    private func parseResultBundle(_ path: String, context: ActionContext) async throws -> ParsedTestRun {
        try await IOSXCResultTestParser(shell: context.shell, logger: logger).parse(xcresultPath: path)
            .countingDeclaredFailures(inResultBundle: path, shell: context.shell, logger: logger)
    }

    private func indexedResultBundlePath(basePath: String, index: Int) -> String {
        let url = URL(fileURLWithPath: basePath)
        let extensionName = url.pathExtension
        let stem = extensionName.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        let fileName = extensionName.isEmpty ? "\(stem)-\(index + 1)" : "\(stem)-\(index + 1).\(extensionName)"
        return url.deletingLastPathComponent().appendingPathComponent(fileName).path
    }

    private func mergeResultBundles(
        _ inputPaths: [String],
        outputPath: String,
        context: ActionContext
    ) async throws {
        try removeStaleResultBundleIfNeeded(outputPath)
        logger.info("Merging \(inputPaths.count) destination result bundles into '\(outputPath)'")
        do {
            _ = try await XCResultTool(context: context.shell)
                .merge(inputPaths, outputPath: outputPath)
                .run()
            for inputPath in inputPaths {
                try? FileManager.default.removeItem(atPath: inputPath)
            }
            logger.info("Merged destination result bundles into '\(outputPath)'")
        } catch let ShellError.exitFailure(_, output) {
            logger.error("Failed to merge destination result bundles: \(output.stderr)")
            throw ShipItError.testFailed(
                exitCode: Int(output.exitCode),
                failureCount: 0,
                log: "Failed to merge xcresult bundles: \(output.stderr)"
            )
        }
    }

    // MARK: - Single destination run (iOS)

    private func runSingle(
        scheme: String,
        destination: String,
        configuration: String,
        resultBundlePath: String?,
        options: Options,
        context: ActionContext,
        overrideOnlyTesting: [String]?
    ) async throws -> (pass: Int, fail: Int, skip: Int, passedTests: [String], failedTests: [String]) {
        return try await InfrastructureRetryScheduler.executeIfConfigured(
            options: options.infrastructureRetry,
            classifier: IOSInfrastructureClassifier(),
            label: destination
        ) {
            try await self.resetIOSAppInstallationIfNeeded(
                scheme: scheme,
                destination: destination,
                context: context
            )
            try self.removeStaleResultBundleIfNeeded(resultBundlePath)

            let container: XcodeContainer?
            if let workspace = context.config.appWorkspace {
                container = .workspace(workspace)
            } else if let project = context.config.appProject {
                container = .project(project)
            } else {
                container = nil
            }

            var additionalOptions: [XcodeBuildOption] = []
            if options.enableCodeCoverage == true { additionalOptions.append(.enableCodeCoverage(true)) }
            if let testPlan = options.testPlan { additionalOptions.append(.testPlan(testPlan)) }
            for target in overrideOnlyTesting ?? options.onlyTesting ?? [] { additionalOptions.append(.onlyTesting(target)) }
            for target in options.skipTesting ?? [] { additionalOptions.append(.skipTesting(target)) }
            if options.retryOnFailure == true { additionalOptions.append(.retryTestsOnFailure) }

            let xcodeBuild = XcodeBuilder(shell: context.shell, output: context.buildOutput)
                .command(
                    for: XcodeBuildRequest(
                        container: container,
                        scheme: scheme,
                        configuration: configuration,
                        destination: .custom(destination),
                        resultBundlePath: resultBundlePath,
                        additionalOptions: additionalOptions)
                )
                .outputLimit(0)
                .test()

            do {
                let output = try await xcodeBuild.run()

                if output.exitCode != 0 {
                    let combinedLog = output.stdout + output.stderr
                    let failCount = self.parseFailureCount(from: combinedLog)
                    self.logger.error("Tests failed on '\(destination)' with \(failCount) failure(s)")
                    throw ShipItError.testFailed(
                        exitCode: Int(output.exitCode),
                        failureCount: failCount,
                        log: combinedLog
                    )
                }

                let summary = XcodeBuildSummary.parse(output.stdout)
                if let line = summary.resultLine { self.logger.info("\(line)") }
                if summary.warningCount > 0 || summary.errorCount > 0 {
                    self.logger.info("\(summary.warningCount) warning(s), \(summary.errorCount) error(s)")
                }
                let parsed = self.parseCounts(from: output.stdout)
                let pass = parsed.pass
                let skip = parsed.skip
                self.logger.info("'\(destination)' — passed: \(pass), skipped: \(skip)")
                return (
                    pass: pass,
                    fail: 0,
                    skip: skip,
                    passedTests: parsed.passedTests,
                    failedTests: []
                )
            } catch let ShellError.exitFailure(_, shellOutput) {
                let combinedLog = [shellOutput.stdout, shellOutput.stderr]
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")

                let failCount = self.parseFailureCount(from: combinedLog)
                self.logger.error("Tests failed on '\(destination)' with \(failCount) failure(s)")
                throw ShipItError.testFailed(
                    exitCode: Int(shellOutput.exitCode),
                    failureCount: failCount,
                    log: combinedLog
                )
            }
        } extractContext: { error in
            if let shipItError = error as? ShipItError,
                case .testFailed(_, _, let log) = shipItError
            {
                return .init(log: log)
            }
            return nil
        }
    }

    #endif

    // MARK: - Android Test (gradlew test / connectedAndroidTest)

    private func runAndroid(options: Options, context: ActionContext) async throws -> Result {
        let module = options.module ?? context.config.androidModule
        let variant = options.buildVariant ?? context.config.androidBuildVariant
        let kind = options.kind ?? context.config.androidTestKind
        let devices = options.devices ?? context.config.androidTestDevices

        // For connected/emulator instrumented tests, feature modules hold the tests while the
        // app module typically has none. Default to root scope so the root-level
        // connectedAndroidTest task cascades across every module. Managed-device tasks are
        // module-specific by design (the group task is defined per module), so keep the module
        // default there. Users can always override by setting scope explicitly.
        let isUnscopedInstrumented = kind == .instrumented && options.scope == nil
        let isManagedDevice = devices.strategy == .managed
        let defaultScope: GradleTaskScope =
            isUnscopedInstrumented && !isManagedDevice ? .root : context.config.androidScope
        let scope = options.scope ?? defaultScope

        // Choose task: explicit task name, or derive from kind/variant
        let task: GradleTask
        if let customTask = options.task, !customTask.isEmpty {
            task = GradleTask(customTask)
        } else {
            switch kind {
            case .instrumented:
                if devices.strategy == .managed, let group = devices.group, !group.isEmpty {
                    task = .managedDeviceAndroidTest(device: group, variant: variant)
                } else if variant.lowercased() == "release" {
                    task = .connectedAndroidTest
                } else {
                    task = .connectedAndroidTest(variant: variant)
                }
            case .unit, .e2e:
                task = .unitTest(variant: variant)
            }
        }

        // Qualify based on scope
        let scopedTask: GradleTask
        switch scope {
        case .root:
            scopedTask = task
        case .module:
            scopedTask = task.qualified(module: module)
        }

        // Orchestrate devices if needed
        let provisioner = AndroidDeviceProvisioner(
            context: context,
            logger: logger,
            promptForEmulators: promptForAndroidEmulatorsHandler,
            isInteractiveTerminal: isInteractiveTerminalHandler
        )
        let deviceRun = kind == .instrumented ? try await provisioner.prepareRun(devices: devices) : nil

        let runContext: ActionContext = {
            var selected = context
            if kind == .instrumented { selected.androidTestSerials = deviceRun?.serials ?? [] }
            return selected
        }()

        logger.info("Running Android test task '\(scopedTask.name)'")

        let rerunOptions = options.rerunFailedTests ?? .init()
        let maxAttempts = max(rerunOptions.maxAttempts, 1)
        let canRerunFailedTests = kind == .unit && rerunOptions.enabled && maxAttempts > 1

        do {
            if let serials = deviceRun?.serials {
                try await provisioner.resetAppInstallations(packageName: context.config.androidPackageName, serials: serials)
            }
            // Gradle exits non-zero when any test fails. When reruns are enabled, that failure is
            // captured as a snapshot so its failed tests can be retried; infrastructure retries
            // still see the raw error first.
            let (initialSnapshot, initialFailure) = try await runCapturingTestFailure(enabled: true) {
                try await InfrastructureRetryScheduler.executeIfConfigured(
                    options: options.infrastructureRetry,
                    classifier: AndroidInfrastructureClassifier(),
                    label: scopedTask.name
                ) {
                    try await self.runAndroidAttempt(
                        scopedTask: scopedTask,
                        baseTask: scopedTask,
                        kind: kind,
                        context: runContext,
                        testFilters: nil,
                        deviceSerials: deviceRun?.serials
                    )
                } extractContext: { error in
                    if let shipItError = error as? ShipItError,
                        case .testFailed(_, _, let log) = shipItError
                    {
                        return .init(log: log)
                    }
                    return nil
                }
            } snapshot: { error in
                await self.androidFailureSnapshot(from: error, context: runContext, task: scopedTask)
            }
            var lastFailure = initialFailure
            var attempts = [
                TestAttempt(
                    attemptNumber: 1,
                    reason: "initial",
                    summary: initialSnapshot.summary,
                    failedTests: initialSnapshot.failedParsedTests,
                    source: task.name
                )
            ]

            var flakyTests: [ParsedTestCase] = []
            var persistentFailedTests = initialSnapshot.failedParsedTests
            var finalSnapshot = initialSnapshot

            if canRerunFailedTests {
                for attemptNumber in 2...maxAttempts {
                    let rerunFilters = Self.gradleRerunFilters(for: persistentFailedTests)
                    guard !rerunFilters.isEmpty else { break }
                    logger.info("Re-running \(rerunFilters.count) failed Android test(s)")
                    let rerunSnapshot: TestExecutionSnapshot
                    (rerunSnapshot, lastFailure) = try await runCapturingTestFailure(enabled: true) {
                        try await self.runAndroidAttempt(
                            scopedTask: scopedTask,
                            baseTask: scopedTask,
                            kind: kind,
                            context: runContext,
                            testFilters: rerunFilters
                        )
                    } snapshot: { error in
                        await self.androidFailureSnapshot(from: error, context: runContext, task: scopedTask)
                    }
                    finalSnapshot = rerunSnapshot
                    attempts.append(
                        TestAttempt(
                            attemptNumber: attemptNumber,
                            reason: "failed_tests",
                            summary: rerunSnapshot.summary,
                            failedTests: rerunSnapshot.failedParsedTests,
                            source: task.name
                        )
                    )

                    let reconciled = Self.reconcileRerun(
                        previousFailures: persistentFailedTests, snapshot: rerunSnapshot, failure: lastFailure)
                    flakyTests += reconciled.passed
                    persistentFailedTests = reconciled.failed
                }
            }

            let finalPassedTests =
                persistentFailedTests.isEmpty
                ? Array(Set(initialSnapshot.passedTests + flakyTests.map(\.legacyOutputName))).sorted()
                : initialSnapshot.passedTests
            let finalFailedTests = persistentFailedTests.map(\.legacyOutputName)
            let finalPassCount =
                persistentFailedTests.isEmpty
                ? initialSnapshot.summary.passed + flakyTests.count
                : initialSnapshot.summary.passed
            let unnamedFailures = max(initialSnapshot.unnamedFailures, finalSnapshot.unnamedFailures)
            let finalFailCount = persistentFailedTests.count + unnamedFailures
            let report = TestRunReport(
                runner: .gradle,
                buildSystem: context.config.androidBuildSystem,
                source: task.name,
                destinations: initialSnapshot.parsedRun?.destinations ?? [],
                attempts: attempts,
                initialFailedTests: initialSnapshot.failedParsedTests,
                flakyTests: flakyTests,
                persistentFailedTests: persistentFailedTests,
                summary: TestSummary(
                    passed: finalPassCount,
                    failed: persistentFailedTests.filter { $0.status == .failed }.count,
                    skipped: finalSnapshot.summary.skipped,
                    flaky: flakyTests.count,
                    errored: persistentFailedTests.filter { $0.status == .errored }.count + unnamedFailures
                ),
                testCases: initialSnapshot.parsedRun.map {
                    finalTestCases($0.testCases, remaining: persistentFailedTests, flaky: flakyTests, attempts: attempts)
                }
            ).unifyingFlaky()

            try writeTestReportIfNeeded(report, to: options.reportPath)
            if let root = context.testEvidence?.root { try writeJSON(report, to: root.appendingPathComponent("report.json")) }

            try Self.rethrowPersistentFailure(
                lastFailure ?? (finalFailCount > 0 ? initialFailure : nil), persistentFailureCount: finalFailCount)
            try failOnReportedFailures(finalFailCount, names: finalFailedTests, step: "Gradle task '\(scopedTask.name)'")

            if let deviceRun { await provisioner.teardown(deviceRun) }
            return Result(
                passCount: finalPassCount,
                failCount: finalFailCount,
                skipCount: finalSnapshot.summary.skipped,
                passedTests: finalPassedTests,
                failedTests: finalFailedTests,
                report: report
            )
        } catch {
            if let deviceRun { await provisioner.teardown(deviceRun) }
            throw error
        }
    }

    private func runAndroidAttempt(
        scopedTask: GradleTask,
        baseTask: GradleTask,
        kind: TestKind,
        context: ActionContext,
        testFilters: [String]?,
        deviceSerials: [String]? = nil
    ) async throws -> TestExecutionSnapshot {
        // `--tests` is a task option: it must follow the task name, not precede it as a global flag.
        let filteredTask = kind == .unit ? scopedTask.filteringTests(testFilters ?? []) : scopedTask
        var gradle = context.gradleTestCommand(streaming: true).task(filteredTask)
        if let deviceSerials { gradle = gradle.env(["ANDROID_SERIAL": deviceSerials.joined(separator: ",")]) }
        // Complete independent modules before collecting failures for a root-scoped rerun.
        if kind == .unit && !scopedTask.name.contains(":") { gradle = gradle.flag(.continueAfterFailure) }

        let output: ShellOutput
        do {
            output = try await executeRecordedTest(
                gradle, context: context, reason: testFilters == nil ? "initial" : "failed_tests",
                parse: { output in
                    try await self.parseJUnitReports(projectDir: context.config.gradleProjectDir, task: baseTask.name)
                        ?? self.noSourceRun(output, buildSystem: context.config.androidBuildSystem, task: baseTask.name)
                }, sources: { junitReportDirectories(projectDir: context.config.gradleProjectDir, task: baseTask.name) },
                staleResults: { junitReportDirectories(projectDir: context.config.gradleProjectDir, task: baseTask.name) })
        } catch let ShellError.exitFailure(_, shellOutput) {
            let combinedLog = [shellOutput.stdout, shellOutput.stderr]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            let failCount = self.parseGradleFailureCount(from: combinedLog)
            self.logger.error("Android tests failed with \(failCount) failure(s)")
            throw ShipItError.testFailed(
                exitCode: Int(shellOutput.exitCode),
                failureCount: failCount,
                log: combinedLog
            )
        }

        if output.exitCode != 0 {
            if kind == .instrumented, let recorder = context.testEvidence {
                await captureAndroidFailure(context: context, directory: await recorder.latestDirectory())
            }
            let combinedLog = output.stdout + "\n" + output.stderr
            let failCount = self.parseGradleFailureCount(from: combinedLog)
            throw ShipItError.testFailed(
                exitCode: Int(output.exitCode),
                failureCount: failCount,
                log: combinedLog
            )
        }

        let parsed = self.parseGradleCounts(from: output.stdout + "\n" + output.stderr)
        // Output already streamed live via the build output policy — no debug re-dump.

        do {
            if let run = try await parseJUnitReports(projectDir: context.config.gradleProjectDir, task: baseTask.name) {
                let named = legacyNamedResults(from: run)
                return TestExecutionSnapshot(
                    summary: run.summary, passedTests: named.passedTests,
                    failedTests: named.failedTests, parsedRun: run)
            }
        }

        // Same policy as Flutter and KMP: exiting 0 without any result is an execution failure, unless Gradle
        // said this task had nothing to run. (Gradle prints test counts only for failures, so the XML above is
        // the real signal.)
        guard
            parsed.pass + parsed.fail + parsed.skip > 0
                || gradleTaskHadNothingToRun(output.stdout + "\n" + output.stderr, task: baseTask.name)
        else {
            throw ShipItError.testFailed(
                exitCode: 1, failureCount: 0,
                log: "Gradle task '\(baseTask.name)' exited 0 but produced no JUnit XML and no test counts.\n" + output.stdout
                    + output.stderr)
        }
        return TestExecutionSnapshot(
            summary: TestSummary(passed: parsed.pass, failed: parsed.fail, skipped: parsed.skip),
            passedTests: parsed.passedTests,
            failedTests: parsed.failedTests,
            parsedRun: nil
        )
    }

    // MARK: - Failed-test rerun support

    /// Runs one test attempt, capturing a test failure as a snapshot instead of throwing it.
    ///
    /// Test runners (`gradlew`, `xcodebuild`) exit non-zero whenever a test fails, which surfaces as
    /// `ShipItError.testFailed`. To re-run only the failed tests, that failure has to be turned back
    /// into a snapshot naming them. When `enabled` is false, or `snapshot` cannot name any failed
    /// test (e.g. a compilation error), the original error is re-thrown unchanged.
    ///
    /// - Returns: The attempt's snapshot and, when a failure was captured, the error to re-throw
    ///   if the failures persist (see ``rethrowPersistentFailure(_:persistentFailureCount:)``).
    private func runCapturingTestFailure(
        enabled: Bool,
        attempt: () async throws -> TestExecutionSnapshot,
        snapshot: (ShipItError) async -> TestExecutionSnapshot?
    ) async throws -> (TestExecutionSnapshot, ShipItError?) {
        do {
            return (try await attempt(), nil)
        } catch let error as ShipItError where enabled {
            guard let captured = await snapshot(error), !captured.failedParsedTests.isEmpty else { throw error }
            return (captured, error)
        }
    }

    /// A missing failure is not proof of a pass when the rerun failed or skipped tests.
    /// Keep unresolved original failures and all newly reported failures.
    private static func reconcileRerun(
        previousFailures: [ParsedTestCase], snapshot: TestExecutionSnapshot, failure: ShipItError?
    ) -> (passed: [ParsedTestCase], failed: [ParsedTestCase]) {
        let latestFailures = snapshot.failedParsedTests
        let failedIDs = Set(latestFailures.map(\.stableID))
        let passedIDs = Set(snapshot.parsedRun?.testCases.filter { $0.status == .passed }.map(\.stableID) ?? [])
        let successfulUnskippedRun =
            failure == nil && snapshot.parsedRun == nil
            && snapshot.summary.failed == 0 && snapshot.summary.skipped == 0
            && snapshot.summary.passed >= previousFailures.count
        let passed = previousFailures.filter {
            !failedIDs.contains($0.stableID) && (passedIDs.contains($0.stableID) || successfulUnskippedRun)
        }
        let resolvedIDs = Set(passed.map(\.stableID))
        let unresolved = previousFailures.filter { !resolvedIDs.contains($0.stableID) && !failedIDs.contains($0.stableID) }
        return (passed, unresolved + latestFailures)
    }

    /// Re-throws a captured test failure when tests still fail after the rerun, preserving the
    /// runner's original non-zero exit semantics so workflows stop exactly as they would without
    /// reruns. `failureCount` is updated to the persistent failures.
    private static func rethrowPersistentFailure(_ failure: ShipItError?, persistentFailureCount: Int) throws {
        guard let failure else { return }
        if case .testFailed(let exitCode, _, let log) = failure {
            throw ShipItError.testFailed(exitCode: exitCode, failureCount: max(persistentFailureCount, 1), log: log)
        }
        throw failure
    }

    /// Fails a test step whose results hold failures although the tool exited 0, as Gradle does when the build sets
    /// `ignoreFailures` on the test task. Call it after the report is written.
    ///
    /// - Parameter step: What ran, as it starts a sentence.
    private func failOnReportedFailures(_ count: Int, names: [String], step: String) throws {
        guard count > 0 else { return }
        logger.error("\(step) exited 0, but its results hold \(count) failure(s)")
        throw ShipItError.testFailed(
            exitCode: 1, failureCount: count,
            log: (["\(step) exited 0, but its test results hold \(count) failure(s)."] + names).joined(separator: "\n"))
    }

    /// Converts a failed Gradle test invocation into a snapshot of its failed tests so they can be
    /// re-run. Prefers the JUnit XML reports (fully-qualified names) and falls back to parsing the
    /// console log. Returns `nil` when the failure is not a test failure or names no failed tests
    /// (e.g. a compilation error), in which case the caller re-throws the original error.
    private func androidFailureSnapshot(
        from error: ShipItError,
        context: ActionContext,
        task: GradleTask
    ) async -> TestExecutionSnapshot? {
        guard case .testFailed(_, _, let log) = error else { return nil }

        if let parsed = try? await parseJUnitReports(projectDir: context.config.gradleProjectDir, task: task.name),
            parsed.summary.failed + parsed.summary.errored > 0
        {
            let named = legacyNamedResults(from: parsed)
            return TestExecutionSnapshot(
                summary: TestSummary(
                    passed: parsed.summary.passed,
                    failed: parsed.summary.failed + parsed.summary.errored,
                    skipped: parsed.summary.skipped
                ),
                passedTests: named.passedTests,
                failedTests: named.failedTests,
                parsedRun: parsed
            )
        }

        let parsed = parseGradleCounts(from: log)
        guard !parsed.failedTests.isEmpty else { return nil }
        return TestExecutionSnapshot(
            summary: TestSummary(
                passed: parsed.pass,
                failed: max(parsed.fail, parsed.failedTests.count),
                skipped: parsed.skip
            ),
            passedTests: parsed.passedTests,
            failedTests: parsed.failedTests
        )
    }

    /// Gradle `--tests` filters for the failed tests in `snapshot`.
    ///
    /// JUnit-derived selectors are already `package.Class.method`; console-derived names use
    /// Gradle's `Class > method FAILED` shape, which is normalized to `Class.method`. JUnit 5's
    /// trailing `()` is dropped because Gradle filters match on the bare method name.
    private static func gradleRerunFilters(for failures: [ParsedTestCase]) -> [String] {
        let raw = failures.compactMap { test -> String? in
            switch test.rerunSelector {
            case .gradleTestFilter(let selector): return selector
            case .unsupported(let identifier): return identifier
            default: return nil
            }
        }

        var seen = Set<String>()
        return raw.compactMap { name in
            var filter = name.replacingOccurrences(of: " > ", with: ".")
                .trimmingCharacters(in: .whitespaces)
            if filter.hasSuffix("()") { filter = String(filter.dropLast(2)) }
            guard !filter.isEmpty, seen.insert(filter).inserted else { return nil }
            return filter
        }
    }

    #if os(macOS)
    func resetIOSAppInstallationIfNeeded(
        scheme: String,
        destination: String,
        context: ActionContext
    ) async throws {
        guard let bundleID = context.config.bundleID, !bundleID.isEmpty else { return }
        guard
            let simulatorUDID = try await resolveSimulatorUDID(
                scheme: scheme,
                destination: destination,
                context: context
            )
        else { return }

        logger.info("Uninstalling existing iOS app '\(bundleID)' from simulator '\(simulatorUDID)' before test run")
        do {
            _ = try await Simctl(context: context.shell)
                .uninstall(device: simulatorUDID, bundleID: bundleID)
                .run()
        } catch let ShellError.exitFailure(_, shellOutput) {
            let combinedLog = [shellOutput.stdout, shellOutput.stderr]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            logger.debug("iOS uninstall skipped for simulator '\(simulatorUDID)': \(combinedLog)")
        } catch {
            logger.debug("iOS uninstall skipped for simulator '\(simulatorUDID)': \(error.localizedDescription)")
        }
    }

    /// The identifier of the simulator `destination` names, or `nil` when it names no concrete simulator.
    ///
    /// A value that carries `id=` is used as is. Otherwise the scheme's destinations are listed and the value
    /// must match exactly one simulator; see ``XcodeDestinationSelection/simulatorUDID(for:in:)``.
    func resolveSimulatorUDID(
        scheme: String,
        destination: String,
        context: ActionContext
    ) async throws -> String? {
        let requested = XcodeDestinationSelection.components(of: destination)
        guard let platform = requested["platform"], XcodeBuildDestinationPlatform(platform).isSimulator else { return nil }
        if let id = requested["id"] { return id }

        let destinations = try await discoverDestinations(scheme: scheme, includeGeneric: false, context: context)
        let udid = try XcodeDestinationSelection.simulatorUDID(for: destination, in: destinations)
        if let udid {
            logger.debug("Resolved simulator destination to a device", metadata: ["scheme": "\(scheme)", "udid": "\(udid)"])
        } else {
            logger.debug("No listed simulator matches the destination", metadata: ["scheme": "\(scheme)"])
        }
        return udid
    }

    /// Lists the scheme's destinations with mobile-kits' `DestinationDiscovery`, mapping its failures to
    /// ``ShipItError`` so the CLI reports them with an exit code and suggestions.
    func discoverDestinations(
        scheme: String,
        includeGeneric: Bool,
        context: ActionContext
    ) async throws -> [XcodeBuildDestination] {
        logger.debug("Listing destinations", metadata: ["scheme": "\(scheme)"])
        do {
            let destinations = try await DestinationDiscovery(shell: context.shell).availableDestinations(
                scheme: scheme,
                workspace: context.config.appWorkspace,
                project: context.config.appProject,
                includeGeneric: includeGeneric
            )
            logger.debug("Listed destinations", metadata: ["scheme": "\(scheme)", "count": "\(destinations.count)"])
            return destinations
        } catch {
            logger.error(
                "Listing destinations failed",
                metadata: ["feature": "test", "action": "discover-destinations", "scheme": "\(scheme)", "error": "\(error)"]
            )
            throw XcodeDestinationSelection.discoveryError(error, scheme: scheme)
        }
    }
    #endif

    // MARK: - Private Helpers

    #if os(macOS)
    /// Parses `(pass, skip)` from xcodebuild summary output.
    ///
    /// xcodebuild prints a summary line like:
    /// ```
    /// Executed 12 tests, with 2 failures (0 unexpected) in 1.234 (1.567) seconds
    /// ```
    /// or, when tests are skipped:
    /// ```
    /// Executed 12 tests, with 2 skipped and 0 failures (0 unexpected) in 1.234 (1.567) seconds
    /// ```
    private func parseCounts(from output: String) -> (pass: Int, skip: Int, passedTests: [String]) {
        let passedTests = output.components(separatedBy: "\n").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("Test Case '-[") || trimmed.hasPrefix("Test Case '") else { return nil }
            guard trimmed.contains(" passed") else { return nil }
            let withoutPrefix = trimmed.replacingOccurrences(of: "Test Case '", with: "")
            guard let raw = withoutPrefix.components(separatedBy: "' ").first else { return nil }
            return ParsedTestCase.formatXCTestName(raw)
        }
        for line in output.components(separatedBy: "\n") {
            guard line.contains("Executed") else { continue }

            let words = line.components(separatedBy: " ")
            guard let executedIdx = words.firstIndex(of: "Executed"),
                words.indices.contains(executedIdx + 1),
                let total = Int(words[executedIdx + 1])
            else { continue }

            // "X skipped" appears before "Y failures" in the summary
            var skipped = 0
            if let skippedIdx = words.firstIndex(of: "skipped"),
                skippedIdx > 0,
                let s = Int(words[skippedIdx - 1])
            {
                skipped = s
            }

            return (pass: total - skipped, skip: skipped, passedTests: passedTests)
        }
        return (pass: 0, skip: 0, passedTests: passedTests)
    }

    /// Parses failure count from xcodebuild failure summary output.
    ///
    /// Handles both the bulk summary form:
    /// ```
    /// ** TEST FAILED ** (3 failures)
    /// ```
    /// and per-test failure lines (parallelized output):
    /// ```
    /// MyTests.testFoo: FAILED
    /// ```
    private func parseFailureCount(from output: String) -> Int {
        let lines = output.components(separatedBy: "\n")

        // First try the bulk summary "(N failures)" or "(1 failure)"
        for line in lines {
            guard line.contains("TEST FAILED") else { continue }

            let words = line.components(separatedBy: " ")
            for (i, word) in words.enumerated() {
                if (word == "failures)" || word == "failure)") && i > 0 {
                    let raw = words[i - 1].trimmingCharacters(in: .init(charactersIn: "("))
                    if let count = Int(raw) { return count }
                }
            }
            // Summary line found but count not parseable — treat as 1
            return 1
        }

        // Fallback: count individual "FAILED" lines (parallel test output)
        let perTestFailures = lines.filter {
            $0.hasSuffix(": FAILED") || $0.hasSuffix("FAILED)")
        }.count
        return perTestFailures > 0 ? perTestFailures : 0
    }

    private func removeStaleResultBundleIfNeeded(_ resultBundlePath: String?) throws {
        guard let bundlePath = resultBundlePath else { return }

        let fm = FileManager.default
        guard fm.fileExists(atPath: bundlePath) else { return }

        logger.info("Removing stale result bundle at '\(bundlePath)'")
        do {
            try fm.removeItem(atPath: bundlePath)
        } catch {
            logger.error("Failed to remove stale result bundle at '\(bundlePath)': \(error)")
            throw ShipItError.invalidConfiguration(
                reason: "Could not remove existing result bundle at '\(bundlePath)': \(error.localizedDescription)"
            )
        }
    }

    #endif

    /// Parses Gradle test output for pass/fail/skip counts.
    ///
    /// Gradle prints a summary like:
    /// ```
    /// 12 tests completed, 2 failed, 1 skipped
    /// ```
    func parseGradleCounts(from output: String) -> (pass: Int, fail: Int, skip: Int, passedTests: [String], failedTests: [String]) {
        // Gradle may print one summary per module and omit zero-valued failure/skip fields.
        let pattern = #"(\d+)\s+tests?\s+completed(?:,\s*(\d+)\s+failed)?(?:,\s*(\d+)\s+skipped)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return (0, 0, 0, [], [])
        }
        var passed = 0
        var failed = 0
        var skipped = 0
        for match in regex.matches(in: output, range: NSRange(output.startIndex..., in: output)) {
            func number(_ index: Int) -> Int {
                guard let range = Range(match.range(at: index), in: output) else { return 0 }
                return Int(output[range]) ?? 0
            }
            let total = number(1)
            let failures = number(2)
            let skips = number(3)
            passed += max(0, total - failures - skips)
            failed += failures
            skipped += skips
        }
        let named = parseGradleNamedTests(from: output)
        return (passed, failed, skipped, named.passedTests, named.failedTests)
    }

    /// Uses the same summary grammar as the report, including a terminal `failed` field.
    private func parseGradleFailureCount(from output: String) -> Int {
        parseGradleCounts(from: output).fail
    }

    // MARK: - JUnit XML Report Parsing

    /// Aggregates test counts from JUnit XML reports written by Gradle.
    ///
    /// Gradle writes one XML file per test class to:
    /// `<module>/build/test-results/<taskName>/TEST-*.xml`
    ///
    /// Each file has a `<testsuite>` root with attributes:
    /// `tests`, `failures`, `errors`, `skipped`.
    ///
    /// - Parameters:
    ///   - projectDir: The Gradle project root directory.
    ///   - task: The Gradle task name (e.g. `"testDebugUnitTest"`) used to locate report directories.
    /// - Returns: Aggregated (pass, fail, skip) counts across all XML reports.
    func aggregateJUnitXMLResults(
        projectDir: String, task: String
    ) async throws -> (pass: Int, fail: Int, skip: Int, passedTests: [String], failedTests: [String]) {
        guard let parsed = try await parseJUnitReports(projectDir: projectDir, task: task) else {
            return (pass: 0, fail: 0, skip: 0, passedTests: [], failedTests: [])
        }
        let named = legacyNamedResults(from: parsed)
        return (
            parsed.summary.passed, parsed.summary.failed + parsed.summary.errored, parsed.summary.skipped,
            named.passedTests, named.failedTests
        )
    }

    /// Reads the Gradle JUnit XML for `task` (MobileTesting's `GradleTestResults`): qualified tasks read
    /// only their module; root tasks collect every exact task directory. Identities are relative to `projectDir`, matching what
    /// `ResultInspection` produces offline for the same files, so live and saved runs agree on every test ID.
    func parseJUnitReports(
        projectDir: String, task: String, buildSystem: AppFramework? = nil, runner: TestRunner = .gradle
    ) async throws -> ParsedTestRun? {
        try await GradleTestResults.read(projectDirectory: projectDir, task: task, framework: buildSystem, runner: runner)
    }

    /// `true` when Gradle reported `NO-SOURCE` or `SKIPPED` for exactly this test task: it had nothing to run,
    /// which is a legitimate empty run. Other tasks reporting `NO-SOURCE` (common for aidl, renderscript and
    /// the like) say nothing about whether the tests ran.
    func gradleTaskHadNothingToRun(_ log: String, task: String) -> Bool {
        GradleTestResults.taskHadNothingToRun(log, task: task)
    }

    /// An explicit empty run for a task Gradle reported as having nothing to run, so it is recorded as such
    /// rather than as missing results.
    func noSourceRun(_ output: ShellOutput, buildSystem: AppFramework?, task: String) -> ParsedTestRun? {
        guard output.exitCode == 0, gradleTaskHadNothingToRun(output.stdout + "\n" + output.stderr, task: task) else { return nil }
        return ParsedTestRun(
            runner: .gradle, framework: buildSystem, source: "gradle", summary: .init(),
            diagnostics: [.init(severity: .info, message: "Gradle reported NO-SOURCE/SKIPPED: the test task had no tests to run")])
    }

    private func parseGradleNamedTests(from output: String) -> (passedTests: [String], failedTests: [String]) {
        var passedTests: [String] = []
        var failedTests: [String] = []

        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            // `> Task :compileTestJava FAILED` is a build step failing before any test ran, not a failed test.
            guard !trimmed.hasPrefix("> Task "), !trimmed.hasPrefix("BUILD ") else { continue }

            if trimmed.hasSuffix(" FAILED") {
                failedTests.append(String(trimmed.dropLast(" FAILED".count)))
                continue
            }

            if trimmed.hasSuffix(" PASSED") {
                passedTests.append(String(trimmed.dropLast(" PASSED".count)))
            }
        }

        return (passedTests: passedTests, failedTests: failedTests)
    }

    private func writeTestReportIfNeeded(_ report: TestRunReport, to path: String?) throws {
        guard let path else { return }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        try data.write(to: url)
    }

    // MARK: - Automatic Destination Discovery

    #if os(macOS)
    /// Auto-discovers a suitable iPhone simulator destination for test runs.
    ///
    /// Lists the scheme's destinations with mobile-kits' `DestinationDiscovery` and ranks the concrete iPhone
    /// simulators with ``XcodeDestinationSelection/rankedIPhoneSimulators(in:)``: highest OS version first, then
    /// Pro models, then name. Rows that list one simulator more than once (one per architecture) count once,
    /// and the result is always `platform=iOS Simulator,id=<udid>`, which names exactly one simulator. Among
    /// the ranked simulators, the first that is shut down and not claimed by another tool wins.
    ///
    /// - Parameters:
    ///   - scheme: The Xcode scheme to query destinations for.
    ///   - context: Action context providing shell and config.
    ///   - retryDelay: Wait before the first re-query when only simulator placeholders are listed; doubles each time.
    /// - Returns: A destination string suitable for `-destination`.
    /// - Throws: `ShipItError.invalidConfiguration` when no suitable simulator is found or listing destinations
    ///   fails; `ShipItError.missingTool` when `xcodebuild` is not installed.
    func autoDiscoverDestination(
        scheme: String, context: ActionContext, retryDelay: Duration = .seconds(2)
    ) async throws -> String {
        let maxAttempts = 3
        var allDestinations: [XcodeBuildDestination] = []
        var iPhoneSimulators: [DiscoveredSimulator] = []
        var delay = retryDelay
        // On a machine whose CoreSimulator has not loaded its devices yet (a fresh CI runner, observed on
        // macos-26), `-showdestinations` lists only the "Any iOS Simulator Device" placeholder. Listing the devices
        // loads them, so ask again before concluding there is no simulator. A list with real simulators but no
        // iPhone is final.
        for attempt in 1...maxAttempts {
            allDestinations = try await discoverDestinations(scheme: scheme, includeGeneric: true, context: context)
            iPhoneSimulators = XcodeDestinationSelection.rankedIPhoneSimulators(in: allDestinations)
            let onlyPlaceholders = XcodeDestinationSelection.listsOnlySimulatorPlaceholders(allDestinations)
            if !iPhoneSimulators.isEmpty || !onlyPlaceholders || attempt == maxAttempts { break }
            logger.warning(
                "No iPhone simulator listed for scheme '\(scheme)' (attempt \(attempt) of \(maxAttempts), \(allDestinations.count) destination(s)); loading simulators and asking again"
            )
            _ = try? await Simctl(context: context.shell).list(.devices, json: true).run()
            try await Task.sleep(for: delay)
            delay *= 2
        }

        guard let best = iPhoneSimulators.first else {
            // Build a helpful error message listing what we found
            let found = allDestinations.map { "\($0.platform.rawValue): \($0.name)" }.joined(separator: "\n  - ")
            let foundSummary =
                allDestinations.isEmpty
                ? "No destinations were found."
                : "Found \(allDestinations.count) destination(s), but none are iPhone simulators:\n  - \(found)"
            throw ShipItError.invalidConfiguration(
                reason: """
                    Could not auto-discover a suitable iPhone simulator for scheme '\(scheme)'. \
                    \(foundSummary)

                    To fix this:
                      1. Install an iOS Simulator runtime: Xcode > Settings > Platforms
                      2. Create a simulator: xcrun simctl create "iPhone 16 Pro" "com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro"
                      3. Or set destinations explicitly in your test step options:
                         destinations: ["platform=iOS Simulator,name=iPhone 16 Pro,OS=18.2"]
                    """
            )
        }

        var selected = best
        if let output = try? await Simctl(context: context.shell).list(.devices, json: true).run(),
            let data = output.stdout.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let devices = object["devices"] as? [String: [[String: Any]]]
        {
            let unused = Set(
                devices.values.flatMap { $0 }.filter { $0["state"] as? String == "Shutdown" }.compactMap { $0["udid"] as? String })
            let leaseRoot =
                context.shell.environment["AMOO_LEASE_DIR"].map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".amoo/leases")
            if let available = iPhoneSimulators.first(where: { simulator in
                unused.contains(simulator.udid)
                    && !FileManager.default.fileExists(atPath: leaseRoot.appendingPathComponent(simulator.udid + ".json").path)
            }) {
                selected = available
            }
        }
        logger.info("Auto-selected simulator: '\(selected.name)' (OS \(selected.os))", metadata: ["udid": "\(selected.udid)"])
        return selected.specifier.value
    }
    #endif
}
