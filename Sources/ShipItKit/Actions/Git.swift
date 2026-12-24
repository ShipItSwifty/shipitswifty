import Foundation
import GitCLIKit
import Logging
import SwiftyShell

/// Performs Git operations via SwiftyShell.
///
/// Supports status checks, committing version bumps, tagging releases,
/// and pushing to remote. A commit holds only the named files, and a push sends only the
/// tags this workflow created, so nothing else in the checkout is published by accident.
///
/// ## Usage
/// ```swift
/// let result = try await GitAction().run(
///     with: .init(operation: .ensureClean),
///     context: context
/// )
/// ```
public struct GitAction: Action {
    public static let name = "git"
    public static let description = "Git operations — status checks, tagging, committing"

    private let logger = Logger.forType(subsystem: "ShipItSwifty", GitAction.self)

    /// Creates a `GitAction`.
    public init() {}

    /// Git operations.
    public enum GitOperation: String, Codable, Sendable {
        /// Fail if the working tree is not clean.
        case ensureClean
        /// Create an annotated git tag.
        case tag
        /// Commit `paths`, or the files that earlier `version` steps in the workflow wrote.
        case commit
        /// Push the current commit, and optionally the tags this workflow created.
        case push
        /// Get the latest git log.
        case log
        /// Get the current commit hash.
        case hash
    }

    /// Configuration for the git action.
    public struct Options: Codable, Sendable {
        /// Operation to perform.
        public var operation: GitOperation

        /// Tag name (for `tag`), or the one tag to push (for `push` with `pushTags`).
        public var tagName: String?

        /// Tag message (for annotated tags).
        public var tagMessage: String?

        /// Commit message (for `commit` operation).
        public var commitMessage: String?

        /// Files to commit (for `commit` operation), relative to the working directory. Changes to other files,
        /// staged or not, stay out of the commit. Default: the files earlier `version` steps wrote.
        public var paths: [String]?

        /// Remote name (for `push` operation, default: `origin`).
        public var remote: String?

        /// Remote branch to push to (for `push` operation). Needed on a detached HEAD, which is what most CI
        /// checkouts have. Default: the current branch.
        public var branch: String?

        /// Whether to also push the tags this workflow created, or `tagName`. Other local tags are never pushed.
        public var pushTags: Bool?

        /// Creates `Options` for the git action.
        ///
        /// - Parameter operation: The git operation to perform.
        /// - Parameter tagName: Tag name (for `tag` operation).
        /// - Parameter tagMessage: Message for an annotated tag.
        /// - Parameter commitMessage: Commit message (for `commit` operation).
        /// - Parameter paths: Files to commit (default: the files earlier `version` steps wrote).
        /// - Parameter remote: Remote name for `push` (default: `origin`).
        /// - Parameter branch: Remote branch for `push` (default: the current branch).
        /// - Parameter pushTags: Whether to also push the tags this workflow created.
        public init(
            operation: GitOperation = .ensureClean,
            tagName: String? = nil,
            tagMessage: String? = nil,
            commitMessage: String? = nil,
            paths: [String]? = nil,
            remote: String? = nil,
            branch: String? = nil,
            pushTags: Bool? = nil
        ) {
            self.operation = operation
            self.tagName = tagName
            self.tagMessage = tagMessage
            self.commitMessage = commitMessage
            self.paths = paths
            self.remote = remote
            self.branch = branch
            self.pushTags = pushTags
        }
    }

    /// Result of a git operation.
    public struct Result: Codable, Sendable {
        /// Output from the git command.
        public let output: String

        /// Whether the working tree is clean (for `ensureClean`).
        public let isClean: Bool?

        /// The tag that was created (for `tag`).
        public let tagName: String?

        /// Creates a `Result`.
        public init(output: String, isClean: Bool? = nil, tagName: String? = nil) {
            self.output = output
            self.isClean = isClean
            self.tagName = tagName
        }
    }

    public func run(with options: Options, context: ActionContext) async throws -> Result {
        logger.info("Git operation: \(options.operation.rawValue)")

        switch options.operation {
        case .ensureClean:
            return try await ensureClean(context: context)
        case .tag:
            return try await createTag(options: options, context: context)
        case .commit:
            return try await createCommit(options: options, context: context)
        case .push:
            return try await push(options: options, context: context)
        case .log:
            return try await getLog(context: context)
        case .hash:
            return try await getHash(context: context)
        }
    }

    // MARK: - Operations

    private func ensureClean(context: ActionContext) async throws -> Result {
        // `git status --porcelain` exits 0 on both clean and dirty trees;
        // stdout is empty only when the tree is clean.
        let output = try await GitCLI(context: context.shell).status(porcelain: true).run()
        let isClean = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if !isClean {
            throw ShipItError.invalidConfiguration(
                reason: "Working tree is not clean. Commit or stash changes before proceeding.\n\(output.stdout)"
            )
        }

        logger.info("Git working tree is clean")
        return Result(output: output.stdout, isClean: true)
    }

    private func createTag(options: Options, context: ActionContext) async throws -> Result {
        guard let tagName = options.tagName else {
            throw ShipItError.invalidConfiguration(reason: "git tag requires a tag name. Set tag_name in the workflow step options.")
        }

        let message = options.tagMessage ?? tagName
        logger.info("Creating git tag: \(tagName)")

        // Command.run() throws ShellError.exitFailure on non-zero exit.
        let output = try await GitCLI(context: context.shell)
            .tag(name: tagName, message: message, annotate: true)
            .run()
        return Result(output: output.stdout, tagName: tagName)
    }

    private func createCommit(options: Options, context: ActionContext) async throws -> Result {
        guard let message = options.commitMessage else {
            throw ShipItError.invalidConfiguration(
                reason: "git commit requires a commit message. Set commit_message in the workflow step options.")
        }

        let paths = options.paths ?? context.artifactLedger?.versionFiles ?? []
        guard !paths.isEmpty else {
            throw ShipItError.invalidConfiguration(
                reason: "git commit has nothing to commit: no earlier version step changed a file. "
                    + "Set paths in the workflow step options to the files to commit.")
        }

        logger.info("Creating git commit of \(paths.count) path(s): \(message)")

        let git = GitCLI(context: context.shell)
        let operands = ["--"] + paths
        _ = try await git.add().trailingArguments(operands).run()
        let commitOutput = try await git.commit(message: message).trailingArguments(operands).run()
        return Result(output: commitOutput.stdout)
    }

    private func push(options: Options, context: ActionContext) async throws -> Result {
        let remote = options.remote ?? "origin"
        logger.info("Pushing to \(ArgumentRedactor().sanitize(remote))")

        let git = GitCLI(context: context.shell)
        let tags = try tagsToPush(options: options, context: context)
        if options.branch == nil {
            let head = try await git.revParse("--abbrev-ref").trailingArguments(["HEAD"]).run()
            guard head.stdout.trimmingCharacters(in: .whitespacesAndNewlines) != "HEAD" else {
                throw ShipItError.invalidConfiguration(
                    reason: "git push has no branch to push: the checkout is on a detached HEAD, as in most CI jobs. "
                        + "Set branch in the push step options to the remote branch, or check out a branch first.")
            }
        }
        let pushOutput = try await git.push(remote: remote, branch: options.branch.map { "HEAD:refs/heads/\($0)" }).run()

        for tag in tags {
            _ = try await git.push(remote: remote, branch: "refs/tags/\(tag)").run()
        }

        return Result(output: pushOutput.stdout)
    }

    private func tagsToPush(options: Options, context: ActionContext) throws -> [String] {
        guard options.pushTags == true else { return [] }
        if let tag = options.tagName { return [tag] }
        let ledger = context.artifactLedger
        let tags = ledger?.tags ?? []
        guard tags.isEmpty else { return tags }
        // A tag step gated on `{{version_changed}}` is skipped on purpose for a build-only bump.
        guard ledger?.hasIncompleteGitStep == true else {
            throw ShipItError.invalidConfiguration(
                reason: "git push with push_tags has no tag to push: no earlier step in this workflow created one. "
                    + "Set tag_name in the push step options, or remove push_tags.")
        }
        logger.info("No tag was created in this workflow; pushing commits only")
        return []
    }

    private func getLog(context: ActionContext) async throws -> Result {
        let output = try await GitCLI(context: context.shell).log(oneline: true, maxCount: 20).run()
        return Result(output: output.stdout)
    }

    private func getHash(context: ActionContext) async throws -> Result {
        let output = try await GitCLI(context: context.shell).revParse("HEAD").run()
        return Result(output: output.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
