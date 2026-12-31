# Neural Texture

Trains one small `.ntex` file that stands in for all the maps of a material. Your game needs a decoder for it, or you can turn it back into pictures.

## Start

1. Open a material, such as Brick wall in the sample project.
2. Choose **Neural Texture** under **Make from this** in the inspector, or press ⌘K and search for "Train a neural texture from a material".
3. Choose **Quality**, **Training** (Quick look, Standard or Thorough) and **Size**, then **Train**.
4. The job waits in **Jobs** below. Read its time limit and disk space, then choose **Approve**.
5. When it is done, choose **Compare with the Original**.

## The window

- **Before training:** the quality levels with their file sizes, and what training would use.
- **During training:** the step, the time left, and the training error. Lower is better.
- **Afterwards:** **Split** puts the original beside the texture, and **Difference** shows the error ten times stronger. The numbers in dB say how close it is: higher is closer.

## Export

- **Export** with the profile `generic` writes the `.ntex` file and pictures. The profile `blender` writes pictures only.
- "Write a neural texture's channels as pictures" (`texture decode`) writes the channels at one size step.

## Limits

- A stopped run is lost. It can't be resumed.
- The same seed gives the same file on the CPU, but not on the GPU.
- When the material changes, the texture is marked out of date. **Rebuild** trains it again.
- Not measured by us: the speed of the decoder in your game.
