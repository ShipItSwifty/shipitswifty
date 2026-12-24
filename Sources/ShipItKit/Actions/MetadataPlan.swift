import Foundation

/// The resolved direction and settings of one App Store metadata run.
///
/// One function decides pull or push for the CLI preview, the workflow action and validation, so a
/// write never happens without an affirmative `push`.
public struct MetadataPlan: Codable, Sendable, Equatable {
    /// Whether the run downloads or uploads metadata.
    public enum Operation: String, Codable, Sendable, Equatable {
        case pull
        case push
    }

    /// The chosen direction.
    public let operation: Operation

    /// The metadata directory the run reads from or writes to.
    public let directory: String

    /// Whether to submit for App Review after pushing. Always `false` for a pull.
    public let submitForReview: Bool

    /// Whether to release automatically after approval. Always `false` for a pull.
    public let automaticRelease: Bool

    /// Whether to use a phased release. Always `false` for a pull.
    public let phasedRelease: Bool

    /// Creates a plan.
    public init(
        operation: Operation,
        directory: String,
        submitForReview: Bool,
        automaticRelease: Bool,
        phasedRelease: Bool
    ) {
        self.operation = operation
        self.directory = directory
        self.submitForReview = submitForReview
        self.automaticRelease = automaticRelease
        self.phasedRelease = phasedRelease
    }

    /// Decides the direction from the optional `pull` and `push` flags.
    ///
    /// Returns `nil` for the operation when the flags are contradictory or select nothing; use
    /// ``directionError(pull:push:submitForReview:)`` for the reason.
    public static func direction(pull: Bool?, push: Bool?) -> Operation? {
        switch (pull, push) {
        case (true, true):
            return nil
        case (_, true):
            return .push
        case (false, _):
            return nil
        default:
            return .pull
        }
    }

    /// The reason the flags cannot be resolved, or `nil` when they can.
    public static func directionError(pull: Bool?, push: Bool?, submitForReview: Bool?) -> String? {
        if pull == true && push == true {
            return "Metadata pull and push are mutually exclusive. Set only one of them."
        }
        if pull == false && push != true && push != false {
            return "Metadata pull is false and push is not set, so nothing is selected. Set push: true to upload."
        }
        if pull == false && push == false {
            return "Metadata pull and push are both false, so nothing is selected. Set push: true to upload."
        }
        if direction(pull: pull, push: push) == .pull && submitForReview == true {
            return "Metadata submit_for_review only applies to a push. Set push: true or remove submit_for_review."
        }
        return nil
    }

    /// Resolves the plan from the action's optional flags and the resolved configuration.
    ///
    /// A push submits for review only when `submitForReview` is `true`. `metadata.submit_for_review` in the Shipfile
    /// applies to `upload`: a metadata push often runs before the new build exists.
    ///
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` when the flags are contradictory, select
    ///   nothing, or ask for submission on a pull. Nothing is sent to the network before this returns.
    public static func resolve(
        pull: Bool?,
        push: Bool?,
        directory: String?,
        submitForReview: Bool?,
        automaticRelease: Bool?,
        phasedRelease: Bool?,
        config: ResolvedConfig
    ) throws -> MetadataPlan {
        if let reason = directionError(pull: pull, push: push, submitForReview: submitForReview) {
            throw ShipItError.invalidConfiguration(reason: reason)
        }
        let resolvedDirectory = directory ?? config.metadataDirectory
        guard direction(pull: pull, push: push) == .push else {
            return MetadataPlan(
                operation: .pull,
                directory: resolvedDirectory,
                submitForReview: false,
                automaticRelease: false,
                phasedRelease: false
            )
        }
        return MetadataPlan(
            operation: .push,
            directory: resolvedDirectory,
            submitForReview: submitForReview ?? false,
            automaticRelease: automaticRelease ?? config.automaticRelease,
            phasedRelease: phasedRelease ?? config.phasedRelease
        )
    }
}

#if os(macOS)
extension MetadataPlan {
    /// Resolves the plan from the action's options and the resolved configuration.
    public static func resolve(options: MetadataAction.Options, config: ResolvedConfig) throws -> MetadataPlan {
        try resolve(
            pull: options.pull,
            push: options.push,
            directory: options.directory,
            submitForReview: options.submitForReview,
            automaticRelease: options.automaticRelease,
            phasedRelease: options.phasedRelease,
            config: config
        )
    }
}
#endif
