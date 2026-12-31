# Terrain Studio

Makes a landscape: ground shaped by erosion, with rivers, wet areas, rock layers, plant positions and caves.

## Start

1. Open Island in the sample project. To make your own, press ⌘K and search for "Make a landscape", then choose a landform and a size.
2. Drag in the view to look around.
3. Change the controls in the inspector, such as rain. The preview follows.
4. Choose **Brushes** and drag to paint on the ground.
5. Switch **Simulation** from **Preview** to **Full** to see the full size.

## The window

- **Layer stack:** the steps that make the ground, the brush strokes, and caves and overhangs.
- **View:** the landscape in 3D. The inspector can show flow, wetness, rock layers (Strata) and protected regions.
- **Traversal** (under Analysis): where a character can walk, by slope and water depth. **Travel limits** sets both.
- **Dig and flow…:** dig into the ground and watch the water run.
- **More > Landforms…:** valley, highlands, canyon, caldera or islands, each with a picture.

## Export

- `terrain`: a folder with heights, drainage and a glTF mesh, and water depth, plant positions and caves when you use them. With `glb`, also `scene.glb`.
- `maps`: a height map and weight maps as pictures.
- `traversal`: the maps of where one can walk.
- **Send to Game** asks first, because a new terrain can change play.

## Limits

- Square landscapes only, 65 to 2049 samples wide, 1 m apart.
- Erosion and water are estimates for games, not for engineering or flood planning.
- Edits to caves don't change water, erosion or plants. `maps` has no caves, plants or water.
- Plants and rocks are positions and classes. You bring the models.
- The **U-Net preview** of the separate app doesn't run here. `terrain train` makes such a network as a job that waits for approval.
- Exporting the water of one moment from **Dig and flow** still uses the studio's own save panel.
- Not tested by us: the exports inside a game engine.
