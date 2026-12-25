import ArgumentParser
import Foundation
import MobileCore
import ShipItKit

/// Upload Android release artifact to Google Play.
struct PlayStoreCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "play-store",
        abstract: "Upload Android release artifact to Google Play and assign to a distribution track"
    )

    @OptionGroup var global: GlobalOptions

    @Option(name: .long, help: "Path to the .aab file to upload. Mutually exclusive with --apk")
    var aab: String?

    @Option(name: .long, help: "Path to the .apk file to upload. Mutually exclusive with --aab")
    var apk: String?

    @Option(name: .long, help: "Google Play distribution track: internal | alpha | beta | production")
    var track: String?

    @Option(name: .long, help: "Android package name, e.g. com.example.myapp")
    var packageName: String?

    @Option(name: .long, help: "Staged rollout fraction, greater than 0 and less than 1 (for example 0.1); omit for a full rollout")
    var rollout: Double?

    @Option(
        name: .long,
        parsing: .upToNextOption,
        help: "Release notes in 'lang=text' format, e.g. en-US=\"Bug fixes\""
    )
    var notes: [String] = []

    @Flag(name: .long, help: "Upload even when the track has a draft, staged or halted release, and replace it")
    var replaceUnfinishedRelease: Bool = false

    func run() async throws {
        do {
            let releaseNotes = try Self.parseReleaseNotes(notes)
            let config = try await resolveRequiredConfig(
                global: global,
                cliOptions: CLIOptions(
                    ci: global.ci,
                    dryRun: global.dryRun,
                    platform: global.platform ?? .android
                )
            )
            let context = try await buildActionContext(config: config, verbose: global.verbose)

            let options = PlayStoreAction.Options(
                aabPath: aab,
                apkPath: apk,
                track: track,
                releaseNotes: releaseNotes,
                rolloutFraction: rollout,
                packageName: packageName,
                replaceUnfinishedRelease: replaceUnfinishedRelease ? true : nil
            )

            if global.dryRun {
                let plan = try PlayStoreAction.plan(options: options, context: context)
                try outputDryRun(
                    action: "play-store",
                    message: Self.dryRunMessage(for: plan),
                    payload: try Self.dryRunPayload(for: plan),
                    global: global
                )
                return
            }

            let result = try await PlayStoreAction().run(with: options, context: context)
            try outputResult(action: "play-store", result: result, format: global.output, colorMode: global.effectiveColorMode)
        } catch let error as ShipItError {
            outputError(action: "play-store", error: error, format: global.output, colorMode: global.effectiveColorMode)
            throw ExitCode(error.exitCode)
        }
    }

    /// Parses repeated `lang=text` entries into release notes.
    ///
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` for an entry without `=`, a blank
    ///   language, or a language that appears more than once.
    static func parseReleaseNotes(_ entries: [String]) throws -> [String: String]? {
        guard !entries.isEmpty else { return nil }
        var releaseNotes: [String: String] = [:]
        for entry in entries {
            guard let separator = entry.firstIndex(of: "=") else {
                throw ShipItError.invalidConfiguration(
                    reason: "play-store: '--notes' entries must look like 'lang=text'; got '\(entry)'."
                )
            }
            let language = String(entry[entry.startIndex..<separator])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let text = String(entry[entry.index(after: separator)...])
            guard !language.isEmpty else {
                throw ShipItError.invalidConfiguration(
                    reason: "play-store: '--notes' entry has a blank language; got '\(entry)'."
                )
            }
            guard releaseNotes[language] == nil else {
                throw ShipItError.invalidConfiguration(
                    reason: "play-store: '--notes' repeats the language '\(language)'. Give each language once."
                )
            }
            releaseNotes[language] = text
        }
        return releaseNotes
    }

    /// The one-line human summary of a dry run.
    static func dryRunMessage(for plan: PlayStoreAction.Plan) -> String {
        let artifactState = plan.artifactExists ? "found" : "not found"
        let origin = plan.artifactProducer.map { "reported by \($0.label)" } ?? "\(plan.artifactSource.rawValue) path"
        let rollout: String
        if let fraction = plan.rolloutFraction {
            rollout = "\(formattedPercent(fraction)) staged rollout"
        } else {
            rollout = "full rollout"
        }
        return
            "Would upload the \(plan.artifactKind.rawValue.uppercased()) '\(plan.artifactPath)' "
            + "(\(artifactState), \(origin)) to Google Play track '\(plan.track)' "
            + "for \(plan.packageName) as a \(rollout)"
    }

    /// The JSON payload of a dry run: every plan field.
    static func dryRunPayload(for plan: PlayStoreAction.Plan) throws -> [String: JSONValue] {
        let data = try JSONEncoder().encode(plan)
        guard case .object(let values) = try JSONDecoder().decode(JSONValue.self, from: data) else {
            return [:]
        }
        return values
    }

    private static func formattedPercent(_ fraction: Double) -> String {
        let percent = fraction * 100
        if percent == percent.rounded() {
            return "\(Int(percent))%"
        }
        return "\(percent)%"
    }
}
