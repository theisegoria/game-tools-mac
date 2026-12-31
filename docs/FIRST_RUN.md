# The first ten minutes

Use a copy of the sample project. Game Tools writes changes to the project folder.
Training is optional and requires your approval.

## 1. Open the sample

**From the [Mac preview](https://github.com/theisegoria/game-tools-mac/releases)**, open the disk image. Drag **Game Tools** to **Applications** and copy **Sample** to your Desktop. Eject the disk image, launch Game Tools and choose **File → Open Project…**. Select the copy of **Sample** on your Desktop.

**From [source](../README.md#build)**, run these commands in the repository folder with a free destination for the sample.

```
cp -R Examples/Sample ~/Desktop/Sample
open -a "$PWD/build/DerivedData/Build/Products/Debug/Game Tools.app" ~/Desktop/Sample
```

You should see eight assets on the board, including a landscape, a brick material and a walking motion. [Examples](../Examples/README.md) explains how each was made.

## 2. Change something and take it back

1. Open **Brick wall**. Choose another **Preset**.
2. Press ⌘Z. The old material is back.
3. Open **Island** and change the rain in the inspector. The landscape follows. Press ⌘Z, or ⌘S to save it in the project.

A dot on a tab means unsaved edits. Closing asks before anything is lost.

## 3. Make a material of your own

Drop a photo of a wall, a floor or some fabric on the window. You can also save [this brick texture](../Examples/bricks.png) and drop it on the window. A new material appears on the board.

## 4. Export

Close the tabs, or choose **All assets** in the sidebar. Choose **Export** in the toolbar, type `generic` as the profile and choose **Run**. The files are in the project's
`Exports` folder. Each asset has a note there that says what it was made from. Room, Elbow and Blocks are left out: they are setups, and a game gets the bake or
training made from them.

Nothing is ever replaced. For a second export, choose another name.

## 5. Bake some voxels

Press ⌘K, type "octree" and choose "Bake a project into a .svo octree". Choose **Blocks** and run it. This runs on the CPU and takes a few seconds.
Open **Jobs** at the bottom of the window to follow it. The finished bake is a new asset.

## 6. Train something small

1. Open **Brick wall** and choose **Neural Texture** under **Make from this** in the inspector.
2. For **Training**, choose **Quick look**, then **Train**.
3. The job waits. It says how long it may use the GPU and how much disk it needs. Choose **Approve**, or **Decline** to stop here.
4. When it is done, choose **Compare with the Original**.

Every training asks first, whoever started it.

## 7. The same in a terminal

`gametools` is inside the app and runs the same commands. With the project open in the window, each step shows there at once.

```
G="/Applications/Game Tools.app/Contents/MacOS/gametools"
"$G" asset list --project ~/Desktop/Sample
"$G" terrain set Island rain 0.5 --project ~/Desktop/Sample
"$G" project undo --project ~/Desktop/Sample
"$G" texture scan "Brick wall" --project ~/Desktop/Sample
"$G" project export --profile generic --name Terminal --project ~/Desktop/Sample
```

For a local Debug build, set `G="$PWD/build/DerivedData/Build/Products/Debug/Game Tools.app/Contents/MacOS/gametools"` in the repository folder instead. Add `--dry-run` to check a command without changing anything, and `--help` to see what it takes.

## Next

- A page for each tool: [material](help/material.md), [texture](help/texture.md), [haptics](help/haptic.md), [terrain](help/terrain.md), [light](help/light.md),
  [skin](help/skin.md), [voxels](help/voxel.md), [motion](help/motion.md), [face](help/face.md), [cloth](help/cloth.md).
- A project of your own: **New Project…** in the app, or `"$G" project init ~/Desktop/MyGame`.
- [Connect an agent](CONNECT.md), such as Claude Code.

Done? Move `~/Desktop/Sample` to the Trash.
