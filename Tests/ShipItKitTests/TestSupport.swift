import AppStoreConnectKit
import Foundation
import GoogleAuthKit
import GooglePlayKit
import SwiftyShell
import TestCommons

@testable import ShipItKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

typealias MockHTTPResponse = StubResponse

extension StubResponse {
    static func json(_ object: [String: Any], statusCode: Int = 200) -> StubResponse {
        StubResponse(
            statusCode: statusCode, headers: ["Content-Type": "application/json"],
            body: try! JSONSerialization.data(withJSONObject: object))
    }

    static func empty(statusCode: Int = 200) -> StubResponse {
        StubResponse(statusCode: statusCode)
    }

    static func error(statusCode: Int, body: String) -> StubResponse {
        .text(body, statusCode: statusCode)
    }
}

extension StubResponse {
    /// What `/v1/builds` lists right after an upload: one build with its version, received just now.
    static func uploadedBuild(id: String, version: String, buildNumber: String) -> StubResponse {
        .json([
            "data": [
                [
                    "id": id,
                    "attributes": ["version": buildNumber, "uploadedDate": Date().formatted(.iso8601)],
                    "relationships": ["preReleaseVersion": ["data": ["id": "pre-1", "type": "preReleaseVersions"]]],
                ]
            ],
            "included": [["id": "pre-1", "type": "preReleaseVersions", "attributes": ["version": version]]],
        ])
    }
}

final class MockUploadServer: @unchecked Sendable {
    let uploadURL = URL(string: "https://uploads.example.com/upload-part")!
    var receivedBodies: [Data] = []
}

#if os(macOS)
func makeClient(responses: [MockHTTPResponse]) throws -> (client: AppStoreConnectClient, stub: StubbedURLSession) {
    let stub = try StubbedURLSession(
        responses: responses, fallback: .error(statusCode: 500, body: "No queued mock response"))
    let client = AppStoreConnectClient(
        keyID: "KEY",
        issuerID: "ISSUER",
        privateKeyData: Data("placeholder".utf8),
        session: stub.session,
        tokenProvider: { "test-token" }
    )
    return (client, stub)
}
#endif

final class ResponseQueue: Sendable {
    private let storage: TestValueBox<ScriptedValues<StubResponse>>

    init(_ responses: [StubResponse]) {
        storage = TestValueBox(
            ScriptedValues(
                responses, exhaustion: .fallback(.error(statusCode: 500, body: "No queued mock response"))))
    }

    func next() throws -> StubResponse {
        try storage.withValue { try $0.next() }
    }
}

/// Makes mocked version tools behave like the real ones: a value that a command wrote is what later commands read.
///
/// A bump is read back, so a mock that keeps answering with the old version is a bump that did not work.
struct VersionToolState: Sendable {
    private let written = TestValueBox<[String: String]>([:])

    /// Records what `command` wrote, or puts earlier writes into the `output` of a read.
    func apply(_ command: Command, to output: ShellOutput) -> ShellOutput {
        guard output.exitCode == 0 else { return output }
        let arguments = command.arguments
        let (marketing, build) = ("MARKETING_VERSION", "CURRENT_PROJECT_VERSION")
        if arguments.contains("new-marketing-version") {
            written.withValue { $0[marketing] = arguments.last }
        } else if arguments.contains("new-version") {
            written.withValue { $0[build] = arguments.last }
        } else if arguments.contains("-replace"), let flag = arguments.firstIndex(of: "-string") {
            let key = arguments.contains("CFBundleVersion") ? build : marketing
            written.withValue { $0[key] = arguments[flag + 1] }
        }

        let values = written.get()
        let readsBuild = arguments.contains("what-version") || arguments.contains("CFBundleVersion")
        let readsMarketing = arguments.contains("what-marketing-version") || arguments.contains("CFBundleShortVersionString")
        if readsBuild || readsMarketing {
            guard let value = values[readsBuild ? build : marketing] else { return output }
            return ShellOutput(stdout: value + "\n", stderr: "", exitCode: 0)
        }
        guard arguments.contains("-showBuildSettings") else { return output }
        let lines = output.stdout.components(separatedBy: "\n").map { line in
            let key = line.components(separatedBy: " = ")[0].trimmingCharacters(in: .whitespaces)
            return values[key].map { "\(key) = \($0)" } ?? line
        }
        return ShellOutput(stdout: lines.joined(separator: "\n"), stderr: "", exitCode: 0)
    }

    static func executor(_ handler: @escaping MockExecutor.Handler) -> MockExecutor {
        let state = VersionToolState()
        return MockExecutor { command, context in state.apply(command, to: try await handler(command, context)) }
    }
}

/// Creates a `MockExecutor` that records the `.description` of every command it
/// receives, plus a thread-safe reader closure backed by TestCommons.
///
/// Eliminates the `nonisolated(unsafe) var capturedCommands` boilerplate and
/// replaces it with a TestValueBox capture box that is safe to read after `await`.
///
/// ```swift
/// let (executor, commands) = makeCaptureExecutor { command, _ in
///     ShellOutput(stdout: "Build Succeeded\n", stderr: "", exitCode: 0)
/// }
/// let context = ActionContext.mock(executor: executor)
/// _ = try await SomeAction().run(with: options, context: context)
/// #expect(commands().contains { $0.contains("xcodebuild") })
/// ```
///
/// - Parameter handler: Optional custom handler; defaults to returning exit code 0.
/// - Returns: `(executor, commands)` where `commands()` returns the captured list.
func makeCaptureExecutor(
    handler: (@Sendable (Command, ShellContext) async throws -> ShellOutput)? = nil
) -> (executor: MockExecutor, commands: @Sendable () -> [String]) {
    let storage = TestValueBox<[String]>([])
    let executor = MockExecutor { command, context in
        storage.withValue { $0.append(command.description) }
        if let handler {
            return try await handler(command, context)
        }
        return ShellOutput(stdout: "", stderr: "", exitCode: 0)
    }
    return (executor, { storage.get() })
}

func makeTestActionContext(
    executor: MockExecutor,
    config: ResolvedConfig,
    platform: Platform? = nil
) -> ActionContext {
    let shell = ShellContext(executor: executor)
    return makeTestActionContext(shell: shell, executor: executor, config: config, platform: platform)
}

func makeTestActionContext(
    shell: ShellContext,
    config: ResolvedConfig,
    platform: Platform? = nil
) -> ActionContext {
    // Extract executor from shell is not possible, so use a dummy for the mock base
    let dummyExecutor = MockExecutor { _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
    return makeTestActionContext(shell: shell, executor: dummyExecutor, config: config, platform: platform)
}

private func makeTestActionContext(
    shell: ShellContext,
    executor: MockExecutor,
    config: ResolvedConfig,
    platform: Platform? = nil
) -> ActionContext {
    let logger = Logger.forType(subsystem: "ShipItSwiftyTests", ActionContext.self)
    #if os(macOS)
    let base = ActionContext.mock(executor: executor, platform: platform ?? config.platform)
    return ActionContext(
        shell: shell,
        logger: logger,
        config: config,
        appStoreConnect: base.appStoreConnect,
        platform: platform ?? config.platform
    )
    #else
    return ActionContext(
        shell: shell,
        logger: logger,
        config: config,
        platform: platform ?? config.platform
    )
    #endif
}

/// Mimics `xcodebuild` writing the `.xcresult` bundle named by `-resultBundlePath`.
///
/// The shared test runner checks the bundle exists before reading it, as a real run guarantees.
func writeResultBundle(for arguments: [String]) {
    guard let index = arguments.firstIndex(of: "-resultBundlePath"), index + 1 < arguments.count else { return }
    try? FileManager.default.createDirectory(atPath: arguments[index + 1], withIntermediateDirectories: true)
}

/// `relativePath` anchored on the process's current directory, the way an action anchors a relative
/// artifact path when its shell has no working directory.
func absoluteInCurrentDirectory(_ relativePath: String) -> String {
    URL(
        fileURLWithPath: relativePath,
        relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    ).standardizedFileURL.path
}

/// Writes placeholder artifacts below `root`, for actions that check a build left its output behind.
func writeArtifacts(_ paths: [String], in root: URL) throws {
    for path in paths {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("artifact".utf8).write(to: url)
    }
}

/// Rendering-agnostic lookups for tests that locate a tool argument in a recorded command.
///
/// A wrapper may render an option as `--name value` or `--name=value`, and may place `--` before
/// operands. Tests that find an argument by position or substring would silently stop matching if the
/// rendering changed, so they go through these helpers instead.
enum ArgvLookup {
    /// The value of option `name`, in either `--name value` or `--name=value` form.
    static func optionValue(_ name: String, in arguments: [String]) -> String? {
        let prefix = name + "="
        for (index, argument) in arguments.enumerated() {
            if argument == name {
                let next = index + 1
                return next < arguments.count ? arguments[next] : nil
            }
            if argument.hasPrefix(prefix) { return String(argument.dropFirst(prefix.count)) }
        }
        return nil
    }

    /// Whether `arguments` read `getprop <property>`, with or without a `--` before the operands.
    static func isGetprop(_ property: String, in arguments: [String]) -> Bool {
        let operands = arguments.filter { $0 != "--" }
        guard let index = operands.firstIndex(of: "getprop") else { return false }
        let next = index + 1
        return next < operands.count && operands[next] == property
    }
}

extension Command {
    /// The value of option `name` in this command, in either `--name value` or `--name=value` form.
    func optionValue(_ name: String) -> String? {
        ArgvLookup.optionValue(name, in: arguments)
    }

    /// Whether this command queries the Android `sys.boot_completed` property.
    var isBootCompletedQuery: Bool {
        ArgvLookup.isGetprop("sys.boot_completed", in: arguments)
    }
}
