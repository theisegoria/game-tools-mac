# Neural Cloth Studio

Trains a small network that moves a garment with its character, with folds and stretch, without a cloth simulation in the game.

## Start

1. Press ⌘K and search for "Make a cloth project". Without a file you get the demo sleeve. With a `.glb` or `.gltf` scene, choose the body and the garment.
2. Open it and play the motion. It shows plain skinning until there is a trained model.
3. Choose the **Fabric** in the inspector, then **Check > Check Garment…**.
4. Choose **Train** and run the form. The job waits in **Jobs** below: choose **Approve**.
5. Open the finished cloth and switch between **Skinned** and **Neural**.

The sample project has no cloth, because a cloth project brings its own body and garment.

## The window

- **View:** the body and the garment. **Overlay** colors stretch or contact, **Compare** shows plain skinning beside the result, and **Pins** hold parts of the cloth in place.
- **Inspector:** the garment, body shapes, fabric, network, training schedule, and wind and gravity for each motion.
- **Below:** the motion, its speed and loop, and curves for the training.

## Export

- `nclothmodel`: the trained model for a game. `runtime`: source code that runs it.
- `glb`, `usda` and `usdz`: an animated scene. `pc2`: a point cache.
- **Send to Game** doesn't work for cloth yet.

## Limits

- The scene needs a skinned body, a garment and at least one animation.
- `nclothmodel` and `runtime` need a trained model.
- Changing the fabric or the network sets the trained model aside. Undo brings it back.
- Training can take hours: the form suggests a limit of 240 minutes. A stopped run can be resumed.
- Two trainings with the same settings differ a little, because the GPU rounds differently each time.
