#if os(macOS)
import Foundation
import SwiftyShell
import Testing
import TestCommons

@testable import ShipItKit

@Suite("FrameAction")
struct FrameActionTests {
    private static let longAgo = Date(timeIntervalSince1970: 1_000_000)

    private static func write(_ relativePath: String, in directory: String, contents: String = "png") throws {
        let url = URL(fileURLWithPath: directory).appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    private static func context(
        _ recorder: GoldenArgvRecorder,
        workingDirectory: String,
        screenshotOutputDirectory: String = "./screenshots",
        platform: Platform = .ios
    ) -> ActionContext {
        makeTestActionContext(
            shell: ShellContext(executor: recorder.executor, workingDirectory: workingDirectory),
            config: ResolvedConfig(appScheme: "ExampleApp", screenshotOutputDirectory: screenshotOutputDirectory),
            platform: platform
        )
    }

    private static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    @Test("Runs fastlane frame_screenshots on the absolute screenshots directory")
    func runsFrameScreenshots() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let root = scratch.url.path
        try Self.write("shots/en-US/iPhone/home.png", in: root)
        let recorder = GoldenArgvRecorder { _ in
            try Self.write("shots/en-US/iPhone/home_framed.png", in: root)
            return ShellOutput(stdout: "Framing done\n", stderr: "", exitCode: 0)
        }
        let context = Self.context(recorder, workingDirectory: root)

        let result = try await FrameAction().run(with: .init(screenshotsDirectory: "shots"), context: context)

        let shots = Self.standardized("\(root)/shots")
        #expect(recorder.commands == [["fastlane", "run", "frame_screenshots", "path:\(shots)"]])
        #expect(result.framedCount == 1)
        #expect(result.framedFiles == ["en-US/iPhone/home_framed.png"])
        #expect(result.outputDirectory == shots)
    }

    @Test("Defaults to the configured screenshot output directory")
    func defaultsToConfiguredDirectory() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let root = scratch.url.path
        try Self.write("captured/home.png", in: root)
        let recorder = GoldenArgvRecorder { _ in
            try Self.write("captured/home_framed.png", in: root)
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        let context = Self.context(recorder, workingDirectory: root, screenshotOutputDirectory: "./captured")

        _ = try await FrameAction().run(with: .init(), context: context)

        #expect(recorder.commands.first?.last == "path:\(Self.standardized("\(root)/captured"))")
    }

    @Test("Counts only the framed files this run wrote or rewrote")
    func countsRefreshedFiles() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let root = scratch.url.path
        try Self.write("shots/one.png", in: root)
        try Self.write("shots/two.png", in: root)
        try Self.write("shots/untouched_framed.png", in: root)
        try Self.write("shots/one_framed.png", in: root)
        for name in ["untouched_framed.png", "one_framed.png"] {
            try FileManager.default.setAttributes(
                [.modificationDate: Self.longAgo], ofItemAtPath: "\(root)/shots/\(name)")
        }
        let recorder = GoldenArgvRecorder { _ in
            try Self.write("shots/one_framed.png", in: root, contents: "rewritten")
            try Self.write("shots/two_framed.png", in: root)
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }

        let result = try await FrameAction().run(
            with: .init(screenshotsDirectory: "shots"), context: Self.context(recorder, workingDirectory: root))

        #expect(result.framedCount == 2)
        #expect(result.framedFiles == ["one_framed.png", "two_framed.png"])
    }

    @Test("Copies the framed screenshots into the output directory without the originals")
    func copiesToOutputDirectory() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let root = scratch.url.path
        try Self.write("shots/en-US/iPhone/home.png", in: root)
        let recorder = GoldenArgvRecorder { _ in
            try Self.write("shots/en-US/iPhone/home_framed.png", in: root)
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }

        let result = try await FrameAction().run(
            with: .init(screenshotsDirectory: "shots", outputDirectory: "framed"),
            context: Self.context(recorder, workingDirectory: root))

        let framed = Self.standardized("\(root)/framed")
        #expect(result.outputDirectory == framed)
        #expect(result.framedFiles == ["en-US/iPhone/home_framed.png"])
        #expect(FileManager.default.fileExists(atPath: "\(framed)/en-US/iPhone/home_framed.png"))
        #expect(!FileManager.default.fileExists(atPath: "\(framed)/en-US/iPhone/home.png"))
        #expect(FileManager.default.fileExists(atPath: "\(root)/shots/en-US/iPhone/home_framed.png"))
    }

    @Test("An output directory equal to the screenshots directory copies nothing")
    func sameOutputDirectory() throws {
        let recorder = GoldenArgvRecorder()
        let context = Self.context(recorder, workingDirectory: "/work/app")

        let plan = FrameAction.plan(
            options: .init(screenshotsDirectory: "shots", outputDirectory: "./shots/"), context: context)

        #expect(plan.outputDirectory == nil)
        #expect(plan.screenshotsDirectory == "/work/app/shots")
        #expect(plan.command == ["fastlane", "run", "frame_screenshots", "path:/work/app/shots"])
    }

    @Test("A missing fastlane is reported as a missing tool")
    func missingFastlane() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let root = scratch.url.path
        try Self.write("shots/home.png", in: root)
        let recorder = GoldenArgvRecorder { command in
            throw ShellError.commandNotFound(command.executableName)
        }

        do {
            _ = try await FrameAction().run(
                with: .init(screenshotsDirectory: "shots"),
                context: Self.context(recorder, workingDirectory: root))
            Issue.record("Expected the run to throw")
        } catch let ShipItError.missingTool(name) {
            #expect(name == "fastlane")
        }
    }

    @Test("A failing fastlane run surfaces its exit code and output")
    func fastlaneFailure() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let root = scratch.url.path
        try Self.write("shots/home.png", in: root)
        let recorder = GoldenArgvRecorder { _ in
            ShellOutput(stdout: "", stderr: "[!] ImageMagick is not installed\n", exitCode: 1)
        }

        do {
            _ = try await FrameAction().run(
                with: .init(screenshotsDirectory: "shots"),
                context: Self.context(recorder, workingDirectory: root))
            Issue.record("Expected the failed run to throw")
        } catch let ShipItError.screenshotCaptureFailed(_, _, reason) {
            #expect(reason.contains("exit 1"))
            #expect(reason.contains("ImageMagick is not installed"))
        }
    }

    @Test("A run that frames nothing fails instead of reporting zero")
    func nothingFramed() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let root = scratch.url.path
        try Self.write("shots/home.png", in: root)
        let recorder = GoldenArgvRecorder()

        do {
            _ = try await FrameAction().run(
                with: .init(screenshotsDirectory: "shots"),
                context: Self.context(recorder, workingDirectory: root))
            Issue.record("Expected the run to throw")
        } catch let ShipItError.screenshotCaptureFailed(_, _, reason) {
            #expect(reason.contains("without writing any *_framed.png"))
        }
        #expect(recorder.commands.count == 1)
    }

    @Test("A missing screenshots directory fails before running fastlane")
    func missingDirectory() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let recorder = GoldenArgvRecorder()

        do {
            _ = try await FrameAction().run(
                with: .init(screenshotsDirectory: "absent"),
                context: Self.context(recorder, workingDirectory: scratch.url.path))
            Issue.record("Expected the run to throw")
        } catch let ShipItError.invalidConfiguration(reason) {
            #expect(reason.contains("Screenshots directory not found"))
        }
        #expect(recorder.commands.isEmpty)
    }

    @Test("A directory with only framed or non-PNG files fails before running fastlane")
    func noScreenshots() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let root = scratch.url.path
        try Self.write("shots/home_framed.png", in: root)
        try Self.write("shots/home.jpg", in: root)
        let recorder = GoldenArgvRecorder()

        do {
            _ = try await FrameAction().run(
                with: .init(screenshotsDirectory: "shots"),
                context: Self.context(recorder, workingDirectory: root))
            Issue.record("Expected the run to throw")
        } catch let ShipItError.invalidConfiguration(reason) {
            #expect(reason.contains("No PNG screenshots"))
        }
        #expect(recorder.commands.isEmpty)
    }

    @Test("Android is rejected without running anything")
    func androidRejected() async throws {
        let recorder = GoldenArgvRecorder()

        await #expect(throws: ShipItError.self) {
            _ = try await FrameAction().run(
                with: .init(), context: Self.context(recorder, workingDirectory: "/work", platform: .android))
        }
        #expect(recorder.commands.isEmpty)
    }
}
#endif
