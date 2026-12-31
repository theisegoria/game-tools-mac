# Neural Skin Studio

Trains a small correction for the skin around one bending joint, so that an elbow or knee keeps its volume.

## Start

1. Open Elbow in the sample project. To use your own character, press ⌘K and search for "Make a skin project" and give a rigged `.glb` or `.gltf`.
2. In **Character**, check the joint and its axis.
3. In **Lattice**, look at the cells around the joint. In **Solve**, see the solver's result at one bend.
4. In **Train**, choose **Start Run** and run the form. The job waits in **Jobs** below: choose **Approve**.
5. The finished training is an asset of its own, and its picture shows the learned skin. **Train** in the project shows its results.

## The window

- **Character:** the mesh, the joint and the axis.
- **Lattice:** the grid of tissue around the joint. **Paint material** makes parts softer or stiffer.
- **Solve:** the solver's pose, its volume, and contacts. It says when a result is not reliable.
- **Train:** the settings, the curves and earlier runs.
- **Preview:** plain skinning beside the solver's pose. The solver takes the place of the learned skin here, and a caption says so.
- **Export:** what to write.

## Export

- From a finished training: `nskinmodel` for a game, or `gltf` and `glb`. `elastic` and `cloth` need a training that was started with that option.
- From the project: `obj`, the solver's pose.
- **Send to Game** sends the newest training.

## Limits

- One joint and one axis for each project, bent from 0° to 135°.
- A stopped training is lost. It can't be resumed.
- **Dent Release** and the game files of **Point Loads** need the separate Neural Skin Studio.
- Contact forces are estimates and not calibrated.
