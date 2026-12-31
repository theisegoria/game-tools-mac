# Adding a tool

A tool has a module in `Sources/GTModules/<Tool>Module`, an editor in `Sources/GTEditors/<Tool>Editor` and targets in
`targets/<tool>.yml` (copy `targets/light.yml`). To put it into the command line and the app, add to:

1. `project.yml`: the file `targets/<tool>.yml`. `tools.lock.json`: `linked` and the version.
2. `targets/gametools.yml`, template `Tools`: the module and its kits. The command line, the app and its tests share this list.
   Folders with C modules go in its `SWIFT_INCLUDE_PATHS`; a second template with the same setting would replace the first.
3. `targets/app.yml`: the editor in template `Editors`, `<Tool>EditorResources` in `GameToolsApp`, and one line for each file type
   under `UTImportedTypeDeclarations`. XcodeGen writes Info.plist from it.
4. `Sources/gametools/Tools.swift`: the module, and text fields that sound like a path (`<tool>.export.name`) in `plainText`.
5. `Sources/App/Kit/EditorCatalog.swift`: `registerStudio(kind:_:)` in `standard()`, and `extension <Tool>EditorHost: StudioHost`
   at the end. An editor that starts jobs also gives its `product`, `onMake` and `results` (as Light does) or `finished` (as Motion does).
   A project that is a folder also needs its own `write` (as Cloth does).
   Its target also compiles `Sources/GTEditors/Shared` and, for a tool with the common kind of document, `SharedStudio`, and leaves out the
   tool's own `GameLinkButton.swift`. Then the tool's Send to Game and its exports for a game ask the app. `GameExports.swift` in the
   editor's folder says for each save panel of the tool what it is for; `StudioPanelTests` fails when one is missing. What a game gets
   from a finished job and not from the project is in `GameProduct` in `Sources/App/Kit/StudioRequests.swift`. A loop that plays
   something takes its pauses from `PreviewPace`, by a build rule (as Haptic does).
   A studio's columns may ask for at most 760 points together (`OwnRoom.least` in `Sources/GTShell/Workspace.swift`). A wider studio must
   raise that number, otherwise AppKit can end the app.
6. `script/app_text.xcfilelist`: `<tool>_text.py`, the tool's own catalog, then the editor's `Text.xcstrings`. The build stops when
   two catalogs translate one key differently. `script/notices.xcfilelist`: the tool's NOTICE and THIRD_PARTY_NOTICES.md.

In the module:
- A command finds its asset with `project.asset(_:kinds:)`, which takes an id or a name and gives the asset, its path and its state. A name only has to be
  unique within one kind, so a material and a texture may both be called Brick. It refuses a file outside the project that no person on this Mac allowed.
  Never use `asset.path` to read. A command that starts a job asks `project.isTaken(_:kind:)` first.
- Pictures go through `PreviewFiles.save`, which keeps only the newest ones. `PreviewPicture` draws
  triangles without a window or a GPU.
- An export writes its origin file with `originNote(…)`, whose sources come from `asset.originSource(sha256:)`. `Rights` holds whose content it is: `create`
  has the fields of `Rights.fields(_:)`, and the settings of a job and of every later change keep them.
- An exporter for project.export says with `DataConvention` which axis is up, the unit and the direction of the normals, for formats that don't say it
  themselves. Leave it out for glTF and USD. Never change the tool's format to fit a profile.
- `<tool>.set` calls `UnknownFields.check` before it saves, so that nothing a newer version of the tool wrote is lost.
- A run puts its main result on disk first. What it writes after that goes through `JobExtras`: a stop or an error there gives a warning, not a lost run.

Then:
- `script/build.sh gametools && script/cli_check_docs.sh --write` updates `docs/COMMANDS.md`.
- `script/build.sh AppTests test` fails when a command, field or license note has no Japanese text, or a notice is left out.
  For text in the app's own views: `python3 script/merge_strings.py --missing build/DerivedData --list script/app_text.xcfilelist`.
  An error or warning without a Japanese text fails it too: `python3 script/error_texts.py --write` adds it to `Errors.xcstrings`; fill in `ja`.
- `Tests/ModuleTestSupport` has checks for every tool: `checkOrigin` for its exports and `checkUnknownFields` for its sample files.
- After a person starts the app, read the startup time as described in `Sources/App/Kit/LaunchTime.swift`.
