#if os(macOS)
import FastlaneKit
import Foundation
import Logging
import SwiftyShell

/// Overlays device frames on raw screenshots.
///
/// Runs fastlane's `frame_screenshots` action (frameit) over a screenshots directory. frameit has no
/// output option: it frames every `*.png` under the directory, recursively, and writes each framed
/// copy next to its original as `<name>_framed.png`. The originals are never changed, and an existing
/// `_framed` file is overwritten.
///
/// The action passes frameit an absolute directory, so it does not depend on where fastlane starts.
/// frameit reads a `Framefile.json` (titles, backgrounds, per-screenshot settings) from the screenshots
/// directory when there is one, and otherwise adds only the device frame. It needs `fastlane` on `PATH`
/// (and ImageMagick, which frameit uses to composite).
///
/// ## Usage
/// ```swift
/// let result = try await FrameAction().run(
///     with: .init(screenshotsDirectory: "./screenshots"),
///     context: context
/// )
/// print("Framed \(result.framedCount) screenshots")
/// ```
public struct FrameAction: Action {
    public static let name = "frame"
    public static let description = "Overlay device frames on screenshots"

    private let logger = Logger.forType(subsystem: "ShipItSwifty", FrameAction.self)

    /// Creates a `FrameAction`.
    public init() {}

    /// Configuration for the frame action.
    public struct Options: Codable, Sendable {
        /// Path to the directory containing raw screenshots, searched recursively for PNG files.
        /// Defaults to the configured screenshot output directory.
        public var screenshotsDirectory: String?

        /// Directory to copy the framed screenshots into, keeping their `locale/device` sub-directories.
        /// When `nil`, the framed screenshots stay next to the originals in the screenshots directory.
        public var outputDirectory: String?

        /// Creates `Options` for the frame action.
        ///
        /// - Parameter screenshotsDirectory: Directory containing source screenshots.
        /// - Parameter outputDirectory: Directory the framed screenshots are copied into.
        public init(
            screenshotsDirectory: String? = nil,
            outputDirectory: String? = nil
        ) {
            self.screenshotsDirectory = screenshotsDirectory
            self.outputDirectory = outputDirectory
        }
    }

    /// Result of a frame operation.
    public struct Result: Codable, Sendable {
        /// Number of framed screenshots this run wrote or rewrote.
        public let framedCount: Int

        /// Directory holding the framed screenshots: the output directory when one was given,
        /// otherwise the screenshots directory.
        public let outputDirectory: String

        /// The framed screenshots this run wrote or rewrote, relative to ``outputDirectory``, sorted.
        public let framedFiles: [String]

        /// Creates a `Result`.
        public init(framedCount: Int, outputDirectory: String, framedFiles: [String] = []) {
            self.framedCount = framedCount
            self.outputDirectory = outputDirectory
            self.framedFiles = framedFiles
        }
    }

    /// What a frame run does, resolved from its options and the context.
    ///
    /// ``run(with:context:)`` and the CLI's dry-run preview both read it, so the preview names the
    /// command the run would issue.
    public struct Plan: Sendable, Equatable {
        /// The absolute directory handed to `frame_screenshots` as `path`.
        public let screenshotsDirectory: String

        /// The absolute directory the framed screenshots are copied into, or `nil` to leave them
        /// next to the originals.
        public let outputDirectory: String?

        /// The `fastlane` command line, executable first.
        public let command: [String]
    }

    /// Resolves the directories and the `fastlane` command line without running anything.
    public static func plan(options: Options, context: ActionContext) -> Plan {
        let workingDirectory = context.shell.workingDirectory
        let screenshotsDirectory = FramedScreenshots.absoluteDirectory(
            options.screenshotsDirectory ?? context.config.screenshotOutputDirectory,
            workingDirectory: workingDirectory
        )
        let requestedOutput = options.outputDirectory.map {
            FramedScreenshots.absoluteDirectory($0, workingDirectory: workingDirectory)
        }
        let command = frameCommand(screenshotsDirectory: screenshotsDirectory, context: context).command()
        return Plan(
            screenshotsDirectory: screenshotsDirectory,
            outputDirectory: requestedOutput == screenshotsDirectory ? nil : requestedOutput,
            command: [command.executableName] + command.arguments
        )
    }

    public func run(with options: Options, context: ActionContext) async throws -> Result {
        guard context.platform == .ios else {
            throw ShipItError.invalidConfiguration(reason: "FrameAction requires iOS platform")
        }
        let plan = Self.plan(options: options, context: context)
        let screenshotsDirectory = plan.screenshotsDirectory

        var isDirectory: ObjCBool = false
        guard
            FileManager.default.fileExists(atPath: screenshotsDirectory, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            logger.error("Screenshots directory not found: \(screenshotsDirectory)")
            throw ShipItError.invalidConfiguration(
                reason: "Screenshots directory not found: \(screenshotsDirectory)")
        }
        let sourceCount = FramedScreenshots.sourceScreenshotCount(in: screenshotsDirectory)
        guard sourceCount > 0 else {
            logger.error("No PNG screenshots to frame under \(screenshotsDirectory)")
            throw ShipItError.invalidConfiguration(
                reason: "No PNG screenshots to frame under \(screenshotsDirectory)")
        }

        let before = FramedScreenshots.framedSnapshot(in: screenshotsDirectory)
        logger.info("Framing \(sourceCount) screenshots under '\(screenshotsDirectory)' with fastlane frame_screenshots")

        do {
            let output = try await Self.frameCommand(screenshotsDirectory: screenshotsDirectory, context: context).run()
            context.logShellOutput(output, label: "fastlane frame_screenshots")
        } catch let ShellError.commandNotFound(tool) {
            logger.error("Device framing needs fastlane, but '\(tool)' was not found on PATH")
            throw ShipItError.missingTool(name: "fastlane")
        } catch let ShellError.exitFailure(_, shellOutput) {
            let log = [shellOutput.stdout, shellOutput.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
            logger.error("fastlane frame_screenshots failed with exit code \(shellOutput.exitCode)")
            throw ShipItError.screenshotCaptureFailed(
                device: "all",
                locale: "all",
                reason: "fastlane frame_screenshots failed (exit \(shellOutput.exitCode)): \(String(log.suffix(2000)))"
            )
        }

        let framedFiles = FramedScreenshots.refreshed(
            before: before,
            after: FramedScreenshots.framedSnapshot(in: screenshotsDirectory)
        )
        guard !framedFiles.isEmpty else {
            logger.error("fastlane frame_screenshots succeeded but wrote no framed screenshots")
            throw ShipItError.screenshotCaptureFailed(
                device: "all",
                locale: "all",
                reason:
                    "fastlane frame_screenshots finished without writing any *_framed.png under \(screenshotsDirectory). "
                    + "frameit skips screenshots whose device it cannot recognize; run it with --verbose to see why."
            )
        }

        var resultDirectory = screenshotsDirectory
        if let outputDirectory = plan.outputDirectory {
            logger.info("Copying \(framedFiles.count) framed screenshots to '\(outputDirectory)'")
            do {
                try FramedScreenshots.copy(framedFiles, from: screenshotsDirectory, to: outputDirectory)
            } catch {
                logger.error("Copying framed screenshots failed: \(error.localizedDescription)")
                throw ShipItError.screenshotCaptureFailed(
                    device: "all",
                    locale: "all",
                    reason: "Could not copy framed screenshots to \(outputDirectory): \(error.localizedDescription)"
                )
            }
            resultDirectory = outputDirectory
        }

        logger.info("Framed \(framedFiles.count) screenshots in '\(resultDirectory)'")
        return Result(framedCount: framedFiles.count, outputDirectory: resultDirectory, framedFiles: framedFiles)
    }

    private static func frameCommand(screenshotsDirectory: String, context: ActionContext) -> Fastlane {
        Fastlane(context: context.shell)
            .runAction("frame_screenshots", parameters: ["path": screenshotsDirectory])
    }
}
#endif
