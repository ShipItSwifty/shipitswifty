#if os(macOS)
import ArgumentParser
import ShipItKit

/// Pull/push App Store metadata from/to App Store Connect.
struct MetadataCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "metadata",
        abstract: "Pull/push App Store metadata from/to App Store Connect"
    )

    @OptionGroup var global: GlobalOptions

    @Flag(name: .long, help: "Pull metadata from App Store Connect")
    var pull: Bool = false

    @Flag(name: .long, help: "Push local metadata to App Store Connect")
    var push: Bool = false

    @Option(name: .long, help: "Local directory containing metadata files")
    var directory: String?

    @Flag(name: .long, help: "Submit for App Review after pushing metadata, with the build already attached to the version")
    var submitForReview: Bool = false

    @Flag(name: .long, help: "Release automatically after approval instead of by hand")
    var automaticRelease: Bool = false

    @Flag(name: .long, help: "Roll out in phases once the version is released")
    var phasedRelease: Bool = false

    func makeOptions() -> MetadataAction.Options {
        MetadataAction.Options(
            pull: pull ? true : nil,
            push: push ? true : nil,
            directory: directory,
            submitForReview: submitForReview ? true : nil,
            automaticRelease: automaticRelease ? true : nil,
            phasedRelease: phasedRelease ? true : nil
        )
    }

    func run() async throws {
        do {
            let config = try await resolveRequiredConfig(
                global: global,
                cliOptions: CLIOptions(ci: global.ci, dryRun: global.dryRun, platform: global.platform)
            )
            let options = makeOptions()
            let plan = try MetadataPlan.resolve(options: options, config: config)

            if global.dryRun {
                try outputDryRun(
                    action: "metadata",
                    message: "Would \(plan.operation.rawValue) metadata",
                    payload: [
                        "operation": .string(plan.operation.rawValue),
                        "directory": .string(plan.directory),
                        "submitForReview": .bool(plan.submitForReview),
                        "automaticRelease": .bool(plan.automaticRelease),
                        "phasedRelease": .bool(plan.phasedRelease),
                    ],
                    global: global
                )
                return
            }

            let context = try await buildActionContext(config: config, verbose: global.verbose)

            let result = try await MetadataAction().run(with: options, context: context)
            try outputResult(action: "metadata", result: result, format: global.output, colorMode: global.effectiveColorMode)
        } catch let error as ShipItError {
            outputError(action: "metadata", error: error, format: global.output, colorMode: global.effectiveColorMode)
            throw ExitCode(error.exitCode)
        }
    }
}
#endif
