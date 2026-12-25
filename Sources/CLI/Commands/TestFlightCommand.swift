#if os(macOS)
import ArgumentParser
import MobileCore
import ShipItKit

/// Upload to TestFlight and manage beta distribution.
struct TestFlightCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "testflight",
        abstract: "Upload to TestFlight and manage beta testers"
    )

    @OptionGroup var global: GlobalOptions

    @Option(name: .long, help: "Path to the .ipa file to upload")
    var ipa: String?

    @Option(name: .long, parsing: .upToNextOption, help: "Beta groups to distribute to")
    var groups: [String] = []

    @Option(name: .long, help: "What to Test text for testers, in the app's primary language")
    var changelog: String?

    @Flag(name: .long, help: "Skip waiting for Apple's build processing")
    var skipWaiting: Bool = false

    @Flag(name: .long, help: "Submit for beta app review and distribute to external testers; needs an external group")
    var distributeExternal: Bool = false

    func makeOptions() -> TestFlightAction.Options {
        TestFlightAction.Options(
            ipa: ipa,
            groups: groups.isEmpty ? nil : groups,
            changelog: changelog,
            skipWaitingForBuildProcessing: skipWaiting ? true : nil,
            distributeExternal: distributeExternal ? true : nil
        )
    }

    /// What this command would do with the flags and the Shipfile's `testflight` defaults.
    func dryRunPreview(config: ResolvedConfig) -> (message: String, payload: [String: JSONValue]) {
        let options = makeOptions()
        let groups = options.groups ?? config.testFlightGroups
        let changelog = options.changelog ?? config.testFlightChangelog
        let external = options.distributeExternal ?? config.distributeExternal
        var message = "Would upload '\(ipa ?? "the exported IPA")' to TestFlight"
        if changelog != nil { message += ", set What to Test" }
        if external { message += ", submit it for beta app review" }
        if !groups.isEmpty { message += ", distribute it to: \(groups.joined(separator: ", "))" }
        var payload: [String: JSONValue] = [
            "groups": .array(groups.map(JSONValue.string)),
            "distributeExternal": .bool(external),
        ]
        if let ipa { payload["ipa"] = .string(ipa) }
        if let changelog { payload["changelog"] = .string(changelog) }
        return (message, payload)
    }

    func run() async throws {
        do {
            let config = try await resolveRequiredConfig(
                global: global,
                cliOptions: CLIOptions(ci: global.ci, dryRun: global.dryRun, platform: global.platform)
            )
            let context = try await buildActionContext(config: config, verbose: global.verbose)

            if global.dryRun {
                let preview = dryRunPreview(config: config)
                try outputDryRun(action: "testflight", message: preview.message, payload: preview.payload, global: global)
                return
            }

            let result = try await TestFlightAction().run(with: makeOptions(), context: context)
            try outputResult(action: "testflight", result: result, format: global.output, colorMode: global.effectiveColorMode)
        } catch let error as ShipItError {
            outputError(action: "testflight", error: error, format: global.output, colorMode: global.effectiveColorMode)
            throw ExitCode(error.exitCode)
        }
    }
}
#endif
