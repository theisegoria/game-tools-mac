# Game Tools

**One Mac app for ten game asset tools.** Build a landscape, inspect a material, tune a walk and export the results from one project. The app includes the `gametools` command and a local MCP server.

[Mac preview](https://github.com/theisegoria/game-tools-mac/releases) · [Screenshots](docs/SCREENSHOTS.md) · [First steps](docs/FIRST_RUN.md) · [Command reference](docs/COMMANDS.md) · [MCP setup](docs/CONNECT.md) · [日本語](README.ja.md)

![The project window with the sample project](docs/pictures/board.jpg)

- **One project.** An ordinary folder. Its assets are files in the tools' own formats, and the board shows what was made from what.
- **Three ways in.** The window, the command line `gametools` and an MCP server for agents run the same commands.
- **You decide.** Every training waits for your approval, and every step in the project can be undone.
- **On your Mac.** No account, no analytics, no server. See [PRIVACY.md](PRIVACY.md).

## Install on a Mac

Use an Apple silicon Mac with macOS 27 or later.

1. Open the disk image from [Releases](https://github.com/theisegoria/game-tools-mac/releases) and drag **Game Tools** to **Applications**.
2. Copy **Sample** to your Desktop and eject the disk image.
3. In Game Tools, choose **File → Open Project…** and open the copy of **Sample**. Try **Island** for terrain, **Walk** for animation or **Blocks** for voxels.

The command line and MCP server are built in. Leave the command inside the app so it can find its resources.

The preview's commands and file formats may change. Work with copies of important projects. The iPhone companion is outside this release.

| | |
|---|---|
| ![A brick material and its maps](docs/pictures/material.jpg) | ![A landscape with rivers](docs/pictures/terrain.jpg) |

![A walk in the motion studio](docs/pictures/motion.jpg)

## The tools

[The project window](docs/help/project.md) holds them all: the board, Rebuild All, Compare, Variations and Versions.

| Tool | Makes |
|---|---|
| [Material Lab](docs/help/material.md) | Materials from one picture |
| [Neural Texture](docs/help/texture.md) | One small file in place of a material's maps |
| [Haptic Composer](docs/help/haptic.md) | Controller vibration and trigger feedback |
| [Terrain Studio](docs/help/terrain.md) | Landscapes with erosion, rivers and caves |
| [Neural Light Studio](docs/help/light.md) | Baked indirect light |
| [Neural Skin Studio](docs/help/skin.md) | Skin that keeps its volume at a joint |
| [Voxel Octree Baker](docs/help/voxel.md) | Sparse voxel octrees from meshes |
| [Neural Motion Studio](docs/help/motion.md) | Character controllers from animation clips |
| [Face Animation Studio](docs/help/face.md) | Speaking faces |
| [Neural Cloth Studio](docs/help/cloth.md) | Garments that move with a character |

## Build

You need

- a Mac with Apple silicon and macOS 27, and 10 GB of free space;
- Xcode 27 with its Metal Toolchain: `xcodebuild -downloadComponent metalToolchain`;
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.

The tools are repositories of their own. The build expects each one **beside this folder, under the exact folder name in `tools.lock.json`**, which is not the name of its repository.
This fetches all ten at the right commits, a download of about 400 MB. Run it in an empty folder:

```
git clone https://github.com/theisegoria/game-tools-mac.git
cd game-tools-mac
python3 -c '
import json
for t in json.load(open("tools.lock.json"))["tools"]:
    if t["linked"]: print(t["repository"], t["commit"], t["folder"], sep="\t")
' | while IFS=$'\t' read -r repository commit folder; do
  git clone "https://github.com/theisegoria/$repository.git" "../$folder" && git -C "../$folder" checkout --quiet "$commit"
done
script/build.sh GameToolsApp
```

The app is then `build/DerivedData/Build/Products/Debug/Game Tools.app`. It is signed only for your Mac, and no developer account is needed.

- `warning: … is at missing` means that a tool's folder is not there or has another name.
- `script/check_newest.sh --list` compares the tools on disk with the list. Without `--list` it also builds them.

**New here?** [The first ten minutes](docs/FIRST_RUN.md) go through the [sample project](Examples/README.md).

## Command line

`gametools` is inside the app. It runs the same commands as the window, also on a project that is open there.

```
G="/Applications/Game Tools.app/Contents/MacOS/gametools"
"$G" --help
"$G" asset list --project ~/Desktop/Sample
"$G" project export --profile generic --project ~/Desktop/Sample
```

Every command takes `--json` and `--dry-run`. All of them are in [docs/COMMANDS.md](docs/COMMANDS.md).

## Connect an agent

```
"$G" mcp --help
```

Point your client to the same executable with the arguments `mcp --project /path/to/Sample`. See [Connect an agent](docs/CONNECT.md) for client examples, access to folders and job approvals. When the project is open, the window shows each step and lets you undo it.

## Checks

- `script/locked.sh script/test.sh`: the core. `script/build.sh AppTests test`: the app. Each tool has tests of its own, such as `TerrainModuleTests`.
- `script/acceptance.py <path of gametools>`: the command line and the MCP server from outside.
- [docs/CHECK_BY_HAND.md](docs/CHECK_BY_HAND.md): what only a person can see. `script/measure.sh`: sizes and times.

More: [how it is built](docs/ARCHITECTURE.md), [adding a tool](docs/ADDING_A_TOOL.md), [making a release](docs/RELEASE.md),
[contributing](CONTRIBUTING.md), [reporting a security problem](SECURITY.md).

## License

Apache License 2.0, see [LICENSE](LICENSE). The app's Licenses page has the notices of every tool. The sample head S-11 is by [FaceNinja](https://faceninja.net/),
under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/): keep that credit in every file made with it.
