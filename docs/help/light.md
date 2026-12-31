# Neural Light Studio

Bakes the indirect light of a small scene into a small neural field, split into light layers that a game can mix while it runs.

## Start

1. Open Room in the sample project. To make your own, press ⌘K and search for "Make a light project".
2. In **Scene**, set the lamps and their strength.
3. Choose **Train**, then **Start Run**. The bake waits in **Jobs** below: choose **Approve**.
4. When it is done, open **Compare** to see the field beside the reference.
5. Export the finished bake, which is an asset of its own.

## The window

- **Scene:** the geometry, the lamps and the light layers. **Import Lights…** reads lamps from a glTF file.
- **Sample:** how many rays and points the bake uses, and whether Metal or the CPU traces the reference.
- **Train:** the bake's settings and its error.
- **Compare:** reference, neural field, light probes and error. **Show leak set** marks points where a wall blocks part of the light.
- **Export:** what a game gets.
- **Door:** a study of the built-in room with a hinged door. Make its bake with `light bake --what door`.

## Export

- `nlight`: the field, which a game loads, with the names of its layers.
- `folder`: the field with its decoders and reports.
- **Send to Game** sends the newest bake.

## Limits

- Scenes are `.gltf` files with embedded buffers.
- A stopped bake is lost. It can't be resumed.
- The error is measured against the tool's own reference, on points kept out of training.
- **Geometry states** are edited here, but baked with `light bake --what states`.
- A door study has no single field for a game.
