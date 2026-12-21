import Foundation
import MobileCore
import SwiftyShell
import Synchronization
import TestCommons
import Testing

@testable import ShipItKit

@Suite("SwiftLint action")
struct SwiftLintActionTests {
    /// What the mock shell saw: the command, and the file list's contents read while it ran.
    private struct Run {
        let command: Command
        let listedFiles: [String]?
    }

    /// Runs the action against a mock shell, returning its result and the command it ran.
    private func run(
        _ options: SwiftLintAction.Options, exitCode: Int32 = 0, stdout: String = ""
    ) async throws -> (SwiftLintAction.Result, Run) {
        let captured = Mutex<Run?>(nil)
        let executor = MockExecutor { command, _ in
            let list = command.environmentOverrides["SCRIPT_INPUT_FILE_LIST_0"]
                .flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
                .map { $0.components(separatedBy: "\n") }
            captured.withLock { $0 = Run(command: command, listedFiles: list) }
            return .init(stdout: stdout, stderr: "", exitCode: exitCode)
        }
        let result = try await SwiftLintAction().run(with: options, context: .mock(executor: executor))
        return (result, try #require(captured.withLock { $0 }))
    }

    /// A scratch tree: `UITests/B.swift`, `UITests/Support/A.swift`, `UITests/notes.md`,
    /// `Single.swift` and a directory named `Folder.swift` holding `C.swift`.
    private func makeTree() throws -> TemporaryDirectory {
        let scratch = try TemporaryDirectory()
        let root = scratch.url
        for directory in ["UITests/Support", "Folder.swift"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        for file in ["UITests/B.swift", "UITests/Support/A.swift", "UITests/notes.md", "Single.swift", "Folder.swift/C.swift"] {
            try Data().write(to: root.appendingPathComponent(file))
        }
        return scratch
    }

    @Test("Lints strictly and quietly by default, with the configuration chain in order before paths")
    func strictByDefault() async throws {
        let (_, run) = try await run(.init(paths: ["Sources"], configurations: [".swiftlint.yml", "Tests/.swiftlint.yml"]))
        #expect(run.command.executableName == "swiftlint")
        #expect(
            run.command.arguments == [
                "lint", "--quiet", "--config=.swiftlint.yml", "--config=Tests/.swiftlint.yml", "--strict", "--", "Sources",
            ])
        #expect(run.command.workingDirectoryOverride == nil)
    }

    @Test("strict false and a reporter are passed through")
    func lenientWithReporter() async throws {
        let (_, run) = try await run(.init(strict: false, reporter: "github-actions-logging"))
        #expect(run.command.arguments == ["lint", "--quiet", "--reporter=github-actions-logging"])
    }

    @Test("working_directory runs SwiftLint in that directory rather than passing its flag")
    func workingDirectoryIsProcessDirectory() async throws {
        let (_, run) = try await run(.init(paths: ["Sources"], workingDirectory: "App"))
        #expect(run.command.arguments == ["lint", "--quiet", "--strict", "--", "Sources"])
        #expect(run.command.workingDirectoryOverride == "App")
    }

    @Test("only_paths hands exactly the Swift files under paths to SwiftLint, keeping excluded")
    func onlyPaths() async throws {
        let scratch = try makeTree()
        defer { try? scratch.remove() }

        let (result, run) = try await run(
            .init(
                paths: ["UITests", "Single.swift", "Folder.swift", "UITests/B.swift"], onlyPaths: true,
                workingDirectory: scratch.url.path))

        #expect(
            run.command.arguments == [
                "lint", "--quiet", "--strict", "--use-script-input-file-lists", "--force-exclude",
            ])
        #expect(run.command.workingDirectoryOverride == scratch.url.path)
        #expect(run.command.environmentOverrides["SCRIPT_INPUT_FILE_LIST_COUNT"] == "1")
        #expect(run.listedFiles == ["Folder.swift/C.swift", "Single.swift", "UITests/B.swift", "UITests/Support/A.swift"])
        #expect(result.fileCount == 4)
        let list = try #require(run.command.environmentOverrides["SCRIPT_INPUT_FILE_LIST_0"])
        #expect(list.hasSuffix(".xcfilelist"))
        #expect(!FileManager.default.fileExists(atPath: list))
    }

    @Test("only_paths without working_directory keeps absolute paths as given")
    func onlyPathsAbsolute() async throws {
        let scratch = try makeTree()
        defer { try? scratch.remove() }
        let folder = scratch.url.appendingPathComponent("UITests").path

        let (_, run) = try await run(.init(paths: [folder], onlyPaths: true))

        #expect(run.listedFiles == [folder + "/B.swift", folder + "/Support/A.swift"])
        #expect(run.command.workingDirectoryOverride == nil)
    }

    @Test("only_paths follows a symbolic link to a directory once")
    func onlyPathsFollowsSymlinks() async throws {
        let scratch = try makeTree()
        defer { try? scratch.remove() }
        let root = scratch.url
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("UITests/Linked"), withDestinationURL: root.appendingPathComponent("Folder.swift"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("UITests/Support/Loop"), withDestinationURL: root.appendingPathComponent("UITests"))

        let (_, run) = try await run(.init(paths: ["UITests"], onlyPaths: true, workingDirectory: root.path))

        #expect(run.listedFiles == ["UITests/B.swift", "UITests/Linked/C.swift", "UITests/Support/A.swift"])
    }

    @Test("only_paths with a missing path fails before running SwiftLint")
    func onlyPathsMissingPath() async throws {
        let scratch = try makeTree()
        defer { try? scratch.remove() }
        await #expect {
            _ = try await run(.init(paths: ["Missing"], onlyPaths: true, workingDirectory: scratch.url.path))
        } throws: { error in
            guard case ShipItError.lintFailed(_, let log) = error else { return false }
            return log.contains("Missing")
        }
    }

    @Test("only_paths with no Swift files fails instead of linting nothing")
    func onlyPathsWithoutSwiftFiles() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        await #expect(throws: ShipItError.self) {
            _ = try await run(.init(paths: ["."], onlyPaths: true, workingDirectory: scratch.url.path))
        }
    }

    @Test("Violations fail as a lint failure and are saved to the report")
    func violationsFail() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let report = scratch.url.appendingPathComponent("lint/swiftlint.txt").path
        await #expect {
            _ = try await run(.init(reportPath: report), exitCode: 2, stdout: "A.swift:1:1: error: Line Length Violation")
        } throws: { error in
            guard case ShipItError.lintFailed(let exitCode, let log) = error else { return false }
            return exitCode == 2 && log.contains("Line Length Violation")
        }
        #expect(try String(contentsOfFile: report, encoding: .utf8).contains("Line Length Violation"))
    }

    @Test("Validation rejects only_paths without paths")
    func validationNeedsPaths() {
        func issue(_ options: [String: JSONValue]) -> ValidationIssue? {
            let context = ActionValidationContext(options: options, stepIndex: 0, allSteps: [], config: ResolvedConfig())
            return SwiftLintAction.validationRules.lazy.compactMap { $0.evaluate(context: context) }.first
        }
        #expect(issue(["only_paths": .bool(true)])?.severity == .error)
        #expect(issue(["only_paths": .bool(true), "paths": .array([])])?.path == ".options.paths")
        #expect(issue(["only_paths": .bool(true), "paths": .array([.string("UITests")])]) == nil)
        #expect(issue(["paths": .array([])]) == nil)
        #expect(BuiltInValidationRules.rules(for: SwiftLintAction.name).count == 1)
    }
}
