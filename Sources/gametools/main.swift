import Foundation
import GTCore

ProgramOutput.holdClosedStreams()
let registry = Tools.registry
let executable = (Bundle.main.executableURL ?? URL(filePath: CommandLine.arguments[0])).resolvingSymlinksInPath()

let hooks = CommandLineTool.Hooks(
    out: { ProgramOutput.write($0) },
    err: { ProgramOutput.message($0) },
    ask: { Terminal.ask($0) },
    worker: { await Worker.run(jobFolder: $0, runners: $1) },
    mcp: { host, allowRead, modules in
        let server = MCPServer(registry: registry, allowRead: allowRead, modules: modules, project: host.project) { name, input in
            let (input, dryRun) = MCPServer.splitDryRun(input)
            return await host.execute(name, input: input, caller: .agent, dryRun: dryRun)
        }
        await server.serve(input: .standardInput, output: .standardOutput)
        return 0
    })

exit(await CommandLineTool(registry: registry, executable: executable, plainText: Tools.plainText, hooks: hooks).run(Array(CommandLine.arguments.dropFirst())))
