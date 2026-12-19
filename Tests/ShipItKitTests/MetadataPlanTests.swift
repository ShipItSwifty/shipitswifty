import Testing

@testable import ShipItKit

@Suite("MetadataPlan")
struct MetadataPlanTests {
    private let optionalFlags: [Bool?] = [nil, true, false]

    private func resolve(
        pull: Bool?,
        push: Bool?,
        submit: Bool? = nil,
        config: ResolvedConfig = ResolvedConfig()
    ) throws -> MetadataPlan {
        try MetadataPlan.resolve(
            pull: pull,
            push: push,
            directory: nil,
            submitForReview: submit,
            automaticRelease: nil,
            phasedRelease: nil,
            config: config
        )
    }

    private func expected(pull: Bool?, push: Bool?) -> MetadataPlan.Operation? {
        switch (pull, push) {
        case (true, true): return nil
        case (_, true): return .push
        case (false, _): return nil
        default: return .pull
        }
    }

    @Test("all nine pull/push combinations resolve per the table")
    func directionTable() {
        for pull in optionalFlags {
            for push in optionalFlags {
                let plan = try? resolve(pull: pull, push: push)
                #expect(
                    plan?.operation == expected(pull: pull, push: push), "pull=\(String(describing: pull)) push=\(String(describing: push))"
                )
            }
        }
    }

    @Test("explicit submission on a pull result is an error, inherited is ignored")
    func submissionOnPull() throws {
        for pull in optionalFlags {
            for push in optionalFlags where expected(pull: pull, push: push) == .pull {
                #expect(throws: ShipItError.self) { try resolve(pull: pull, push: push, submit: true) }
                let plan = try resolve(pull: pull, push: push, submit: nil, config: ResolvedConfig(submitForReview: true))
                #expect(plan.operation == .pull)
                #expect(plan.submitForReview == false)
            }
        }
    }

    @Test("push uses the option, then the config, for review fields")
    func pushReviewFields() throws {
        let inherited = try resolve(pull: nil, push: true, config: ResolvedConfig(submitForReview: true))
        #expect(inherited.submitForReview)
        let overridden = try resolve(pull: nil, push: true, submit: false, config: ResolvedConfig(submitForReview: true))
        #expect(overridden.submitForReview == false)
        let explicit = try resolve(pull: nil, push: true, submit: true)
        #expect(explicit.submitForReview)
    }

    @Test("the directory falls back to the configured one")
    func directoryFallback() throws {
        let plan = try resolve(pull: nil, push: nil, config: ResolvedConfig(metadataDirectory: "./store"))
        #expect(plan.directory == "./store")
    }
}
