#if os(macOS)
import ArgumentParser
import Foundation
import MobileCore
import ShipItKit

/// Upload IPA and metadata to App Store Connect.
struct UploadCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "upload",
        abstract: "Upload IPA and metadata to App Store Connect"
    )

    @OptionGroup var global: GlobalOptions

    @Option(name: .long, help: "Path to the .ipa file to upload")
    var ipa: String?

    @Flag(name: .long, help: "Submit the uploaded build for App Review once Apple has processed it")
    var submitForReview: Bool = false

    @Flag(name: .long, help: "Roll out in phases once the version is released")
    var phasedRelease: Bool = false

    func run() async throws {
        do {
            let config = try await resolveRequiredConfig(
                global: global,
                cliOptions: CLIOptions(ci: global.ci, dryRun: global.dryRun, platform: global.platform)
            )
            let context = try await buildActionContext(config: config, verbose: global.verbose)

            if global.dryRun {
                let plan = try await UploadAction.plan(options: makeOptions(), context: context)
                try outputDryRun(
                    action: "upload", message: Self.dryRunMessage(for: plan), payload: try Self.dryRunPayload(for: plan), global: global)
                return
            }

            let result = try await UploadAction().run(with: makeOptions(), context: context)
            try outputResult(action: "upload", result: result, format: global.output, colorMode: global.effectiveColorMode)
        } catch let error as ShipItError {
            outputError(action: "upload", error: error, format: global.output, colorMode: global.effectiveColorMode)
            throw ExitCode(error.exitCode)
        }
    }

    func makeOptions() -> UploadAction.Options {
        UploadAction.Options(
            ipaPath: ipa,
            submitForReview: submitForReview ? true : nil,
            phasedRelease: phasedRelease ? true : nil
        )
    }

    /// The one-line human summary of a dry run, including whether and how the version is released after App Review.
    static func dryRunMessage(for plan: UploadAction.Plan) -> String {
        var message = "Would upload "
        if let ipa = plan.ipa {
            message += "'\(ipa)' (\(plan.ipaExists ? plan.version.map { "version \($0)" } ?? "found" : "not found"))"
        } else {
            message += "the exported IPA (none found yet)"
        }
        guard plan.submitForReview else { return message }
        message += ", wait for Apple to process it and submit it for App Review. "
        message += plan.automaticRelease ? "It is released after approval" : "After approval someone releases it by hand"
        if plan.phasedRelease { message += ", as a phased release" }
        return message
    }

    /// The JSON payload of a dry run: every plan field.
    static func dryRunPayload(for plan: UploadAction.Plan) throws -> [String: JSONValue] {
        try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(plan))
    }
}
#endif
