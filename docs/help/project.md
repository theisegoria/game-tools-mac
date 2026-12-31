# The project window

The board shows every asset of the project. An arrow leads from an asset to what was made from it.

- **Look around.** The slider changes the size of the cards, Filter and Order choose what you see. Rest the pointer on a card to play it. Press Space for a large picture, and the arrow keys for the next one.
- **Open.** Click a card. Its studio opens in a tab.
- **Out of date.** A source has changed since the asset was made. Its card says so.

## Rebuild All

**File > Rebuild All…** lists everything that is out of date, sources first, with the time and disk space it may need. Clear the ones you want to leave, then rebuild.
Each asset is made again in its place, with the settings it was made with. Edits you made to it by hand are replaced. Undo brings them back.
Every training still asks you first.

## Compare

**File > Compare With…** shows two assets side by side, or in one picture with a divider you can drag. Below are the settings that differ and, for a neural texture and its material, how close the two are.

## Variations

**File > Make Variations…** changes one or two settings in steps and makes a picture of each result. Choose the ones you like: they become new assets. The original stays as it is.
It works for materials, terrain and haptics.

## Versions

**File > Versions…** gives the present state of an asset a name, such as "Before the client call". Go back to it at any time; Undo returns to the state before.
Versions stay on this Mac, in the project's `.gametools` folder. They are not in Git.

## Captures from an iPhone

Drop a capture on the window, or use **File > Import…**. It takes files from Ground Scan, Light Reference, Face Capture, Motion Capture, Voxel Scan and Material Capture.
A face capture brings its sound. The recorded face movement is not imported yet.

To pair an iPhone, see **Settings > iPhone**. It is off until you turn it on. [How the connection works](../PHONE_LINK.md).
