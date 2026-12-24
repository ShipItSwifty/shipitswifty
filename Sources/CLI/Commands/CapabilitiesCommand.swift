import ArgumentParser
import MobileCore
import ShipItKit

struct CapabilitiesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "capabilities", abstract: "Discover actions available on this host without loading a project")
    @OptionGroup var global: GlobalOptions

    func run() async throws {
        let actions = builtInActionDescriptors().sorted { $0.name < $1.name }.filter { action in
            guard let platform = global.platform else { return true }
            return action.platforms?.contains(platform) ?? true
        }
        if global.output == .human {
            let formatter = makeHumanFormatter(global: global)
            for action in actions { formatter.printKV(action.name, action.description) }
            return
        }
        let entries: [JSONValue] = actions.map { action in
            .object([
                "name": .string(action.name),
                "platforms": .array((action.platforms ?? Set(Platform.allCases)).map(\.rawValue).sorted().map(JSONValue.string)),
                "capabilities": ActionCapabilities(action.name).json,
                "results": .object((ActionOutputs.fields[action.name] ?? [:]).mapValues(JSONValue.string)),
            ])
        }
        let payload = JSONValue.object([
            "version": .int(1), "sessionVersion": .string(AISessionBuilder.contractVersion),
            "actions": .array(entries),
        ])
        print(try JSONReporter().encode(ActionResultEnvelope(action: "capabilities", status: "success", payload: payload)))
    }
}

struct PlanCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "plan", abstract: "Validate a workflow and inspect its effects without executing it")
    @OptionGroup var global: GlobalOptions
    @Argument var workflow: String

    func run() async throws {
        var run = RunCommand()
        run.global = global
        run.events = false
        run.operation = "plan"
        run.global.dryRun = true
        run.workflow = workflow
        try await run.run()
    }
}
