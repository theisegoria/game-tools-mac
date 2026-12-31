import Foundation
import GTCore
import Testing
@testable import GTApp

/// Every command of the real list has its place in the app, the help, MCP and docs/COMMANDS.md.
/// One that is left out on purpose is listed here with the reason. A line that is no longer true fails as well.
@Suite @MainActor struct CommandCoverageTests {
    private let commands = AppState.registry.commands

    /// The Commands menu shows the same commands as Command-K, sorted by tool. These have a place of their own.
    @Test func inTheApp() async throws {
        let elsewhere = ["project.init": "File > New Project…, because a window opens for the new project"]
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let listed = Set(session.model.commands.map(\.name))
        await session.close()
        check(listed, elsewhere, "in Command-K")
        let registry = AppState.registry
        check(Set(registry.modules.flatMap { registry.menu(of: $0.descriptor.id) }.map(\.name)), elsewhere, "in the Commands menu")
    }

    @Test func inTheHelp() {
        let help = HelpText(registry: AppState.registry), overview = help.overview()
        let listed = commands.map(\.name).filter { name in
            let words = name.split(separator: ".").map(String.init)
            return overview.contains("\n  \(words.joined(separator: " ")) ") && (try? help.page(words))?.hasPrefix("gametools \(words.joined(separator: " "))") == true
        }
        check(Set(listed), [:], "in the help")
    }

    @Test func forAgents() {
        let personOnly = ["project.init": "A person decides where a project is made", "job.approve": "Only a person may approve a job",
                          "asset.allow": "Only a person may let a project read a file outside it"]
        let server = MCPServer(registry: AppState.registry) { name, _ in CommandAnswer(command: name, output: CommandOutput()) }
        check(Set(server.offered.map(\.name)), personOnly, "in MCP")
        #expect(server.problems() == [])
    }

    @Test func inTheDocument() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../docs/COMMANDS.md").standardizedFileURL
        let titles = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").filter { $0.hasPrefix("### ") }.map { String($0.dropFirst(4)) }
        check(Set(titles), [:], "in docs/COMMANDS.md. Run script/cli_check_docs.sh --write")
        let gone = Set(titles).subtracting(commands.map(\.name)).sorted()
        #expect(gone.isEmpty, "docs/COMMANDS.md has commands that are gone: \(gone.joined(separator: ", "))")
    }

    private func check(_ listed: Set<String>, _ leftOut: [String: String], _ place: String, _ line: SourceLocation = #_sourceLocation) {
        for name in commands.map(\.name) where !listed.contains(name) && leftOut[name] == nil { Issue.record(Gap("\(name) is not \(place)"), sourceLocation: line) }
        for (name, reason) in leftOut where listed.contains(name) || AppState.registry.command(name) == nil {
            Issue.record(Gap("\(name) is no longer left out, so its line can go: \(reason)"), sourceLocation: line)
        }
    }
}

/// An error, because script/build.sh prints only the first line of an issue, and only an error's text is on it.
private struct Gap: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}
