import Testing

@testable import ShipItKit

@Suite("Workflow planning")
struct WorkflowPlanTests {
    @Test(
        "Unknown steps and invalid conditions stop planning",
        arguments: [
            WorkflowStepConfig(action: "nonexistent"),
            WorkflowStepConfig(action: "notify", when: "{{version_chagned}}"),
        ])
    func invalidSteps(step: WorkflowStepConfig) async {
        let config = ResolvedConfig(workflows: ["example": .init(steps: [step])])
        await #expect(throws: ShipItError.self) {
            _ = try await WorkflowPlan(named: "example", config: config)
        }
    }

    @Test("An empty workflow is not executable")
    func emptyWorkflow() async {
        let config = ResolvedConfig(workflows: ["example": .init(steps: [])])
        await #expect(throws: ShipItError.self) {
            _ = try await WorkflowPlan(named: "example", config: config)
        }
    }
}

extension WorkflowPlanTests {
    @Test func catalogCoversAvailableActions() {
        for action in builtInActionDescriptors() {
            #expect(ActionOutputs.fields[action.name]?.isEmpty == false)
            #expect(!ActionCapabilities(action.name).effects.contains("unknown"))
        }
    }

    @Test func stepOutputsPreserveTypes() throws {
        var outputs = StepOutputs()
        #expect(throws: ShipItError.self) { try outputs.resolve(.string("{{steps.first.sent}}")) }
        try outputs.declare("first", action: "notify")
        #expect(throws: ShipItError.self) { try outputs.declare("first", action: "notify") }
        outputs.record("first", result: .init(action: "notify", status: "success", payload: .object(["sent": .bool(true)])))
        #expect(try outputs.resolve(.array([.string("{{steps.first.sent}}")])) == .array([.bool(true)]))
        #expect(throws: ShipItError.self) { try outputs.resolve(.string("prefix {{steps.first.sent}}")) }
        #expect(throws: ShipItError.self) { try outputs.resolve(.string("{{steps.first.unknown}}")) }
    }

    @Test func resumeRequiresSameRevisionAndLocalSteps() async throws {
        for action in ["swiftlint", "coverage", "notify"] {
            let step = WorkflowStepConfig(
                action: action, options: action == "coverage" ? .object(["xcresult_path": .string("Tests.xcresult")]) : nil)
            let config = ResolvedConfig(workflows: ["checks": .init(steps: [step, step])])
            let plan = try await WorkflowPlan(named: "checks", config: config)
            let record = WorkflowRun(
                id: "example", workflow: "checks", revision: "original", started: "2026-01-01T00:00:00.000Z",
                fingerprint: try WorkflowRun.fingerprint(config: config, name: "checks"),
                steps: [.init(action: action, status: "success", payload: nil), .init(action: action, status: "failure", payload: nil)],
                status: "failure", resumedFrom: nil)
            #expect(throws: ShipItError.self) { try record.resumeIndex(plan: plan, config: config, revision: "changed") }
            if action == "swiftlint" {
                #expect(try record.resumeIndex(plan: plan, config: config, revision: "original") == 1)
            } else {
                #expect(throws: ShipItError.self) { try record.resumeIndex(plan: plan, config: config, revision: "original") }
            }
        }
    }
}
