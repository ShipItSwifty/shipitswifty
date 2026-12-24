import Crypto
import Foundation
import MobileCore

#if canImport(Glibc)
import Glibc
#endif

public struct WorkflowEvent: Codable, Sendable {
    public let runID: String
    public let event: String
    public let workflow: String
    public let index: Int?
    public let action: String?
    public let status: String?
    /// The result of a successful step, with secrets masked.
    public var result: JSONValue? = nil
    /// Why a step failed, with secrets masked.
    public var message: String? = nil
}

public struct WorkflowRun: Codable, Sendable {
    public let id: String
    public let workflow: String
    public let revision: String?
    /// When the run started, as an ISO 8601 timestamp.
    public let started: String
    /// The process that is executing the run.
    public var processID: Int32? = nil
    public let fingerprint: String
    public var steps: [ActionResultEnvelope]
    public var status: String
    public let resumedFrom: String?

    static let root = "build/workflow-artifacts"

    /// Creates the run directory with a `.gitignore` that covers everything in it, so ShipIt's own records never
    /// make the working tree dirty or end up in a commit.
    static func prepareRoot(_ root: String = Self.root) throws {
        let ignoreFile = URL(fileURLWithPath: root).appendingPathComponent(".gitignore")
        guard !FileManager.default.fileExists(atPath: ignoreFile.path) else { return }
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        try Data("*\n".utf8).write(to: ignoreFile, options: .atomic)
    }

    static func fingerprint(config: ResolvedConfig, name: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var hash = SHA256()
        hash.update(data: try encoder.encode(config.workflows[name]))
        hash.update(data: try encoder.encode(config.customActions))
        hash.update(
            data: try encoder.encode([
                config.projectRoot, config.platform.rawValue, config.androidBuildVariant, config.androidModule,
                config.appScheme ?? "", config.buildConfiguration, config.iosBuildSystem.rawValue, config.androidBuildSystem.rawValue,
                config.gradleProjectDir, config.bundleID ?? "", config.androidPackageName ?? "",
            ]))
        return Data(hash.finalize()).base64EncodedString()
    }

    func save() throws {
        try writeJSON(self, to: URL(fileURLWithPath: Self.root).appendingPathComponent(id).appendingPathComponent("run.json"))
    }

    static func timestamp(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    public static func load(_ id: String) throws -> WorkflowRun {
        guard let uuid = UUID(uuidString: id) else {
            throw ShipItError.invalidConfiguration(reason: "Expected a workflow run UUID.")
        }
        let file = URL(fileURLWithPath: root).appendingPathComponent(uuid.uuidString).appendingPathComponent("run.json")
        guard let data = try? Data(contentsOf: file), var run = try? JSONDecoder().decode(Self.self, from: data),
            run.id == uuid.uuidString, run.steps.allSatisfy({ $0.payload == nil })
        else {
            throw ShipItError.invalidConfiguration(reason: "Run summary not found. Use shipit runs list.")
        }
        // A run whose process is gone was killed before it could record how it ended.
        if run.status == "running", let pid = run.processID, kill(pid, 0) != 0, errno == ESRCH {
            run.status = "interrupted"
        }
        return run
    }

    public static func list() -> [WorkflowRun] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        return names.compactMap { try? load($0) }.sorted { $0.started > $1.started }
    }

    public func resumeIndex(plan: WorkflowPlan, config: ResolvedConfig, revision: String?) throws -> Int {
        // Actions that read earlier build outputs are excluded: Git cannot tell whether those files are still the same.
        let local: Set<String> = ["lint", "swiftlint", "swift-test", "test"]
        let planned = plan.workflow.steps
        guard status == "failure", workflow == plan.workflow.name, let revision, revision == self.revision,
            try Self.fingerprint(config: config, name: workflow) == fingerprint,
            !plan.workflow.continueOnFailure, steps.count <= planned.count, steps.last?.status == "failure",
            steps.dropLast().allSatisfy({ $0.status == "success" || $0.status == "reused" }),
            zip(steps, planned).allSatisfy({ $0.action == $1.action }),
            planned.allSatisfy({ local.contains($0.action) && $0.id == nil && $0.when == nil && $0.artifacts == nil }),
            !String(decoding: try JSONEncoder().encode(planned), as: UTF8.self).contains("{{")
        else {
            throw ShipItError.invalidConfiguration(
                reason:
                    "Resume requires an unchanged, clean Git revision and a failed sequential local check workflow without conditions, artifacts or output references. Review the run before starting a new workflow."
            )
        }
        return steps.count - 1
    }
}
