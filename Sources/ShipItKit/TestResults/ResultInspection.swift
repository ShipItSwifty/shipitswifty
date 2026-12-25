import Foundation
import Logging
import MobileCore
import MobileTesting
import SwiftyShell

/// Artifact encoding, independent of the platform that executed the tests.
public enum TestInputFormat: String, Codable, Sendable {
    case xcresult, junit, flutter, jest, swift, shipit, manifest
}

/// What several entries with one name in a JUnit XML report are: the attempts of a retried test, or separate tests.
///
/// Gradle writes the same XML for a test that a retry plugin ran again and for a parameterized test, so the file does
/// not say.
public enum RepeatedTestEntries: String, Codable, Sendable, CaseIterable {
    /// Attempts when the Gradle project around the file configures retries, separate tests otherwise. Without that
    /// project it cannot be known: the entries stay separate, and the result says so when one of them failed.
    case automatic
    /// Attempts of one test. The last one decides, if every entry before it failed; other repeats stay separate.
    case attempts
    /// Separate tests, each with its own result.
    case separate

    fileprivate var testCases: RepeatedTestCases {
        switch self {
        case .automatic: .automatic
        case .attempts: .attempts
        case .separate: .separate
        }
    }
}

/// Shared reader used by offline inspection and test workflows.
///
/// ## Usage
/// ```swift
/// let run = try await ResultInspection(shell: context.shell).read("results.xml", format: .junit)
/// ```
public struct ResultInspection: Sendable {
    public let shell: ShellContext
    private let logger = Logger.forType(subsystem: "ShipItSwifty", ResultInspection.self)
    public init(shell: ShellContext) { self.shell = shell }

    /// - Parameters:
    ///   - path: The result artifact: an `.xcresult` bundle, JUnit XML file or directory, or a saved event or JSON file.
    ///   - format: The artifact's format; detected from `path` when `nil`.
    ///   - runner: Overrides the runner when the artifact alone cannot say (JUnit XML comes from Gradle and from
    ///     `swift test` alike).
    ///   - buildSystem: The project's build system, for runs read outside a Shipfile (`.kmp` for Kotlin
    ///     Multiplatform), since a bare result file does not say.
    ///   - repeatedEntries: What several entries with one name in JUnit XML are.
    public func read(
        _ path: String, format: TestInputFormat? = nil, runner: TestRunner? = nil, buildSystem: AppFramework? = nil,
        repeatedEntries: RepeatedTestEntries = .automatic
    ) async throws -> ParsedTestRun {
        let kind = try format ?? detect(path)
        guard kind == .junit || repeatedEntries == .automatic else {
            throw ShipItError.invalidConfiguration(
                reason: "repeated_cases applies only to JUnit XML, and '\(path)' is \(kind.rawValue). Remove it for this input.")
        }
        switch kind {
        case .manifest:
            let url = URL(fileURLWithPath: path)
            let root =
                url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                ? url : url.deletingLastPathComponent()
            let data = try Data(contentsOf: root.appendingPathComponent("results.json"))
            let runs = try JSONDecoder().decode(ExportedResults.self, from: data).runs
            guard !runs.isEmpty else { throw ShipItError.invalidConfiguration(reason: "Export contains no normalized results") }
            return ParsedTestRun.merging(runs, source: path)
        case .shipit:
            var file = URL(fileURLWithPath: path)
            if (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                file = file.appendingPathComponent(
                    FileManager.default.fileExists(atPath: file.appendingPathComponent("report.json").path) ? "report.json" : "results.json"
                )
            }
            if let run = try? JSONDecoder().decode(ParsedTestRun.self, from: Data(contentsOf: file)) { return run }
            let report = try JSONDecoder().decode(TestRunReport.self, from: Data(contentsOf: file))
            return ParsedTestRun(
                runner: report.runner, framework: report.buildSystem, source: path, destinations: report.destinations,
                summary: report.summary, testCases: report.testCases ?? (report.persistentFailedTests + report.flakyTests))
        case .xcresult, .junit, .flutter, .jest, .swift:
            do {
                if kind == .junit {
                    return try await readJUnit(path, runner: runner, buildSystem: buildSystem, repeatedEntries: repeatedEntries)
                }
                let run = try await NativeResultReader(shell: shell).read(
                    path, format: NativeResultFormat(rawValue: kind.rawValue), runner: runner, framework: buildSystem)
                #if os(macOS)
                if kind == .xcresult {
                    return await run.countingDeclaredFailures(inResultBundle: path, shell: shell, logger: logger)
                }
                #endif
                return run
            } catch MobileKitError.unsupportedHost {
                throw ShipItError.invalidConfiguration(reason: "iOS test-result parsing requires macOS.")
            } catch let error as MobileKitError {
                // Keep ShipIt's error contract (exit codes, `test-results` messages) at this boundary.
                throw ShipItError.invalidConfiguration(reason: error.localizedDescription)
            }
        }
    }

    private func readJUnit(
        _ path: String, runner: TestRunner?, buildSystem: AppFramework?, repeatedEntries: RepeatedTestEntries
    ) async throws -> ParsedTestRun {
        let gradleRoot = NativeResultReader.gradleProjectRoot(containing: path)
        let run = try await JUnitTestParser(logger: logger).parse(
            reportDirectory: path, runner: runner ?? .gradle, framework: buildSystem, identityRoot: gradleRoot,
            repeatedCases: repeatedEntries.testCases)
        guard run.hasResults else {
            throw ShipItError.invalidConfiguration(
                reason: "No test results found in '\(path)'" + (run.diagnostics.first.map { ": \($0.message)" } ?? "."))
        }
        let isUnknown = repeatedEntries == .automatic && run.runner == .gradle && gradleRoot == nil
        guard isUnknown, run.failures.contains(where: { $0.metadata?["occurrence"] != nil }) else { return run }
        let message =
            "Some failed tests have several entries with one name, and the Gradle project that would say whether they are retries is not "
            + "there. They count as separate tests. If a retry plugin wrote them, set repeated_cases to attempts "
            + "(--repeated-cases attempts); to confirm that they are separate, set it to separate."
        logger.warning("\(message)")
        return ParsedTestRun(
            runner: run.runner, framework: run.framework, source: run.source, destinations: run.destinations, summary: run.summary,
            suites: run.suites, testCases: run.testCases,
            diagnostics: run.diagnostics + [.init(severity: .warning, message: message, source: path)])
    }

    /// ShipIt's own envelopes first (a directory or JSON with `report.json`, `results.json`, or a
    /// manifest), then the native formats MobileTesting recognizes.
    public func detect(_ path: String) throws -> TestInputFormat {
        let url = URL(fileURLWithPath: path)
        var directory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue, url.pathExtension != "xcresult" {
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("manifest.json").path),
                FileManager.default.fileExists(atPath: url.appendingPathComponent("results.json").path)
            {
                return .manifest
            }
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("report.json").path) { return .shipit }
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("results.json").path) { return .shipit }
        }
        if url.pathExtension == "json", let data = try? Data(contentsOf: url),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            if object["entries"] != nil || object["runs"] != nil, object["schemaVersion"] != nil { return .manifest }
            if object["testCases"] != nil, object["summary"] != nil { return .shipit }
            if object["attempts"] != nil, object["schemaVersion"] != nil { return .shipit }
        }
        if let native = try NativeResultReader.detect(path), let format = TestInputFormat(rawValue: native.rawValue) {
            return format
        }
        throw ShipItError.invalidConfiguration(
            reason: "Ambiguous result input '\(path)'; specify input_format (xcresult, junit, flutter, jest, swift, shipit, manifest).")
    }
}

/// Coverage encoding supported by portable inspection.
public enum CoverageInputFormat: String, Codable, Sendable { case lcov, swift, jacoco, kover }

/// Reads file-based coverage without running tests. Overlapping files are merged by line identity.
public struct PortableCoverageReader: Sendable {
    public init() {}
    /// - Parameter runner: The tool that wrote an LCOV file, when the caller knows it. LCOV is written by both
    ///   `flutter test` and Jest and does not say which, so without it the runner is `unknown`. SwiftPM and
    ///   JaCoCo/Kover files each come from one tool, which is used instead.
    public func read(
        _ path: String, format: CoverageInputFormat, sourceRoots: [String] = [], excludePreviews: Bool = false,
        runner: TestRunner? = nil
    ) async throws -> CoverageAction.Result {
        if format == .jacoco || format == .kover {
            let targets = try await AndroidCoverageParser(logger: Logger(label: "shipit.coverage")).parse(reportPath: path)
            guard targets.reduce(0, { $0 + $1.executableLines }) > 0 else {
                throw ShipItError.invalidConfiguration(reason: "No executable coverage lines found in \(path)")
            }
            return result(path: path, platform: .jvm, runner: .gradle, targets: targets)
        }
        var lines: [String: [Int: Int]] = [:]
        if format == .lcov {
            var file: String?
            for line in try String(contentsOfFile: path, encoding: .utf8).components(separatedBy: .newlines) {
                if line.hasPrefix("SF:") { file = String(line.dropFirst(3)) }
                if line == "end_of_record" { file = nil }
                if line.hasPrefix("DA:"), let file {
                    let values = line.dropFirst(3).split(separator: ",")
                    guard values.count >= 2, let number = Int(values[0]), let count = Int(values[1]) else {
                        throw ShipItError.invalidConfiguration(reason: "Malformed LCOV line: \(line)")
                    }
                    lines[file, default: [:]][number] = max(lines[file]?[number] ?? 0, count)
                }
            }
        } else {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                let entries = object["data"] as? [[String: Any]]
            else {
                throw ShipItError.invalidConfiguration(reason: "Invalid SwiftPM/LLVM coverage JSON at \(path)")
            }
            for entry in entries {
                for file in entry["files"] as? [[String: Any]] ?? [] {
                    guard let name = file["filename"] as? String, let segments = file["segments"] as? [[Any]] else { continue }
                    struct Segment {
                        let line: Int
                        let count: Int
                        let hasCount: Bool
                        let entry: Bool
                        let gap: Bool
                    }
                    let mapped = segments.compactMap { value -> Segment? in
                        guard value.count >= 5, let line = value[0] as? Int, let count = value[2] as? Int,
                            let hasCount = value[3] as? Bool, let entry = value[4] as? Bool
                        else { return nil }
                        return .init(
                            line: line, count: count, hasCount: hasCount, entry: entry,
                            gap: value.count > 5 ? value[5] as? Bool ?? false : false)
                    }
                    guard let first = mapped.first, let last = mapped.last, first.line <= last.line else { continue }
                    var cursor = 0
                    var wrapped: Segment?
                    // Match LLVM's LineCoverageStats: region entries and the preceding wrapped segment
                    // determine whether a line is executable; gap regions do not raise its count.
                    for number in first.line...last.line {
                        var current: [Segment] = []
                        while cursor < mapped.count, mapped[cursor].line == number {
                            current.append(mapped[cursor])
                            cursor += 1
                        }
                        let entries = current.filter { $0.hasCount && $0.entry && !$0.gap }
                        let skipped = current.first.map { !$0.hasCount && $0.entry } ?? false
                        let executable =
                            (!skipped && (wrapped?.hasCount == true || !entries.isEmpty)) || current.contains { $0.entry && $0.hasCount }
                        if executable {
                            let count = max(wrapped?.count ?? 0, entries.map(\.count).max() ?? 0)
                            lines[name, default: [:]][number] = max(lines[name]?[number] ?? 0, count)
                        }
                        if let last = current.last { wrapped = last }
                    }
                }
            }
        }
        let files: [CoverageFile] = try lines.keys.sorted().compactMap { path in
            if !sourceRoots.isEmpty
                && !sourceRoots.contains(where: { path == $0 || path.hasPrefix($0 + "/") || path.contains("/" + $0 + "/") })
            {
                return nil
            }
            var counts = lines[path] ?? [:]
            if excludePreviews {
                let contents = try String(contentsOfFile: path, encoding: .utf8)
                if let index = contents.components(separatedBy: .newlines).firstIndex(where: {
                    $0.trimmingCharacters(in: .whitespaces).hasPrefix("#Preview")
                }) {
                    counts = counts.filter { $0.key < index + 1 }
                }
            }
            let covered = counts.values.filter { $0 > 0 }.count
            return CoverageFile(
                path: path, lineCoverage: counts.isEmpty ? 0 : Double(covered) * 100 / Double(counts.count), coveredLines: covered,
                executableLines: counts.count)
        }
        let covered = files.reduce(0) { $0 + $1.coveredLines }
        let executable = files.reduce(0) { $0 + $1.executableLines }
        guard executable > 0 else { throw ShipItError.invalidConfiguration(reason: "No executable coverage lines found in \(path).") }
        let lcovRunner = runner ?? .unknown
        let target = CoverageTarget(
            name: format == .swift ? "package" : Self.lcovTargetName(lcovRunner), lineCoverage: Double(covered) * 100 / Double(executable),
            coveredLines: covered, executableLines: executable, files: files)
        // Neither a SwiftPM LLVM file nor LCOV records where the tests ran, so the platform is unknown.
        return result(path: path, platform: .unknown, runner: format == .swift ? .swiftTest : lcovRunner, targets: [target])
    }
    /// The single target an LCOV file is summarized as: named after the framework when the runner is known.
    private static func lcovTargetName(_ runner: TestRunner) -> String {
        switch runner {
        case .flutterTest: "flutter"
        case .jest: "jest"
        default: "lcov"
        }
    }

    private func result(path: String, platform: TestPlatform, runner: TestRunner, targets: [CoverageTarget]) -> CoverageAction.Result {
        let covered = targets.reduce(0) { $0 + $1.coveredLines }
        let total = targets.reduce(0) { $0 + $1.executableLines }
        return .init(
            platform: platform, runner: runner, source: path, overallLineCoverage: total == 0 ? 0 : Double(covered) * 100 / Double(total),
            targets: targets,
            coveredLines: covered, executableLines: total, firstPartyOnly: false)
    }
}
