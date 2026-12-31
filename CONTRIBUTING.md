# Contributing

Bug reports, fixes and small improvements are welcome. For a new tool or a large change, please open an issue first.

## Build

Follow [Build in the README](README.md#build). The ten tools are repositories of their own, in folders beside this one. `tools.lock.json` pins the commit of each.
A fault in a tool's own window or file format belongs in that tool's repository. This one never changes their files; it patches copies during the build.

- `script/build.sh <scheme>` builds one scheme. The full log is in `build/logs`.
- Builds and tests take turns through `script/locked.sh`, and it stops below 10 GB of free space.
- Don't edit `GameTools.xcodeproj`. XcodeGen writes it from `project.yml` and `targets/*.yml`.

## Test

```
script/locked.sh script/test.sh                # the core, without the tools
script/build.sh AppTests test                  # the app
script/build.sh TerrainModuleTests test        # one tool's commands
script/build.sh TerrainEditorTests test        # one tool's window
script/acceptance.py <path of gametools>       # the command line and MCP server from outside
```

Run the core and the app's tests, and those of each tool you touched. A fix needs a test that fails without it. Say in the pull request what you ran and what you did not.
[docs/CHECK_BY_HAND.md](docs/CHECK_BY_HAND.md) lists what only a person can see.

## Pinned files

| File | How to change it |
|---|---|
| `tools.lock.json` | Only together with a tool commit that is public. `script/check_lock.py` shows differences |
| `docs/COMMANDS.md` | Made by `gametools`. `script/build.sh gametools && script/cli_check_docs.sh --write` |
| `GameTools.xcodeproj` | Made by XcodeGen on each build |
| `Examples/Sample` | Open a copy, never the folder itself: the app saves into it |

## Style

- Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) first. For a tool, read [docs/ADDING_A_TOOL.md](docs/ADDING_A_TOOL.md).
- Swift 6 and Apple's frameworks only. No package from outside this family of tools.
- The core never imports a tool, and the command line never imports an editor.
- Every action is a command, so that the window, the command line and agents do the same.
- Nothing replaces an existing file. What can't be undone, or uses the GPU, asks a person.
- Short code and plain words. A comment says why, not what.

## Text and Japanese

The app is in English and Japanese. Text in our own views goes into `Sources/App/Resources/Localizable.xcstrings`, and errors into `Errors.xcstrings` beside it.
A tool's text comes from the tool's own catalog and is merged during the build, which stops when two catalogs translate one key differently.

- `script/build.sh AppTests test` fails when a command, field or license note has no Japanese text.
- `python3 script/error_texts.py --write` adds missing errors. Fill in `ja`.
- Mark new Japanese as `needs_review`. Most of it still waits for a native reader, and corrections are very welcome.

## Pictures, models, sounds and motion

Don't add an asset without saying where it came from and under which license. That includes generated pictures, models and sounds: name the generator, and check that its terms
allow sharing under this license. Prefer a small script that draws the asset. Never add model weights, captures of real people or rooms, or files from a commercial game.

Attribution must stay. The S-11 head by FaceNinja is under CC BY 4.0, and each file made with it needs its credit.

## License

By contributing you agree that your work is under the [Apache License 2.0](LICENSE). Security problems go through [SECURITY.md](SECURITY.md), not a public issue.
