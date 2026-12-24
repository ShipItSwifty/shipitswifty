import ArgumentParser
import ShipItKit

extension TestKind: ExpressibleByArgument {}
extension GradleTaskScope: ExpressibleByArgument {}
extension TestDeviceStrategy: ExpressibleByArgument {}

/// Run a named test workflow or platform tests.
struct TestCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "test",
        abstract: "Run a named test workflow or platform unit/UI tests"
    )

    @OptionGroup var global: GlobalOptions

    @Option(name: .long, help: "Run a named test workflow")
    var workflow: String?

    @Option(name: .long, help: "Xcode scheme to test")
    var scheme: String?

    @Option(name: .long, help: "Simulator or device destination (e.g. 'platform=iOS Simulator,name=iPhone 16')")
    var destination: String?

    @Option(name: .long, help: "Build configuration (default: Debug)")
    var configuration: String?

    @Flag(name: .long, help: "Enable code coverage collection (auto-generates result bundle path if --result-bundle-path is not set)")
    var codeCoverage: Bool = false

    @Option(name: .long, help: "Path to write the .xcresult bundle")
    var resultBundlePath: String?

    @Option(name: .customLong("test-plans"), parsing: .upToNextOption, help: "Ordered plans sharing one test build")
    var testPlans: [String] = []
    @Option(name: .long, help: "New .xctestproducts path")
    var testProductsPath: String?
    @Flag(
        name: .long, help: "Build once into --test-products-path and stop, so other jobs can run the tests without rebuilding (native iOS)")
    var buildForTestingOnly: Bool = false
    @Option(name: .long, help: "Run an existing .xctestproducts bundle with test-without-building, skipping the build (native iOS)")
    var useTestProducts: String?
    @Flag(name: .long, help: "Use the legacy combined xcodebuild test invocation")
    var legacyCombinedTest: Bool = false
    @Flag(name: .long, help: "Force serial Xcode test execution")
    var serial: Bool = false
    @Flag(name: .long, help: "Skip macro validation while building tests")
    var skipMacroValidation: Bool = false
    @Flag(name: .long, help: "Erase a shutdown simulator before testing")
    var eraseSimulator: Bool = false

    @Option(name: .long, help: "Test plan name to run")
    var testPlan: String?

    @Option(
        name: .long,
        parsing: .upToNextOption,
        help: "Restrict run to specific test targets or test cases (repeatable, e.g. MyAppTests/MyFeatureTests)"
    )
    var onlyTesting: [String] = []

    @Option(
        name: .long,
        parsing: .upToNextOption,
        help: "Skip specific test targets or test cases (repeatable)"
    )
    var skipTesting: [String] = []

    @Flag(name: .long, help: "Retry failing tests once before reporting failure")
    var retryOnFailure: Bool = false

    @Flag(name: .customLong("rerun-failed-tests"), help: "Rerun only the failed tests when the runner supports it")
    var rerunFailedTests: Bool = false

    @Option(name: .customLong("max-rerun-attempts"), help: "Maximum attempts including the initial run when rerunning failed tests")
    var maxRerunAttempts: Int?

    @Option(
        name: .customLong("infrastructure-retry-attempts"),
        help:
            "Total attempts for transient simulator/runner failures, with backoff (2s initial, 30s cap); the initial run counts. Omit to disable"
    )
    var infrastructureRetryAttempts: Int?

    @Option(name: .customLong("report-path"), help: "Write the structured JSON test report to a file")
    var reportPath: String?

    @Option(name: .long, help: "Test kind: unit | instrumented | e2e (Android)")
    var kind: TestKind?

    @Option(name: .long, help: "Gradle task scope: module | root (Android)")
    var scope: GradleTaskScope?

    @Option(name: .long, help: "Gradle module to test (Android) or KMP shared module (iOS KMP)")
    var module: String?

    @Option(name: .long, help: "Gradle build variant to test (Android, default: debug)")
    var buildVariant: String?

    @Option(name: .long, help: "Explicit Gradle task name (Android, overrides variant-based selection)")
    var task: String?

    @Option(name: .long, help: "Device strategy: none | connected | named_emulators | managed (Android)")
    var deviceStrategy: TestDeviceStrategy?

    @Option(
        name: .long,
        parsing: .upToNextOption,
        help: "Android emulator AVD names to boot for instrumented tests (repeatable)"
    )
    var emulators: [String] = []

    @Option(name: .long, help: "Gradle managed device group name (Android)")
    var deviceGroup: String?

    @Flag(name: .long, help: "Prompt locally for Android emulator selection when running instrumented tests")
    var promptLocally: Bool = false

    func run() async throws {
        do {
            // An explicit scheme says what a Shipfile would, so a repository without one can still be tested.
            let config = try await resolveRequiredConfig(
                global: global,
                cliOptions: CLIOptions(scheme: scheme, ci: global.ci, dryRun: global.dryRun, platform: global.platform),
                allowMissingShipfile: scheme != nil && workflow == nil
            )
            let directOptions =
                scheme != nil || destination != nil || configuration != nil || codeCoverage || resultBundlePath != nil
                || !testPlans.isEmpty || testProductsPath != nil || buildForTestingOnly || useTestProducts != nil || legacyCombinedTest
                || serial || skipMacroValidation || eraseSimulator
                || testPlan != nil || !onlyTesting.isEmpty || !skipTesting.isEmpty || retryOnFailure || rerunFailedTests
                || maxRerunAttempts != nil || infrastructureRetryAttempts != nil || reportPath != nil || kind != nil || scope != nil
                || module != nil || buildVariant != nil
                || task != nil || deviceStrategy != nil || !emulators.isEmpty || deviceGroup != nil || promptLocally
            if workflow != nil && directOptions {
                throw ShipItError.invalidConfiguration(reason: "--workflow cannot be mixed with direct test options")
            }
            if let selected = workflow ?? (directOptions ? nil : config.testWorkflow) {
                var run = RunCommand()
                run.global = global
                run.events = false
                run.workflow = selected
                try await run.execute(config: config)
                return
            }
            let context = try await buildActionContext(
                config: config, verbose: global.verbose, jsonOutput: global.output == .json)

            // Build device config from CLI flags
            let devices: TestDeviceConfig?
            if deviceStrategy != nil || !emulators.isEmpty || deviceGroup != nil || promptLocally {
                devices = TestDeviceConfig(
                    strategy: deviceStrategy ?? .none,
                    emulators: emulators.isEmpty ? nil : emulators,
                    group: deviceGroup,
                    promptLocally: promptLocally ? true : nil
                )
            } else {
                devices = nil
            }

            let options = TestAction.Options(
                legacyCombinedTest: legacyCombinedTest ? true : nil,
                scheme: scheme,
                destination: destination,
                configuration: configuration,
                enableCodeCoverage: codeCoverage ? true : nil,
                resultBundlePath: resultBundlePath,
                testPlan: testPlan,
                testPlans: testPlans.isEmpty ? nil : testPlans, testProductsPath: testProductsPath,
                buildForTestingOnly: buildForTestingOnly ? true : nil, useTestProducts: useTestProducts,
                serial: serial ? true : nil,
                skipMacroValidation: skipMacroValidation ? true : nil, eraseSimulator: eraseSimulator ? true : nil,
                onlyTesting: onlyTesting.isEmpty ? nil : onlyTesting,
                skipTesting: skipTesting.isEmpty ? nil : skipTesting,
                retryOnFailure: retryOnFailure ? true : nil,
                rerunFailedTests: rerunFailedTests ? .init(enabled: true, maxAttempts: maxRerunAttempts ?? 2) : nil,
                reportPath: reportPath,
                infrastructureRetry: infrastructureRetryAttempts.map {
                    .init(maxAttempts: $0, initialDelaySeconds: 2, maxDelaySeconds: 30)
                },
                kind: kind,
                scope: scope,
                module: module,
                buildVariant: buildVariant,
                task: task,
                devices: devices
            )

            if global.dryRun {
                let message: String
                if config.platform == .android {
                    let effectiveModule = module ?? config.androidModule
                    let effectiveKind = kind ?? config.androidTestKind
                    let effectiveScope = scope ?? config.androidScope
                    let effectiveTask =
                        task
                        ?? (effectiveKind == .instrumented
                            ? "connectedDebugAndroidTest"
                            : "test\(buildVariant ?? config.androidBuildVariant)UnitTest")
                    if effectiveScope == .root {
                        message = "Would run root Gradle task '\(effectiveTask)'"
                    } else {
                        message = "Would run Gradle task ':\(effectiveModule):\(effectiveTask)'"
                    }
                } else if config.iosBuildSystem == .kmp {
                    message = "Would run KMP iOS test task '\(config.kmpTestTask)' in module '\(module ?? config.kmpSharedModule)'"
                } else {
                    message = "Would test scheme '\(scheme ?? config.appScheme ?? "unknown")'"
                }
                try outputDryRun(action: "test", message: message, global: global)
                return
            }

            let result = try await TestAction().run(with: options, context: context)
            try outputResult(action: "test", result: result, format: global.output, colorMode: global.effectiveColorMode)
        } catch let error as ShipItError {
            outputError(action: "test", error: error, format: global.output, colorMode: global.effectiveColorMode)
            throw ExitCode(error.exitCode)
        }
    }
}
