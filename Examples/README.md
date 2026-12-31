# Examples

`Sample` is a small project with one asset of eight kinds. Open a copy, because every change is saved into the folder:

```
cp -R Examples/Sample ~/Desktop/Sample
```

In the app choose File > Open Project… and that folder. At the command line, add `--project ~/Desktop/Sample`.

| Asset | What it is | Made with |
|---|---|---|
| Brick wall | A material with nine maps, 512 pixels | `material import Examples/bricks.png --preset red-brick --size 512` |
| Footsteps | Haptics for contacts | `haptic create` |
| Island | A landscape, 257 samples wide | `terrain create --landform islands` |
| Room | A light setup, not baked | `light create` |
| Elbow | A skin setup, not trained | `skin create` |
| Blocks | Three nested blocks as voxels, not baked | `voxel create --mesh Nested.obj` |
| Walk | A walking motion | `motion create` |
| Hello | A face saying こんにちは | `face create --kana こんにちは` |

A cloth project is a folder with its own body and garment, so none is included. `cloth create` makes the demo sleeve.

Everything here was made with Game Tools and its tools. A short script drew `bricks.png`, and `Nested.obj` is Voxel Octree Baker's own
example. All of it is under the license of this repository.

An exported face is different: `face export` and `project export` put it on the sample head that comes with Face Animation Studio. That
head is S-11 by FaceNinja, under CC BY 4.0, so name its author when you share such a file.
