import Foundation
import Logging
import MobileCore
import MobileTesting
import SwiftyShell

#if os(macOS)
import XcrunKit
#endif

extension ParsedTestRun {
    /// The tests that failed or errored.
    var failures: [ParsedTestCase] { testCases.filter { $0.status == .failed || $0.status == .errored } }

    /// Failures the run counts without naming a test. A rerun cannot select them, so nothing can clear them.
    var unnamedFailures: Int { max(0, summary.failed + summary.errored - failures.count) }

    #if os(macOS)
    /// The run with the failures its result bundle declares but does not name added to `summary.failed`.
    ///
    /// The parser compares the two counts itself unless the bundle holds several configurations or devices, because it
    /// has one case per environment there while the bundle counts each test once. Here the failing cases of one test
    /// count once too, which makes the numbers comparable for every bundle.
    func countingDeclaredFailures(inResultBundle path: String, shell: ShellContext, logger: Logger) async -> ParsedTestRun {
        guard !failures.isEmpty else { return self }
        let declared: Int
        do {
            let output = try await XCResultTool(context: shell).testResultsSummary(path: path, compact: true)
                .command().timeout(.seconds(120)).run(in: shell)
            let json = try JSONDecoder().decode(JSONValue.self, from: Data(output.stdout.utf8))
            declared = json.objectValue?["failedTests"]?.intValue ?? 0
        } catch {
            logger.warning(
                "Could not compare the failures the result bundle declares with the ones it names: \(error.localizedDescription)")
            return self
        }
        let unnamed = declared - Set(failures.map(\.identifierWithoutEnvironment)).count
        guard unnamed > unnamedFailures else { return self }
        return ParsedTestRun(
            runner: runner, framework: framework, source: source, destinations: destinations,
            summary: .init(
                passed: summary.passed, failed: summary.failed + unnamed - unnamedFailures, skipped: summary.skipped,
                flaky: summary.flaky, errored: summary.errored),
            suites: suites, testCases: testCases,
            diagnostics: diagnostics + [
                .init(severity: .warning, message: "The result bundle declares \(unnamed) failed test(s) that it does not name.")
            ])
    }
    #endif
}

#if os(macOS)
extension ParsedTestCase {
    /// The stable ID without the configuration and device that the result-bundle parser appends to it.
    fileprivate var identifierWithoutEnvironment: String {
        let environment = [metadata?["configuration"], metadata?["device"]].compactMap { $0 }.joined(separator: ":")
        let suffix = ":" + environment
        return !environment.isEmpty && stableID.hasSuffix(suffix) ? String(stableID.dropLast(suffix.count)) : stableID
    }
}
#endif
