# Architecture

One command list drives the app, the CLI and the MCP server. `Sources/GTCore/Contract` holds the shared types.

| Part | Folder | Main types |
|---|---|---|
| Project | `GTCore/Project` | `actor ProjectStore: ProjectAccess` with `static func create(at: URL) async throws -> ProjectStore` and `static func open(at: URL) async throws -> ProjectStore`, which take the exclusive lock (`project.locked` when someone else has it), and `func close() async`. `FileHash.sha256(of: URL) throws -> String` for files and folders |
| Jobs | `GTCore/Jobs` | `actor JobCenter: JobAccess` with `init(projectRoot: URL, workerExecutable: URL)` and `func settle(into: any ProjectAccess) async throws -> [Asset]`, which adds finished results to the project. `Worker.run(jobFolder: URL, runners: [JobRunner]) async -> Int32` is the body of `gametools worker` |
| Commands | `GTCore/Commands` | `struct CommandRegistry: Sendable` with `init(modules: [any ToolModule.Type])`, `commands`, `command(_ name:)`, `modules`, `assetKinds`, `jobRunners`, and `func run(_ name: String, input: JSONValue, context: CommandContext) async -> CommandAnswer`. `struct CommandAnswer: Codable, Sendable` with `ok, command, result, outputs, job, warnings, error`. `CommandLineParser`, `HelpText`, `CommandDocument` |
| Owner socket | `GTCore/Owner` | `OwnerServer` in the app and `OwnerClient` in the CLI and MCP. A request is `OwnerRequest(command, input, caller, dryRun)` and the reply is a `CommandAnswer` |
| MCP | `GTCore/MCP` | `MCPServer(registry:allowRead:modules:execute:)`, where `execute` is `@Sendable (String, JSONValue) async -> CommandAnswer`, so it doesn't care who owns the project |
| Modules | `GTModules/<Tool>Module` | `enum <Tool>Module: ToolModule`. No UI |
| Editors | `GTEditors/<Tool>Editor` | App only. The CLI never links one |

Rules

- `GTCore` never imports a tool. The CLI never imports an editor.
- Only the process holding the project lock writes the project. With the app open, others send commands to it.
- `CommandHost` opens the project for each command of the CLI or MCP. Commands that overlap in one process share the open project: writes take
  turns, as in the app, and reading and `job.` commands don't wait for them.
- The worker never writes the project. It leaves its result in the job folder, and the owner adds it with `settle`.
- An approved job's worker starts at once and waits for the Mac-wide GPU lock itself.
- State shared across projects lives in `~/Library/Application Support/GameTools`, or in `GAMETOOLS_STATE_DIR` when set. Tests always set it. It holds the locks for GPU and CPU jobs, the open projects' sockets, `approvals`: one file for each job that may start on this Mac, good for one start, and `links`: one file for each path outside a project that this project may read. A linked file counts for nothing until a person on this Mac allowed exactly that path (`LinkApprovals`). It is outside the projects because a project can be copied or received, and must not say of itself that a person agreed.
- `.gametools/removed` keeps earlier versions and removed assets until a person empties it in the app (File > Empty Removed Items…). No command does that. The steps that need the content leave the history first.
- Nothing replaces an existing file.

Known gaps

Exports for a game normally open the form of `<tool>.export`. These have no command yet, so the studio's own save panel stays and the file goes where the person puts it:

| Studio | Export | What a command would need |
|---|---|---|
| Haptic | One pattern, trigger or drive clip; baked profiles | The format with its event or material; a list of profiles |
| Terrain | Water at one moment | The moment |
| Voxel | Ray pair, stream over an older one, recipe | The formats, and the older stream |
| Voxel | Irradiance, route maps, the boxes of one cut | One format for each |
| Skin | Preview and study poses, runtime source, point loads | One format for each |
| Face | Contact fit (`.facefit`) | One format |

## Engine profiles

A profile is a JSON file in the project's `Profiles` folder. `normalY` (`+y` or `-y`) is a person's choice and wins in every format whose normal maps can
be turned; left out, each format gets what its engine expects, so "unreal" gets `-y`:

```json
{"name": "my-unreal", "upAxis": "z", "units": "cm", "formats": {"material": ["unreal"]}, "layout": "{kind}/{name}"}
```
