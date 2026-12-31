# Connect an agent

`gametools mcp` serves the commands to an agent, over the Model Context Protocol on standard input and output. The agent's program, called
the client here, starts it and ends it. `gametools` is inside the app: `Game Tools.app/Contents/MacOS/gametools`.

## Set up the client

The settings of a client belong to you, the person who uses it. Change them yourself: an agent should not add this server or widen its folders.

Many clients read a JSON file like this. Its name and place are in the client's own guide.

```json
{
  "mcpServers": {
    "gametools": {
      "command": "/Applications/Game Tools.app/Contents/MacOS/gametools",
      "args": ["mcp", "--project", "/Users/me/MyGame", "--allow-read", "/Users/me/Pictures/Walls"]
    }
  }
}
```

Two clients have a command for it. Everything after `--` is the line that starts the server:

```
G="/Applications/Game Tools.app/Contents/MacOS/gametools"
claude mcp add gametools -- "$G" mcp --project ~/MyGame --allow-read ~/Pictures/Walls
codex mcp add gametools -- "$G" mcp --project ~/MyGame --allow-read ~/Pictures/Walls
```

| Option | Meaning |
|---|---|
| `--project <folder>` | The project, a folder with a `project.json`. Without the option it is the folder in `CLAUDE_PROJECT_DIR`, then the one around the current folder. When there is no project, the server stops at the start and says where it looked. An agent cannot make a project: use the app or `gametools project init <folder>` |
| `--allow-read <folder>` | A folder outside the project that the agent may read, for example to import pictures. Repeat it for more folders. Without it, the agent reads only the project. It writes only inside the project |
| `--modules <a,b>` | Offers only these tools, and always the `asset`, `job` and `project` commands. Without it, all tools are there. `gametools mcp --help` lists their names |

With 40 commands or fewer, the agent sees each command as a tool of its own, such as `material_import`. With more, as when `--modules` is left
out, it gets four tools: `search`, `describe`, `run_read` and `run_write`.

## What waits for you

- **Jobs on the GPU.** The agent gets a job number at once, and the job waits. Approve it in the app, or type
  `gametools job approve <number> --project <folder>` in a terminal, which shows the job and asks for its number.
- **Removing an asset, using a file outside the project without a copy, sending an asset to a running game, undoing or redoing someone else's step
  and stopping someone else's running job.** The command is refused.
  With the project open in the app, the window then asks you, and a yes runs the command as your own action. Otherwise do it yourself.
- **Making a project, approving a job, and allowing a project to read a file outside it.** Never open to an agent.

Everything else runs at once. New files never replace old ones, and each of the agent's steps can be undone in the app.
An agent can try a command first with `"dryRun": true`, which checks everything and writes nothing.

Approval prevents accidents. It is not a security wall: a program with full access to your account could work around it.

## When something is wrong

- **The client says the server stopped.** Run the same line in a terminal: it names the folder that has no project. When it waits for input instead,
  it works. End it with Control-C.
- **`path.notAllowed`**: the file is outside the project and outside every `--allow-read` folder.
- **`project.locked`**: another program, such as a long `gametools` command in a terminal, has the project open. The app does not block the agent: it runs the
  agent's commands itself.
- **`project.busy`**: earlier commands of the agent are still writing. Nothing was done, so it can simply try again.
- **`mcp.timeout`**: a command took longer than 25 seconds. It goes on. Look at `job.list` or `asset.list` before trying again.
