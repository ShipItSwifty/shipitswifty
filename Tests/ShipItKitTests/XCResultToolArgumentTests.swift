import Foundation
import MobileTesting
import SwiftyShell
import TestCommons
import Testing

@testable import ShipItKit

#if os(macOS)
@Suite("xcresulttool and analyze argument lists")
struct XCResultToolArgumentTests {
    private func makeRecorder() -> (executor: MockExecutor, arguments: @Sendable () -> [[String]]) {
        let storage = TestValueBox<[[String]]>([])
        let executor = MockExecutor { command, _ in
            storage.withValue { $0.append(command.arguments) }
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        return (executor, { storage.get() })
    }

    @Test("Evidence export issues one export per kind with the exact argv")
    func evidenceExportArguments() async throws {
        let scratch = try TemporaryDirectory(prefix: "EvidenceExportArgv")
        defer { try? scratch.remove() }
        let source = scratch.url.appendingPathComponent("Run Output/My Run.xcresult")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try "bundle".write(to: source.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
        let (executor, arguments) = makeRecorder()
        let exporter = EvidenceExporter(shell: ShellContext(executor: executor))
        let run = ParsedTestRun(
            runner: .flutterTest, framework: .flutter, source: "events.jsonl", summary: .init(passed: 1),
            testCases: [.init(stableID: "case", name: "test", status: .passed)])

        _ = try await exporter.export(
            runs: [run], sources: [source.path], to: scratch.url.appendingPathComponent("exports/run").path)

        let exports = arguments().filter { $0.starts(with: ["xcresulttool", "export"]) }
        #expect(exports.count == 2)
        #expect(
            exports.map { Array($0.prefix(3)) } == [["xcresulttool", "export", "attachments"], ["xcresulttool", "export", "diagnostics"]])
        for (export, kind) in zip(exports, ["attachments", "diagnostics"]) {
            try #require(export.count == 5)
            #expect(export[3] == "--path=\(source.path)")
            #expect(export[4].hasPrefix("--output-path=") && export[4].hasSuffix("/extracted/1/\(kind)"))
        }
    }

    @Test("Evidence log reads use get log with the type, path and compact flags in order")
    func evidenceLogArguments() async throws {
        let scratch = try TemporaryDirectory(prefix: "EvidenceLogArgv")
        defer { try? scratch.remove() }
        let source = scratch.url.appendingPathComponent("Run Output/My Run.xcresult")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let (executor, arguments) = makeRecorder()
        let exporter = EvidenceExporter(shell: ShellContext(executor: executor))
        let run = ParsedTestRun(
            runner: .flutterTest, framework: .flutter, source: "events.jsonl", summary: .init(passed: 1),
            testCases: [.init(stableID: "case", name: "test", status: .passed)])

        _ = try await exporter.export(
            runs: [run], sources: [source.path], to: scratch.url.appendingPathComponent("exports/run").path)

        let captured = arguments()
        for type in ["build", "action", "console"] {
            #expect(captured.contains(["xcresulttool", "get", "log", "--type=\(type)", "--path=\(source.path)", "--compact"]))
        }
    }

    @Test("Merge passes the output path and both inputs in order, with a space in the path intact")
    func mergeArgumentsKeepOrderAndSpaces() async throws {
        let scratch = try TemporaryDirectory(prefix: "MergeArgv")
        defer { try? scratch.remove() }
        let resultBundlePath = scratch.url.appendingPathComponent("My Results/Tests.xcresult").path
        let first = scratch.url.appendingPathComponent("My Results/Tests-1.xcresult").path
        let second = scratch.url.appendingPathComponent("My Results/Tests-2.xcresult").path
        let (executor, arguments) = makeRecorder()
        let context = ActionContext.mock(executor: executor)

        _ = try? await TestAction().run(
            with: .init(
                legacyCombinedTest: true,
                scheme: "ExampleApp",
                destinations: [
                    "platform=iOS Simulator,name=iPhone 16",
                    "platform=iOS Simulator,name=iPhone 15",
                ],
                resultBundlePath: resultBundlePath
            ),
            context: context
        )

        let merges = arguments().filter { $0.starts(with: ["xcresulttool", "merge"]) }
        #expect(merges.count == 1)
        #expect(merges.first == ["xcresulttool", "merge", "--output-path=\(resultBundlePath)", first, second])
    }

    @Test("Lint analyze appears exactly once after the workspace, scheme and configuration")
    func lintAnalyzeArguments() async throws {
        let (executor, arguments) = makeRecorder()
        let config = ResolvedConfig(appWorkspace: "Apps/My App.xcworkspace", platform: .ios)
        let context = makeTestActionContext(executor: executor, config: config, platform: .ios)

        _ = try await LintAction().run(
            with: LintAction.Options(scheme: "ExampleApp", configuration: "Release"),
            context: context
        )

        let captured = arguments()
        let analyzeCalls = captured.filter { $0.contains("analyze") }
        #expect(analyzeCalls.count == 1)
        #expect(
            analyzeCalls.first == [
                "-workspace", "Apps/My App.xcworkspace", "-scheme", "ExampleApp", "-configuration", "Release", "analyze",
            ])
    }
}
#endif
