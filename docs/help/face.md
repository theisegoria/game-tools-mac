# Face Animation Studio

Makes a face speak: mouth shapes from timed speech or a kana reading, with blinks, glances and emotion. The result has 52 channels, eye directions and head rotation.

## Start

1. Open Hello in the sample project. It says こんにちは without a recording.
2. Play it. Switch between **Schematic** and **3D Mask**.
3. Change the emotion and its intensity in the inspector.
4. To make your own, press ⌘K and search for "Make a face project". Give a kana reading, or a speech file with the times of the sounds.
5. **Speech > Embed Spoken WAV…** adds the voice.

## The window

- **Stage:** the face, as a drawing or in 3D. **Morph Rig** shows it on a sample head or on your own `.glb` or `.gltf` head.
- **Timeline:** the sounds, the audio and the curves of the channels.
- **Inspector:** emotion, blinks and language, **Gaze and posture**, and **Pose tables** for each mouth shape.

## Export

- `facetrack`: the track for a game, 60 frames a second.
- `glb` and `gltf`: an animated head: the tool's mask, a sample head, or your own.
- `csv` and `json`: tables. `facestyle`: the style alone.
- **Send to Game** sends the track.

**The sample head S-11** is by [FaceNinja](https://faceninja.net/), under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Name its author when you
share a file with that head. **Export** in the toolbar uses it for `glb`, and a note beside the file has the credit. Sorrel, the other sample head, is under the Apache License 2.0.

## Limits

- The tool doesn't find the sounds in a recording by itself. It needs a file with their times, or a kana reading.
- Voices must be 16-bit mono WAV at 24 kHz.
- Your own head needs the 52 named morph targets.
- A reading in kana gets even timing, not the rhythm of a real speaker.
- A capture from the Face Capture app gives a project the voice, words and emotion, not the recorded movement.
