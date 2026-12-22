#if os(macOS)
import ArgumentParser
import ShipItKit

/// Overlay device frames on screenshots.
struct FrameCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "frame",
        abstract: "Overlay device frames on screenshots"
    )

    @OptionGroup var global: GlobalOptions

    @Option(name: .long, help: "Directory containing raw screenshots, searched recursively for PNG files")
    var screenshotsDirectory: String?

    @Option(name: .long, help: "Directory to copy the framed screenshots into (default: leave them next to the originals as *_framed.png)")
    var outputDirectory: String?

    func run() async throws {
        do {
            let config = try await resolveRequiredConfig(
                global: global,
                cliOptions: CLIOptions(ci: global.ci, dryRun: global.dryRun, platform: global.platform)
            )
            let context = try await buildActionContext(config: config, verbose: global.verbose)

            let options = FrameAction.Options(
                screenshotsDirectory: screenshotsDirectory,
                outputDirectory: outputDirectory
            )

            if global.dryRun {
                let plan = FrameAction.plan(options: options, context: context)
                let destination = plan.outputDirectory.map { " and copy the results to '\($0)'" } ?? ""
                try outputDryRun(
                    action: "frame",
                    message: "Would run `\(plan.command.joined(separator: " "))`\(destination)",
                    global: global
                )
                return
            }

            let result = try await FrameAction().run(with: options, context: context)
            try outputResult(action: "frame", result: result, format: global.output, colorMode: global.effectiveColorMode)
        } catch let error as ShipItError {
            outputError(action: "frame", error: error, format: global.output, colorMode: global.effectiveColorMode)
            throw ExitCode(error.exitCode)
        }
    }
}
#endif
