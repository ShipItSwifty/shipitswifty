import Foundation
import SwiftLintKit
import SwiftyShell

/// Lints Swift sources with SwiftLint, failing on any violation by default.
///
/// SwiftLint ignores directory arguments when its configuration has an `included` list, so set
/// `onlyPaths` to lint exactly `paths`: their Swift files are handed to SwiftLint as a file list,
/// and the configuration's `excluded` still applies.
///
/// ## Usage
/// ```swift
/// try await SwiftLintAction().run(
///     with: .init(paths: ["AppUITests"], onlyPaths: true), context: context)
/// ```
public struct SwiftLintAction: Action {
    public static let name = "swiftlint"
    public static let description = "Lint Swift sources with SwiftLint"
    public init() {}

    public struct Options: Codable, Sendable {
        /// Files or directories to lint. With none, the configuration's `included` paths are linted.
        public var paths: [String]?
        /// Lint exactly the Swift files under `paths`, ignoring the configuration's `included` list.
        public var onlyPaths: Bool?
        /// Configuration files, evaluated as a parent-child chain.
        public var configurations: [String]?
        /// Fail on warnings as well as errors. Defaults to `true`.
        public var strict: Bool?
        /// The report format, such as `xcode`, `json` or `github-actions-logging`.
        public var reporter: String?
        /// The directory to run SwiftLint in. Relative `paths` and `configurations` resolve against it.
        public var workingDirectory: String?
        /// Where to save the lint output, relative to the directory shipit runs in.
        public var reportPath: String?

        public init(
            paths: [String]? = nil, onlyPaths: Bool? = nil, configurations: [String]? = nil, strict: Bool? = nil,
            reporter: String? = nil, workingDirectory: String? = nil, reportPath: String? = nil
        ) {
            self.paths = paths
            self.onlyPaths = onlyPaths
            self.configurations = configurations
            self.strict = strict
            self.reporter = reporter
            self.workingDirectory = workingDirectory
            self.reportPath = reportPath
        }
    }

    public struct Result: Codable, Sendable {
        public let exitCode: Int
        /// The number of files handed to SwiftLint when `onlyPaths` is set.
        public let fileCount: Int?
        public let reportPath: String?
    }

    public func run(with options: Options, context: ActionContext) async throws -> Result {
        var lint = SwiftLint(context: context.shell).option(.quiet)
        for configuration in options.configurations ?? [] { lint = lint.option(.config(configuration)) }
        if options.strict ?? true { lint = lint.option(.strict) }
        if let reporter = options.reporter { lint = lint.option(.reporter(SwiftLintReporter(reporter))) }
        if let directory = options.workingDirectory { lint = lint.workingDirectory(directory) }
        var files: [String]?
        var fileList: URL?
        defer { if let fileList { try? FileManager.default.removeItem(at: fileList) } }
        if options.onlyPaths ?? false {
            let listed = try Self.swiftFiles(in: options.paths ?? [], relativeTo: options.workingDirectory)
            guard !listed.isEmpty else {
                throw ShipItError.lintFailed(exitCode: 1, log: "No Swift files found in \(options.paths ?? [])")
            }
            let list = FileManager.default.temporaryDirectory
                .appendingPathComponent("shipit-swiftlint-\(UUID().uuidString).xcfilelist")
            try listed.joined(separator: "\n").write(to: list, atomically: true, encoding: .utf8)
            fileList = list
            lint = lint.option(.useScriptInputFileLists).option(.forceExclude)
                .env(Self.fileListEnvironment(for: list.path))
                .lint()
            files = listed
        } else {
            lint = lint.lint(options.paths ?? [])
        }
        let output: ShellOutput
        do { output = try await lint.run() } catch let ShellError.exitFailure(_, captured) { output = captured }
        if let path = options.reportPath {
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (output.stdout + output.stderr).write(to: url, atomically: true, encoding: .utf8)
        }
        if output.exitCode != 0 {
            throw ShipItError.lintFailed(exitCode: Int(output.exitCode), log: output.stdout + output.stderr)
        }
        return .init(exitCode: Int(output.exitCode), fileCount: files?.count, reportPath: options.reportPath)
    }

    /// The `SCRIPT_INPUT_FILE_LIST_*` variables that name `list` for `--use-script-input-file-lists`.
    /// SwiftLint reads only lists whose name ends in `.xcfilelist`.
    static func fileListEnvironment(for list: String) -> [String: String] {
        ["SCRIPT_INPUT_FILE_LIST_COUNT": "1", "SCRIPT_INPUT_FILE_LIST_0": list]
    }

    /// The Swift files under `paths`, sorted and without duplicates. A file is kept as given; a
    /// directory is searched recursively, following symbolic links as SwiftLint does. Relative paths
    /// resolve against `directory` when set and are returned as given, so they stay relative to the
    /// directory SwiftLint runs in.
    static func swiftFiles(in paths: [String], relativeTo directory: String?) throws -> [String] {
        let fileManager = FileManager.default
        var files = Set<String>()
        var visited = Set<String>()
        func resolve(_ path: String) -> String {
            guard let directory, !path.hasPrefix("/") else { return path }
            return URL(fileURLWithPath: directory).appendingPathComponent(path).path
        }
        func walk(_ path: String) {
            let resolved = resolve(path)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: resolved, isDirectory: &isDirectory) else { return }
            guard isDirectory.boolValue else {
                if path.hasSuffix(".swift") { files.insert(path) }
                return
            }
            let real = URL(fileURLWithPath: resolved).resolvingSymlinksInPath().path
            guard visited.insert(real).inserted else { return }
            let children = (try? fileManager.contentsOfDirectory(atPath: resolved)) ?? []
            for child in children { walk((path as NSString).appendingPathComponent(child)) }
        }
        for path in paths {
            guard fileManager.fileExists(atPath: resolve(path)) else {
                throw ShipItError.lintFailed(exitCode: 1, log: "SwiftLint path not found: \(path)")
            }
            walk(path)
        }
        return files.sorted()
    }
}
