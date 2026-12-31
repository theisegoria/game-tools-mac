# Voxel Octree Baker

Turns a mesh or a terrain into voxels, stored as a sparse octree (`.svo`) that a game can stream and trace rays through.

## Start

1. Open Blocks in the sample project. To use your own mesh, press ⌘K and search for "Make a voxel project" and give an `.obj`, `.gltf`, `.glb` or `.svo` file, or a `.terrain` folder.
2. Set the cell size in the inspector. Smaller cells mean a larger file and a longer bake.
3. Press ⌘K, search for "Bake a project into a .svo octree", choose the project and run it.
4. The bake appears as an asset of its own. Export that one.

A bake on the CPU starts at once. With **Metal surface bake** on, it waits for your approval.

## The window

- **View:** the voxels as shaded, level, normal, chunks, roughness or relief. **Mesh** shows a cutaway, **Measure** the distance between two surfaces, **Fly** moves through it.
- **Inspector:** cell size, scale, solid interiors, and edits such as cuts.
- **Compare Views…** and **Inspect Surface Coverage…** compare the voxels with the original triangles.

## Export

- `svo`: the bake itself. `flat` turns a stream into one snapshot.
- `farfield`: boxes for things far away.
- `occluders` and `density`: need a solid stream. Turn on **Solid interiors** and bake with the format `stream`.
- **Send to Game** sends the newest bake.

## Limits

- **Solid interiors** and edits need closed meshes.
- Boxes made from voxels can hide visible parts of the original mesh. Use them only with the voxels.
- The precise ray pair, a stream over an older one, the recipe, baked light and route maps have no command yet. They use the studio's own save panel.
