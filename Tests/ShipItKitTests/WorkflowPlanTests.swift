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
