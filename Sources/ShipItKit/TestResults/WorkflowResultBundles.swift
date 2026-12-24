import Foundation
import MobileTesting

/// Finds the `.xcresult` bundles the current workflow run's own test steps wrote.
///
/// `build/` accumulates bundles from every earlier run, so a bundle found by searching it says nothing about the code
/// being checked. Only the reports under the run's evidence directory are trusted; anything else needs an explicit path.
enum WorkflowResultBundles {
    private struct Report: Decodable {
        let runner: TestRunner
        let attempts: [TestAttempt]
    }

    /// The bundles of the complete test runs, one per plan and destination.
    ///
    /// A rerun of only the failed tests is not a complete run, so its bundle is left out.
    ///
    /// - Parameters:
    ///   - context: The step's context. Outside a workflow it has no evidence directory.
    ///   - actionName: The calling action's name, used in error messages.
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` when there is no bundle, or a test run is missing one.
    static func required(context: ActionContext, actionName: String) throws -> [String] {
        let manager = FileManager.default
        var bundles: [String] = []
        for report in reports(evidenceRoot: context.evidenceRoot) where report.runner == .xcodebuild {
            var order: [String] = []
            var groups: [String: [TestAttempt]] = [:]
            for attempt in report.attempts {
                let key = [attempt.metadata?["plan"], attempt.metadata?["destination"]].map { $0 ?? "" }.joined(separator: "|")
                if groups[key] == nil { order.append(key) }
                groups[key, default: []].append(attempt)
            }
            for key in order {
                let complete = (groups[key] ?? []).prefix { $0.reason != "failed_tests" }
                guard let source = complete.last?.source, source.hasSuffix(".xcresult"), manager.fileExists(atPath: source) else {
                    throw ShipItError.invalidConfiguration(
                        reason: "\(actionName): a test step in this workflow run left no .xcresult bundle. Set xcresult_path (--xcresult).")
                }
                if !bundles.contains(source) { bundles.append(source) }
            }
        }
        guard bundles.isEmpty else { return bundles }

        var reason =
            "\(actionName): no .xcresult bundle from this run. Set xcresult_path (--xcresult), or run it after a test step in the same workflow."
        let leftovers = newest(in: URL(fileURLWithPath: context.config.projectRoot).appendingPathComponent("build"))
        if !leftovers.isEmpty {
            reason += " Bundles from earlier runs are not used automatically; newest first: \(leftovers.joined(separator: ", "))"
        }
        throw ShipItError.invalidConfiguration(reason: reason)
    }

    private static func reports(evidenceRoot: String?) -> [Report] {
        guard let evidenceRoot else { return [] }
        let runs = URL(fileURLWithPath: evidenceRoot).appendingPathComponent("test-runs")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? []
        // A native test step keeps its result bundles in an `xcode-` directory. Its `ios-` directory only repeats that
        // report, or after a failure holds a provisional one without bundles.
        let native = names.filter { $0.hasPrefix("xcode-") }
        return (native.isEmpty ? names : native).sorted().compactMap { name in
            guard let data = try? Data(contentsOf: runs.appendingPathComponent(name).appendingPathComponent("report.json")) else {
                return nil
            }
            return try? JSONDecoder().decode(Report.self, from: data)
        }
    }

    /// Up to five bundles below `directory`, newest first, to help the user pick a path.
    private static func newest(in directory: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return [] }
        var found: [(path: String, modified: Date)] = []
        while let url = walker.nextObject() as? URL {
            guard url.pathExtension == "xcresult" else { continue }
            walker.skipDescendants()
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            found.append((url.path, modified ?? .distantPast))
        }
        return found.sorted { ($0.modified, $1.path) > ($1.modified, $0.path) }.prefix(5).map(\.path)
    }
}
