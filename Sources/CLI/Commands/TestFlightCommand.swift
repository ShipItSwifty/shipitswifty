#if os(macOS)
import ArgumentParser
import Foundation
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

    /// The one-line human summary of a dry run.
    static func dryRunMessage(for plan: TestFlightAction.Plan) -> String {
        var message = "Would upload "
        if let ipa = plan.ipa {
            message += "'\(ipa)' (\(plan.ipaExists ? plan.version.map { "version \($0)" } ?? "found" : "not found"))"
        } else {
            message += "the exported IPA (none found yet)"
        }
        message += " to TestFlight"
        if plan.changelog != nil { message += ", set What to Test" }
        if plan.distributeExternal { message += ", submit it for beta app review" }
        if !plan.groups.isEmpty { message += ", distribute it to: \(plan.groups.joined(separator: ", "))" }
        return message
    }

    /// The JSON payload of a dry run: every plan field.
    static func dryRunPayload(for plan: TestFlightAction.Plan) throws -> [String: JSONValue] {
        try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(plan))
    }

    func run() async throws {
        do {
            let config = try await resolveRequiredConfig(
                global: global,
                cliOptions: CLIOptions(ci: global.ci, dryRun: global.dryRun, platform: global.platform)
            )
            let context = try await buildActionContext(config: config, verbose: global.verbose)

            if global.dryRun {
                let plan = try await TestFlightAction.plan(options: makeOptions(), context: context)
                try outputDryRun(
                    action: "testflight", message: Self.dryRunMessage(for: plan), payload: try Self.dryRunPayload(for: plan), global: global
                )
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
