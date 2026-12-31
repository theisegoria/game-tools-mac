# Neural Motion Studio

Makes a character controller from animation clips. It picks the frame that fits where the player steers. Small networks can replace the clips afterwards.

## Start

1. Open Walk in the sample project. To use your own clips, press ⌘K and search for "Make a motion project" and give a `.bvh`, `.glb` or `.gltf` file, or a folder of them.
2. In **Clips**, trim the motion, check when each foot is on the ground, and add tags.
3. In **Match**, steer the character and watch which frame it picks.
4. Export. You don't need a training for the controller.
5. For networks: in **Train**, choose **Start Run**, then **Approve** the job.

## The window

- **Import:** the clips, their scale and up axis, and moving them onto another skeleton.
- **Clips:** the timeline with foot contacts and tags. **Check Clips…** looks for jumps and sliding feet.
- **Match:** the controller, with speed, stick input and foot locks.
- **Train:** the training's settings and curves, and earlier runs.
- **Export:** what to write.

## Export

- `nmotion`: the controller.
- `glb` and `bvh`: animation clips.
- `nmotiondb`, `nmguide`, `nmclock`, `nbref`, `cloth`, `runtime`: the database, foot guide, foot clock, biped reference, poses for cloth, and source code.
- `networks` and `metrics`: from a finished training.
- **Send to Game** sends the controller.

## Limits

- All clips of a project need the same skeleton, at most 64 files at once.
- Training needs 7 frames or more. It runs on the CPU, but waits for approval like every training. A stopped run is lost.
- **Learned** and **Both** need a finished run. The comparison movie of learned motion and the **Foot Timing Study** need the separate Neural Motion Studio.
- The mannequin is only for looking. Exports use your own skeleton.
