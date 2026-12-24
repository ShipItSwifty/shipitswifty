import ArgumentParser
import Foundation
import ShipItKit

struct RunsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "runs", abstract: "Inspect workflow history and resume eligible checks",
        subcommands: [List.self, Show.self, Resume.self])

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List local workflow runs")
        @OptionGroup var global: GlobalOptions
        func run() throws {
            let runs = WorkflowRun.list()
            if global.output == .json {
                print(try JSONReporter().encodeAny(runs))
            } else {
                let formatter = makeHumanFormatter(global: global)
                for item in runs { formatter.printKV(item.id, "\(item.workflow)  \(item.status)") }
            }
        }
    }

    struct Show: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "show", abstract: "Inspect a run without reading raw logs")
        @OptionGroup var global: GlobalOptions
        @Argument var id: String
        func run() throws {
            do {
                let item = try WorkflowRun.load(id)
                if global.output == .json {
                    print(try JSONReporter().encodeAny(item))
                } else {
                    let formatter = makeHumanFormatter(global: global)
                    formatter.printKV(item.workflow, item.status)
                    for step in item.steps { formatter.printKV(step.action, step.status) }
                }
            } catch let error as ShipItError {
                outputError(action: "runs show", error: error, format: global.output, colorMode: global.effectiveColorMode)
                throw ExitCode(error.exitCode)
            }
        }
    }

    struct Resume: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "resume", abstract: "Retry a failed local check and its remaining steps on the same clean revision")
        @OptionGroup var global: GlobalOptions
        @Argument var id: String
        @Option(name: .long, help: "Confirm the original local check workflow") var workflow: String

        func run() async throws {
            var command = RunCommand()
            command.global = global
            command.events = false
            command.workflow = workflow
            command.resumeID = id
            try await command.run()
        }
    }
}
