import Foundation
import MobileCore

/// The mobile artifacts one workflow run has produced so far, and the producer steps that ended without one.
///
/// `Workflow.run` keeps a ledger for workflow runs and hands each step a snapshot of it through
/// ``ActionContext/artifactLedger``; outside a workflow the context carries none. After every step the
/// runner records the step's result: an `archive` result's `aabPath`, a build's APK, an export or Flutter archive's IPA, and the
/// same keys inside a custom action's nested `steps`. An `archive` or `build` step, or a custom action that
/// contains one, that failed, was skipped by `when:`, or reported no path is recorded as having produced
/// nothing. Custom actions record their own substeps the same way, so a later substep sees an earlier one.
///
/// The ledger is a value type. Steps run one after another, the runner owns the only mutable copy, and each
/// action receives an immutable snapshot, so it needs no lock or actor, and planning an upload stays
/// synchronous. It lives in memory only.
public struct WorkflowArtifactLedger: Sendable, Equatable {
    /// An artifact a step reported.
    public struct Entry: Codable, Sendable, Equatable {
        /// Whether the artifact is an AAB or an APK.
        public let kind: AndroidArtifactKind
        /// Absolute path of the artifact.
        public let path: String
        /// The step that reported it.
        public let producer: AndroidArtifactProducer

        /// Creates an `Entry`.
        public init(kind: AndroidArtifactKind, path: String, producer: AndroidArtifactProducer) {
            self.kind = kind
            self.path = path
            self.producer = producer
        }
    }

    /// Why a producer step left no artifact.
    public enum MissingReason: String, Codable, Sendable, Equatable {
        /// The step failed and the workflow continued (`continue_on_failure`).
        case failed
        /// The step's `when:` condition was false.
        case skipped
        /// The step succeeded but reported no artifact path.
        case noArtifact = "no_artifact"
    }

    /// A producer step that left no artifact.
    public struct MissingOutput: Codable, Sendable, Equatable {
        /// The step.
        public let producer: AndroidArtifactProducer
        /// Why it left no artifact.
        public let reason: MissingReason

        /// Creates a `MissingOutput`.
        public init(producer: AndroidArtifactProducer, reason: MissingReason) {
            self.producer = producer
            self.reason = reason
        }
    }

    /// Actions whose results carry Android artifact paths.
    static let producerActions: Set<String> = ["archive", "build"]

    /// Artifacts reported so far, in step order. A path reported again moves to its latest producer.
    public private(set) var artifacts: [Entry] = []

    /// Producer steps that left no artifact, in step order.
    public private(set) var missingOutputs: [MissingOutput] = []

    /// The label of the step that is running, used by custom actions to number their substeps.
    public internal(set) var currentStep: String?

    /// Files that `version` steps wrote, which a later `git` commit step takes by default.
    private(set) var versionFiles: [String] = []

    /// Tags that `git` steps created, which a later `git` push step sends.
    private(set) var tags: [String] = []

    /// A build that an `upload` or `testflight` step sent to App Store Connect.
    struct UploadedBuild: Sendable, Equatable {
        /// `nil` when the step did not wait until App Store Connect listed the build.
        let id: String?
        let version: String?
        let producer: AndroidArtifactProducer
    }

    /// Actions that send a build to App Store Connect.
    static let uploaderActions: Set<String> = ["upload", "testflight"]

    private var uploadedBuilds: [UploadedBuild] = []

    /// The upload step that failed or was skipped, if any.
    private var incompleteUpload: MissingOutput?

    /// Whether a `git` step was skipped or failed.
    private(set) var hasIncompleteGitStep = false

    private var ipaPaths: [String] = []
    private var incompleteIPA = false
    /// The latest `.xcarchive` producer that no `export` has followed yet.
    private var unexportedArchive: AndroidArtifactProducer?

    var singleIPA: String? {
        !incompleteIPA && unexportedArchive == nil && ipaPaths.count == 1 ? ipaPaths.first : nil
    }

    /// Whether any step in this workflow tried to produce an IPA or an archive to export, successfully or not.
    var attemptedIPA: Bool { incompleteIPA || unexportedArchive != nil || !ipaPaths.isEmpty }

    /// Why ``singleIPA`` is `nil` although ``attemptedIPA`` is true.
    var missingIPAReason: String {
        if let unexportedArchive {
            return "\(unexportedArchive.label) created an archive that no export step turned into an IPA. Add an export step after it."
        }
        if incompleteIPA { return "an archive or export step failed, was skipped or reported no IPA." }
        return "this workflow run exported \(ipaPaths.count) IPAs: \(ipaPaths.joined(separator: ", "))."
    }

    /// Creates an empty ledger.
    public init() {}

    // MARK: - Recording

    /// Records a finished step from its result envelope, recursing into a custom action's `steps`.
    ///
    /// - Parameters:
    ///   - envelope: The step's result.
    ///   - step: The step's label (`2`, or `3.1` inside a custom action).
    ///   - workingDirectory: Directory that relative artifact paths are anchored on.
    mutating func record(_ envelope: ActionResultEnvelope, step: String, workingDirectory: String) {
        record(
            action: envelope.action, status: envelope.status, payload: envelope.payload, step: step,
            workingDirectory: workingDirectory)
    }

    /// Records a step that did not complete: it failed under `continue_on_failure`, or `when:` skipped it.
    ///
    /// Only producer steps are recorded: `archive`, `build`, and custom actions that contain one.
    mutating func recordIncomplete(
        action: String,
        step: String,
        reason: MissingReason,
        customActions: [String: CustomActionConfig]
    ) {
        if Self.isProducer(action: action, customActions: customActions, producers: ["archive", "export"]) {
            incompleteIPA = true
        }
        if Self.isProducer(action: action, customActions: customActions, producers: Self.uploaderActions) {
            incompleteUpload = .init(producer: .init(action: action, step: step), reason: reason)
        }
        if Self.isProducer(action: action, customActions: customActions, producers: [GitAction.name]) {
            hasIncompleteGitStep = true
        }
        guard Self.isProducer(action: action, customActions: customActions) else { return }
        missingOutputs.append(.init(producer: .init(action: action, step: step), reason: reason))
    }

    private mutating func record(
        action: String,
        status: String,
        payload: JSONValue?,
        step: String,
        workingDirectory: String
    ) {
        let object = payload?.objectValue ?? [:]
        if object["composite"] != nil, let children = object["steps"]?.arrayValue {
            for (index, child) in children.enumerated() {
                guard let envelope = child.objectValue, let childAction = envelope["action"]?.stringValue else {
                    continue
                }
                record(
                    action: childAction,
                    status: envelope["status"]?.stringValue ?? "success",
                    payload: envelope["payload"],
                    step: "\(step).\(index + 1)",
                    workingDirectory: workingDirectory
                )
            }
            return
        }

        if status == "success", action == VersionAction.name {
            let files = object["files"]?.arrayValue?.compactMap(\.stringValue) ?? []
            versionFiles += files.filter { !versionFiles.contains($0) }
        }
        if status == "success", action == GitAction.name, let tag = object["tagName"]?.stringValue {
            tags.append(tag)
        }
        if status == "success", Self.uploaderActions.contains(action) {
            uploadedBuilds.append(
                .init(
                    id: object["buildID"]?.stringValue, version: object["version"]?.stringValue,
                    producer: .init(action: action, step: step)))
        }
        if action == "export" || action == "archive" {
            if status == "success", let path = object["ipaPath"]?.stringValue, path.hasSuffix(".ipa") {
                let absolute = CrossPlatformArtifactPaths.absolute(path, relativeTo: workingDirectory)
                if !ipaPaths.contains(absolute) { ipaPaths.append(absolute) }
                unexportedArchive = nil
            } else if action == "archive", status == "success", object["aabPath"]?.stringValue == nil {
                unexportedArchive = AndroidArtifactProducer(action: action, step: step)
            } else if action == "export" || status != "success" {
                incompleteIPA = true
            }
        }
        guard Self.producerActions.contains(action) else { return }
        let producer = AndroidArtifactProducer(action: action, step: step)
        guard status == "success" else {
            missingOutputs.append(.init(producer: producer, reason: status == "skipped" ? .skipped : .failed))
            return
        }

        var reported = false
        for (key, kind) in [("aabPath", AndroidArtifactKind.aab), ("apkPath", .apk)] {
            guard let path = object[key]?.stringValue, !path.isEmpty else { continue }
            let absolute = CrossPlatformArtifactPaths.absolute(path, relativeTo: workingDirectory)
            artifacts.removeAll { $0.path == absolute }
            artifacts.append(.init(kind: kind, path: absolute, producer: producer))
            reported = true
        }
        if !reported {
            missingOutputs.append(.init(producer: producer, reason: .noArtifact))
        }
    }

    /// Whether `action` is `archive`, `build`, or a custom action that runs one, at any depth.
    static func isProducer(
        action: String,
        customActions: [String: CustomActionConfig],
        producers: Set<String> = producerActions,
        visited: Set<String> = []
    ) -> Bool {
        if producers.contains(action) { return true }
        guard let custom = customActions[action], !visited.contains(action) else { return false }
        return custom.steps.contains {
            isProducer(action: $0.action, customActions: customActions, producers: producers, visited: visited.union([action]))
        }
    }

    // MARK: - Selection

    /// The build this run sent to App Store Connect, for a later step that submits one.
    ///
    /// - Returns: `nil` when the run has no `upload` or `testflight` step so far.
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` when it is not clear which build is meant: a step failed or
    ///   was skipped, several builds were uploaded, or the step did not learn the build's ID or version.
    func uploadedBuild() throws -> (id: String, version: String)? {
        func unclear(_ reason: String) -> ShipItError {
            .invalidConfiguration(
                reason:
                    "metadata submit_for_review: \(reason) Nothing was changed. Set submit_for_review on the upload step whose build App Review should get, or submit it in App Store Connect."
            )
        }
        if let incompleteUpload {
            throw unclear(
                "\(incompleteUpload.producer.label) \(Self.describe(incompleteUpload.reason)), so this run has no new build to submit, and the one attached in App Store Connect may be an older one."
            )
        }
        guard let build = uploadedBuilds.last else { return nil }
        guard uploadedBuilds.count == 1 else {
            throw unclear(
                "this run uploaded \(uploadedBuilds.count) builds (\(uploadedBuilds.map(\.producer.label).joined(separator: ", "))).")
        }
        guard let id = build.id, let version = build.version else {
            throw unclear("\(build.producer.label) uploaded a build without waiting for its ID.")
        }
        return (id, version)
    }

    /// The artifact an upload or validation without an explicit path should use.
    ///
    /// - One AAB: that AAB. Several AABs: an error asking for `aab_path`.
    /// - No AAB and one APK: that APK. Several APKs: an error asking for `apk_path`.
    /// - Nothing reported, and a producer step ended without output: an error. A stale file from an
    ///   earlier run is never picked up silently.
    /// - Nothing reported and no producer step ran: `nil`, meaning conventional discovery.
    ///
    /// - Parameter actionName: The calling action's name, used in error messages.
    /// - Returns: The chosen artifact, or `nil` for conventional discovery.
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` for the error cases above.
    public func selection(actionName: String) throws -> Entry? {
        let bundles = artifacts.filter { $0.kind == .aab }
        if bundles.count == 1 { return bundles[0] }
        if bundles.count > 1 {
            throw ambiguity(bundles, kind: .aab, option: "aab_path", actionName: actionName)
        }

        let apks = artifacts.filter { $0.kind == .apk }
        if apks.count == 1 { return apks[0] }
        if apks.count > 1 {
            throw ambiguity(apks, kind: .apk, option: "apk_path", actionName: actionName)
        }

        guard missingOutputs.isEmpty else {
            let steps = missingOutputs.map { "\($0.producer.label) \(Self.describe($0.reason))" }
            throw ShipItError.invalidConfiguration(
                reason:
                    "\(actionName): this workflow run produced no Android artifact: \(steps.joined(separator: "; ")). "
                    + "Fix that step, or set aab_path or apk_path to upload a file built elsewhere."
            )
        }
        return nil
    }

    private func ambiguity(
        _ entries: [Entry],
        kind: AndroidArtifactKind,
        option: String,
        actionName: String
    ) -> ShipItError {
        let listed = entries.map { "\($0.producer.label): \($0.path)" }.joined(separator: "; ")
        return ShipItError.invalidConfiguration(
            reason:
                "\(actionName): this workflow run produced \(entries.count) \(kind.rawValue.uppercased())s (\(listed)). "
                + "Set \(option) to choose one."
        )
    }

    private static func describe(_ reason: MissingReason) -> String {
        switch reason {
        case .failed: return "failed"
        case .skipped: return "was skipped"
        case .noArtifact: return "reported no artifact"
        }
    }
}
