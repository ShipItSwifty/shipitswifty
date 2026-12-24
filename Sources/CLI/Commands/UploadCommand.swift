#if os(macOS)
import ArgumentParser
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

            let options = UploadAction.Options(
                ipaPath: ipa,
                submitForReview: submitForReview ? true : nil,
                phasedRelease: phasedRelease ? true : nil
            )

            if global.dryRun {
                try outputDryRun(action: "upload", message: "Would upload IPA '\(ipa ?? "unknown")'", global: global)
                return
            }

            let result = try await UploadAction().run(with: options, context: context)
            try outputResult(action: "upload", result: result, format: global.output, colorMode: global.effectiveColorMode)
        } catch let error as ShipItError {
            outputError(action: "upload", error: error, format: global.output, colorMode: global.effectiveColorMode)
            throw ExitCode(error.exitCode)
        }
    }
}
#endif
