# Material Lab

Makes a material from one picture: base color, height, normal, roughness, ambient occlusion and more, as separate maps.

## Start

1. Drop a photo on the project window, or choose **Import** in the toolbar. The new material opens from the board.
2. Choose a **Preset** that fits the surface, such as red brick or wood planks. It sets the sliders below it.
3. Move the sliders for relief, surface, lighting and tiling. Each change is one undo step.
4. Look at it in **3D** and as a **Map**. **Repeat 3 × 3** shows whether the edges fit.

In a terminal: `gametools material import Examples/bricks.png --preset red-brick --size 512 --project <folder>`.

## The window

- **Picture:** 3D or Map, the shape (sphere, rounded cube or plane) and the light. **Wear and water** changes only the preview, never the files.
- **Map strip:** choose which map you see.
- **Material settings:** the preset, then relief, surface, lighting and tiling, and export.

## Export

**Export** in the toolbar opens a form and makes a folder for an engine profile. "Write a material for a game engine or 3D tool" (search with ⌘K) writes one format:
glb, usdz, MaterialX, Unreal, Unity, Unity HDRP, Godot, Blender, Substance, Roblox or Minecraft LabPBR.

## Limits

- Height, normals, occlusion and roughness are estimates from one color picture, not measurements.
- Metalness is your choice. It is never guessed.
- Maps are 2 to 4096 pixels wide.
- A change replaces maps that were made by hand with estimates. The editor says so first.
- Material Lab's optional learned model (MoGe-2) is not included and never loaded here. Its weights are for non-commercial use only.
- Not tested by us: how each export looks inside each engine.
