#if os(macOS)
import Testing

@testable import ShipItCLI
@testable import ShipItKit

@Suite("MetadataCommand")
struct MetadataCommandTests {

    @Test("--pull --push parses but fails plan resolution")
    func pullAndPushFailResolution() throws {
        let command = try MetadataCommand.parse(["--pull", "--push"])
        #expect(throws: ShipItError.self) {
            try MetadataPlan.resolve(options: command.makeOptions(), config: ResolvedConfig())
        }
    }

    @Test("--push --submit-for-review resolves to a push with submission")
    func pushWithSubmission() throws {
        let command = try MetadataCommand.parse(["--push", "--submit-for-review"])
        let plan = try MetadataPlan.resolve(options: command.makeOptions(), config: ResolvedConfig())
        #expect(plan.operation == .push)
        #expect(plan.submitForReview)
    }

    @Test("no flags resolves to a pull")
    func defaultsToPull() throws {
        let command = try MetadataCommand.parse([])
        let plan = try MetadataPlan.resolve(options: command.makeOptions(), config: ResolvedConfig())
        #expect(plan.operation == .pull)
    }
}
#endif
