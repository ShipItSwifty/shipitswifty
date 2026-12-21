import SwiftyShell
import TestCommons

/// Records every command a mock executor receives as `[executable] + arguments`.
///
/// Golden argv tests pin these full command lines, so a change in how a wrapper renders its
/// arguments shows up as a reviewed diff to the expected arrays rather than a silent behaviour change.
struct GoldenArgvRecorder: Sendable {
    let executor: MockExecutor
    private let storage: TestValueBox<[[String]]>

    /// Creates a recorder whose executor answers every command with `handler`, defaulting to exit 0.
    init(handler: (@Sendable (Command) throws -> ShellOutput)? = nil) {
        let storage = TestValueBox<[[String]]>([])
        self.storage = storage
        self.executor = MockExecutor { command, _ in
            storage.withValue { $0.append([command.executableName] + command.arguments) }
            return try handler?(command) ?? ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
    }

    /// Every recorded command line, in the order the commands were issued.
    var commands: [[String]] { storage.get() }

    /// The recorded command lines that begin with `prefix`.
    func commands(startingWith prefix: [String]) -> [[String]] {
        commands.filter { $0.starts(with: prefix) }
    }
}
