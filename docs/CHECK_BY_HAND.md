# Checks by hand

What tests can't see. Tick a line only after doing it on screen.

## Game Tools

Use a copy of the sample project, `Examples/Sample`. No step needs sound or a controller, and only check 2 needs a terminal, for the agent.

**The whole way, stage 2 check 1**

1. [ ] New project. Import a picture as a material, change its height strength, undo and redo.
2. [ ] Make a texture from the material with the length Preview. The job waits for approval and says how long it may run. Approve it.
3. [ ] Create a haptic file and change one value while the training runs.
4. [ ] Command-Q during the training: the app asks about the unsaved haptic file. Save. The app quits, the training goes on.
5. [ ] Open the app again: the job is there, running or done, and both files are as they were left.
6. [ ] Change the material: the texture says "Out of date". Rebuild makes a new job.

**Unsaved work, stage 2 check 6**

7. [ ] With an unsaved edit, press Command-Q, then the red button, then Quit in the Dock. Each one asks, and Cancel keeps everything.
8. [ ] Close a tab with an unsaved edit: it asks too.

**Every studio**

9. [ ] Open one asset of each kind: Material, Texture, Haptic, Terrain, Light, Skin, Voxel, Motion, Face, Cloth. The picture is right, one value can be changed, Command-Z takes it back, Command-S saves.
10. [ ] The window at its smallest size and at full screen: nothing is cut or overlaps, in English and in Japanese.
11. [ ] Dark mode, and Increase Contrast with Reduce Transparency.

**The rest of the window**

12. [ ] Drag a picture from the Finder onto the window: a border shows where it lands.
13. [ ] Export, and open the folder it made.
14. [ ] A second project opens in a second window, and each keeps its own Undo.
15. [ ] Settings: each page, and the licenses with their notices.
16. [ ] Send a haptic file to the game while no game is listening: the app says so. Then a terrain: it asks first. Cancel that one.
    Do both with the paper plane in the studio's own toolbar too. In a light project without a bake, it offers the form for one.
    Choose an export for a game in a studio, such as Export in Terrain: our form opens with the choice filled in.
    Play a motion and a cloth while a GPU job runs: they move at the same speed with fewer frames, and smoothly again afterwards.
17. [ ] VoiceOver: from the sidebar to an asset, its editor and a waiting job, and every button says what it does.

**The same way with an agent, stage 2 check 2**

Make two copies of the sample. Open the first in the app and connect an agent to it, as README.md says. Let it read `Examples`.

18. [ ] Ask it for a material from `Examples/bricks.png`, 512 pixels, with the preset red-brick, and then for a height strength of 0.4.
    Both steps show in the window at once, without a click, and Agent activity lists them.
19. [ ] Do the same by hand in the second copy. The two materials look the same and have the same settings.
20. [ ] Ask it for a texture from that material with the length Preview. The job waits, and the question says that an agent asks, for how
    long and how much disk. The agent can't approve it. Approve it in the window: it trains, and the agent can tell when it is done.
21. [ ] Change a haptic file and don't save. Ask the agent to change the same file. Your edit stays on screen, and Save asks before it
    replaces the agent's version.
22. [ ] Close every tab and press Command-Z until the material is gone. The Edit menu names each step before you undo it.

What tests do already: `ProgramTests` takes the material and haptic part of this way by hand and through the real `gametools mcp`, compares
names, hashes and origins, and undoes it all. `SessionTests` has the unsaved edit of step 21, `LostWorkTests` that no program can approve a job.

What could still be automated:
- The same comparison for the other tools. Their `create` and `set` commands need no GPU.
- Step 20 with a real Preview training, in a run of its own that is only started when nothing else uses the GPU.
- That the window shows the agent's rows and names its step in the Edit menu: `theWindowFitsASmallScreen` already draws the window in memory.

What stays by hand: a real agent with its own questions, and whether a person can follow what it does.

**Files go both ways, stage 2 check 5**

Needs the separate Haptic Composer. Never have a file open with unsaved edits in both apps at once.

23. [ ] Open Footsteps in the window and change two values. Choose Keep History when the editor offers it, and save.
24. [ ] Open the file from the project's Assets folder in Haptic Composer. The values are the same, Project History lists both edits, and
    Undo takes back the last one.
25. [ ] Change another value there and save. The window says "Changed in another app". Reload shows the new value, and Project
    History has the new edit too.
26. [ ] Make a new file in Haptic Composer, change one value, choose Keep History and save it on the Desktop. Drag it into the window: it
    opens with the same values and history, and the file on the Desktop is unchanged.

`HapticModuleTests` and `HapticEditorTests` read and write files with a history. What they can't show is the separate app itself.

**An asset in its own window**

27. [ ] Open a studio, then File > Open in New Window. Edit something and press the red button: it asks. Cancel keeps the window and the edit.
28. [ ] Move it back with the button in its toolbar: the edit is still there, and Command-Z takes it back.
29. [ ] Edit in the asset's window, minimize it, and close the project's window: it asks once, and Cancel brings everything back.
30. [ ] In the asset's window, start an export: the form opens over that window. The Window menu lists both windows.

## Neural Cloth Studio, the separate app

Start it with `./script/build_and_run.sh` in its folder. It uses the real training queue.

1. [ ] File > Demo Sleeve, then change Fabric. The panel says the trained model is out of date. "Use Anyway" plays it again, and Command-Z takes that back.
2. [ ] Save As "Check" on the Desktop. Save As again and type "Check" without an ending: exactly one question about replacing it.
3. [ ] Change Fabric again and press Command-R. At about 1%, press Command-Q: Save, Cancel or Don't Save, with a line about the training. Cancel: the training goes on.
4. [ ] Command-Q again, then Save: the app quits within seconds.
5. [ ] Open the app: a note says that one job is paused, and nothing trains by itself.
6. [ ] Training > Training Queue: Resume, then Cancel Job. "Keep Training" lets it go on.
7. [ ] Cancel Job again, then "Discard Training": the job is cancelled.
8. [ ] Open Demo Sleeve, change Fabric and press the red button. Cancel: the window comes back with the project.
9. [ ] Quit from the Dock: the same question. Don't Save: the app quits.
