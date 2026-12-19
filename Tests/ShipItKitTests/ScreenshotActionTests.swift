#if os(macOS)
import Foundation
import SwiftyShell
import Testing
import TestCommons

@testable import ShipItKit

@Suite("SnapshotAction")
struct SnapshotActionTests {

    // MARK: - Guards

    @Test("run throws invalidConfiguration when platform is android")
    func runThrowsOnAndroidPlatform() async throws {
        let (executor, _) = makeCaptureExecutor()
        let context = makeTestActionContext(
            executor: executor,
            config: ResolvedConfig(appScheme: "App", screenshotDevices: ["iPhone 16"]),
            platform: .android
        )

        await #expect(throws: ShipItError.self) {
            _ = try await SnapshotAction().run(
                with: .init(devices: ["iPhone 16"], locales: ["en-US"]),
                context: context
            )
        }
    }

    @Test("run throws when no scheme can be resolved")
    func runThrowsWithoutScheme() async throws {
        let (executor, commands) = makeCaptureExecutor()
        let context = makeTestActionContext(
            executor: executor,
            // No screenshotScheme, no appScheme.
            config: ResolvedConfig(screenshotDevices: ["iPhone 16"]),
            platform: .ios
        )

        await #expect(throws: ShipItError.self) {
            _ = try await SnapshotAction().run(
                with: .init(devices: ["iPhone 16"], locales: ["en-US"]),
                context: context
            )
        }
        #expect(commands().isEmpty, "Should fail before invoking xcodebuild")
    }

    @Test("run throws when no devices are configured")
    func runThrowsWithoutDevices() async throws {
        let (executor, commands) = makeCaptureExecutor()
        let context = makeTestActionContext(
            executor: executor,
            config: ResolvedConfig(appScheme: "App"),
            platform: .ios
        )

        await #expect(throws: ShipItError.self) {
            _ = try await SnapshotAction().run(
                with: .init(devices: [], locales: ["en-US"]),
                context: context
            )
        }
        #expect(commands().isEmpty, "Should fail before invoking xcodebuild")
    }

    // MARK: - Happy path

    @Test("runs xcodebuild test for each device/locale with destination and locale build setting")
    func capturesAcrossDeviceLocaleMatrix() async throws {
        let scratch = try TemporaryDirectory(prefix: "Snapshots")
        defer { try? scratch.remove() }
        let outputDir = scratch.url

        let (executor, commands) = makeCaptureExecutor()
        let context = makeTestActionContext(
            executor: executor,
            config: ResolvedConfig(appProject: "App.xcodeproj"),
            platform: .ios
        )

        let result = try await SnapshotAction().run(
            with: .init(
                devices: ["iPhone 16 Pro", "iPad Pro"],
                locales: ["en-US", "ja"],
                scheme: "AppUITests",
                outputDirectory: outputDir.path
            ),
            context: context
        )

        let invocations = commands().filter { $0.contains("xcodebuild") }
        // 2 devices × 2 locales = 4 test runs.
        #expect(invocations.count == 4)
        #expect(invocations.allSatisfy { $0.contains("-scheme") && $0.contains("AppUITests") })
        #expect(invocations.contains { $0.contains("platform=iOS Simulator,name=iPhone 16 Pro") })
        #expect(invocations.contains { $0.contains("platform=iOS Simulator,name=iPad Pro") })
        #expect(invocations.contains { $0.contains("SNAPSHOT_LOCALE=en-US") })
        #expect(invocations.contains { $0.contains("SNAPSHOT_LOCALE=ja") })

        #expect(result.outputDirectory == outputDir.path)
        #expect(result.failures.isEmpty)
    }

    @Test("falls back to app.scheme when no explicit or screenshot scheme is set")
    func fallsBackToAppScheme() async throws {
        let scratch = try TemporaryDirectory(prefix: "Snapshots")
        defer { try? scratch.remove() }
        let outputDir = scratch.url

        let (executor, commands) = makeCaptureExecutor()
        let context = makeTestActionContext(
            executor: executor,
            config: ResolvedConfig(appProject: "App.xcodeproj", appScheme: "FallbackScheme"),
            platform: .ios
        )

        _ = try await SnapshotAction().run(
            with: .init(devices: ["iPhone 16"], locales: ["en-US"], outputDirectory: outputDir.path),
            context: context
        )

        #expect(commands().contains { $0.contains("-scheme") && $0.contains("FallbackScheme") })
    }

    // MARK: - Failure tracking

    @Test("records device/locale in failures when xcodebuild exits non-zero")
    func tracksFailures() async throws {
        let scratch = try TemporaryDirectory(prefix: "Snapshots")
        defer { try? scratch.remove() }
        let outputDir = scratch.url

        let (executor, _) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "", stderr: "boom", exitCode: 65)
        }
        let context = makeTestActionContext(
            executor: executor,
            config: ResolvedConfig(appProject: "App.xcodeproj"),
            platform: .ios
        )

        let result = try await SnapshotAction().run(
            with: .init(
                devices: ["iPhone 16"],
                locales: ["en-US"],
                scheme: "AppUITests",
                outputDirectory: outputDir.path
            ),
            context: context
        )

        #expect(result.screenshotCount == 0)
        #expect(result.failures == ["iPhone 16/en-US"])
    }

    // MARK: - Bounded clearing

    private func write(_ name: String, in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(name)
        try Data("x".utf8).write(to: file)
        return file
    }

    private func makeContext() -> (ActionContext, @Sendable () -> [String]) {
        let (executor, commands) = makeCaptureExecutor()
        let context = makeTestActionContext(
            executor: executor,
            config: ResolvedConfig(appProject: "App.xcodeproj"),
            platform: .ios
        )
        return (context, commands)
    }

    @Test("clear removes only images in this run's capture directories")
    func clearIsBounded() async throws {
        let scratch = try TemporaryDirectory(prefix: "Snapshots")
        defer { try? scratch.remove() }
        let root = scratch.url
        let capture = root.appendingPathComponent("en-US/iPhone_16")
        let rootSentinel = try write("notes.txt", in: root)
        let captureSentinel = try write("keep.txt", in: capture)
        let stale = try write("old.png", in: capture)
        let otherLocale = try write("other.png", in: root.appendingPathComponent("fr-FR/iPhone_16"))
        let otherDevice = try write("other.png", in: root.appendingPathComponent("en-US/iPad_Pro"))

        let (context, _) = makeContext()
        let result = try await SnapshotAction().run(
            with: .init(
                devices: ["iPhone 16"], locales: ["en-US"], scheme: "AppUITests",
                outputDirectory: root.path, clear: true),
            context: context
        )

        let fm = FileManager.default
        #expect(fm.fileExists(atPath: rootSentinel.path))
        #expect(fm.fileExists(atPath: captureSentinel.path))
        #expect(fm.fileExists(atPath: otherLocale.path))
        #expect(fm.fileExists(atPath: otherDevice.path))
        #expect(!fm.fileExists(atPath: stale.path))
        #expect(result.screenshotCount == 0)
    }

    @Test("clear omitted leaves stale images in place")
    func clearOmittedKeepsImages() async throws {
        let scratch = try TemporaryDirectory(prefix: "Snapshots")
        defer { try? scratch.remove() }
        let stale = try write("old.png", in: scratch.url.appendingPathComponent("en-US/iPhone_16"))

        let (context, _) = makeContext()
        let result = try await SnapshotAction().run(
            with: .init(
                devices: ["iPhone 16"], locales: ["en-US"], scheme: "AppUITests",
                outputDirectory: scratch.url.path),
            context: context
        )

        #expect(FileManager.default.fileExists(atPath: stale.path))
        #expect(result.screenshotCount == 1)
    }

    @Test("a symlinked capture directory is rejected and its target is untouched")
    func symlinkedCaptureDirectoryRejected() async throws {
        let scratch = try TemporaryDirectory(prefix: "Snapshots")
        let other = try TemporaryDirectory(prefix: "Elsewhere")
        defer {
            try? scratch.remove()
            try? other.remove()
        }
        let victim = try write("precious.png", in: other.url)
        try FileManager.default.createDirectory(
            at: scratch.url.appendingPathComponent("en-US"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: scratch.url.appendingPathComponent("en-US/iPhone_16"),
            withDestinationURL: other.url
        )

        let (context, commands) = makeContext()
        await #expect(throws: ShipItError.self) {
            _ = try await SnapshotAction().run(
                with: .init(
                    devices: ["iPhone 16"], locales: ["en-US"], scheme: "AppUITests",
                    outputDirectory: scratch.url.path, clear: true),
                context: context
            )
        }
        #expect(FileManager.default.fileExists(atPath: victim.path))
        #expect(commands().isEmpty)
    }

    @Test("clear rejects an output directory equal to the working directory")
    func clearRejectsWorkingDirectory() async throws {
        let scratch = try TemporaryDirectory(prefix: "Snapshots")
        defer { try? scratch.remove() }
        let image = try write("keep.png", in: scratch.url.appendingPathComponent("en-US/iPhone_16"))

        let (executor, commands) = makeCaptureExecutor()
        let shell = ShellContext(executor: executor, workingDirectory: scratch.url.path)
        let context = makeTestActionContext(
            shell: shell,
            config: ResolvedConfig(appProject: "App.xcodeproj"),
            platform: .ios
        )
        await #expect(throws: ShipItError.self) {
            _ = try await SnapshotAction().run(
                with: .init(
                    devices: ["iPhone 16"], locales: ["en-US"], scheme: "AppUITests",
                    outputDirectory: ".", clear: true),
                context: context
            )
        }
        #expect(FileManager.default.fileExists(atPath: image.path))
        #expect(commands().isEmpty)
    }

    @Test("a locale that escapes the output directory is rejected")
    func traversalLocaleRejected() async throws {
        let scratch = try TemporaryDirectory(prefix: "Snapshots")
        defer { try? scratch.remove() }
        let (context, commands) = makeContext()
        await #expect(throws: ShipItError.self) {
            _ = try await SnapshotAction().run(
                with: .init(
                    devices: ["iPhone 16"], locales: ["../x"], scheme: "AppUITests",
                    outputDirectory: scratch.url.path),
                context: context
            )
        }
        #expect(commands().isEmpty)
    }

    @Test("a stale image that cannot be removed fails the run before any command")
    func removalFailureStopsRun() async throws {
        let scratch = try TemporaryDirectory(prefix: "Snapshots")
        let capture = scratch.url.appendingPathComponent("en-US/iPhone_16")
        _ = try write("old.png", in: capture)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: capture.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: capture.path)
            try? scratch.remove()
        }

        let (context, commands) = makeContext()
        await #expect(throws: ShipItError.self) {
            _ = try await SnapshotAction().run(
                with: .init(
                    devices: ["iPhone 16"], locales: ["en-US"], scheme: "AppUITests",
                    outputDirectory: scratch.url.path, clear: true),
                context: context
            )
        }
        #expect(commands().isEmpty)
    }
}
#endif
