# Commands

Made by `gametools docs commands`. Don't edit it: change the command and run `script/cli_check_docs.sh --write`.

Each command is the same in the CLI, in MCP and in the app. `asset.list` is `gametools asset list`.
Every command takes `--project <folder>`, `--json`, `--dry-run` and `--help`. Exit codes: 0 fine, 1 failed, 64 wrong usage.
Approval prevents accidents. It is not a security wall: a program with full access to this account could work around it,
for example by typing the answer into a terminal of its own.

## asset

### asset.accept

Accept a file that another program changed. Writes files.

`gametools asset accept <asset>`

| Input | Meaning | Kind |
|---|---|---|
| `asset` | The asset's name or id | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The asset's id | text |
| `name` | Its name | text |
| `kind` | Its kind | text |
| `tool` | The tool that made it | text |
| `path` | Its path in the project. The full path of a linked file | text |
| `sha256` | Its recorded hash | text |
| `state` | current, outOfDate, changedOutside, missing or notAllowed | text |
| `linked` | The file is outside the project | yes or no |
| `allowed` | The project may read it. False only for a linked file that no person on this Mac has allowed | yes or no |

### asset.allow

Let the project read a linked file outside it. Writes files. Only a person may run it: the open window asks. Without one, the terminal asks for the asset's name.

`gametools asset allow <asset> <file>`

| Input | Meaning | Kind |
|---|---|---|
| `asset` | The linked asset. Only a link that came with the project needs this | asset, required |
| `file` | The file's full path, to make sure it is the one you mean | existing path, required |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The asset's id | text |
| `name` | Its name | text |
| `kind` | Its kind | text |
| `tool` | The tool that made it | text |
| `path` | Its path in the project. The full path of a linked file | text |
| `sha256` | Its recorded hash | text |
| `state` | current, outOfDate, changedOutside, missing or notAllowed | text |
| `linked` | The file is outside the project | yes or no |
| `allowed` | The project may read it. False only for a linked file that no person on this Mac has allowed | yes or no |

### asset.compare

Show what is different between two assets of the same kind. Only reads.

`gametools asset compare <asset> <compareWith>`

| Input | Meaning | Kind |
|---|---|---|
| `asset` | The first asset's name or id | asset, required |
| `compareWith` | The second asset's name or id | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `first` | The first asset | JSON object |
| `second` | The second asset | JSON object |
| `facts` | What differs in the files: label, first, second, and all three in one message | list |
| `settings` | What differs in how they were made, in the same form | list |
| `bytes` | The size on disk of the first and the second | JSON object |
| `sameContent` | Whether the files are the same | yes or no |
| `sharesSource` | Whether both were made from the same asset | yes or no |
| `sharedSources` | The names of what both were made from | list |

### asset.forgetVersion

Remove a kept version of an asset. The asset stays as it is. Writes files. From the CLI or an agent, it needs a person's approval.

`gametools asset forgetVersion <asset> <version>`

| Input | Meaning | Kind |
|---|---|---|
| `asset` | The asset's name or id | asset, required |
| `version` | The version's name or id | text, required |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The version's id | text |
| `name` | Its name | text |
| `date` | When it was kept | text |
| `by` | Who kept it: hand, cli or agent | text |
| `sha256` | The hash of its content | text |
| `isCurrent` | The asset has this content now | yes or no |

### asset.import

Copy a tool's own file into the project. Writes files.

`gametools asset import <file> [--name <name>] [--as <as>]`

| Input | Meaning | Kind |
|---|---|---|
| `file` | The file or folder to copy, or a capture from a tool's iPhone app | existing path, required |
| `name` | The asset's name. Otherwise the file's name | text |
| `as` | The kind of asset. Otherwise taken from the file's extension | cloth, face, haptic, light, lightbake, material, motion, motionrun, ntex, skin, skintraining, terrain, terrain-model, voxel, voxelbake |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The asset's id | text |
| `name` | Its name | text |
| `kind` | Its kind | text |
| `tool` | The tool that made it | text |
| `path` | Its path in the project. The full path of a linked file | text |
| `sha256` | Its recorded hash | text |
| `state` | current, outOfDate, changedOutside, missing or notAllowed | text |
| `linked` | The file is outside the project | yes or no |
| `allowed` | The project may read it. False only for a linked file that no person on this Mac has allowed | yes or no |

### asset.inspect

Show an asset's facts, state and sources. Only reads.

`gametools asset inspect <asset>`

| Input | Meaning | Kind |
|---|---|---|
| `asset` | The asset's name or id | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The asset's id | text |
| `name` | Its name | text |
| `kind` | Its kind | text |
| `tool` | The tool that made it | text |
| `path` | Its path in the project. The full path of a linked file | text |
| `sha256` | Its recorded hash | text |
| `state` | current, outOfDate, changedOutside, missing or notAllowed | text |
| `linked` | The file is outside the project | yes or no |
| `allowed` | The project may read it. False only for a linked file that no person on this Mac has allowed | yes or no |
| `facts` | What the file holds | JSON object |
| `origin` | How it was made | JSON object |

### asset.keep

Give the current state of an asset a name, to go back to it later. Writes files.

`gametools asset keep <asset> <name>`

| Input | Meaning | Kind |
|---|---|---|
| `asset` | The asset's name or id | asset, required |
| `name` | What to call this state, such as "before the client call" | text, required |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The version's id | text |
| `name` | Its name | text |
| `date` | When it was kept | text |
| `by` | Who kept it: hand, cli or agent | text |
| `sha256` | The hash of its content | text |
| `isCurrent` | The asset has this content now | yes or no |

### asset.link

Link a file outside the project instead of copying it. Writes files. From the CLI or an agent, it needs a person's approval.

`gametools asset link <file> [--name <name>] [--as <as>]`

| Input | Meaning | Kind |
|---|---|---|
| `file` | The tool's own file or folder. It stays where it is. Its full path is saved in project.json, so everyone who gets the project, for example through Git, can see it | existing path, required |
| `name` | The asset's name. Otherwise the file's name | text |
| `as` | The kind of asset. Otherwise taken from the file's extension | cloth, face, haptic, light, lightbake, material, motion, motionrun, ntex, skin, skintraining, terrain, terrain-model, voxel, voxelbake |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The asset's id | text |
| `name` | Its name | text |
| `kind` | Its kind | text |
| `tool` | The tool that made it | text |
| `path` | Its path in the project. The full path of a linked file | text |
| `sha256` | Its recorded hash | text |
| `state` | current, outOfDate, changedOutside, missing or notAllowed | text |
| `linked` | The file is outside the project | yes or no |
| `allowed` | The project may read it. False only for a linked file that no person on this Mac has allowed | yes or no |

### asset.list

List the assets in the project. Only reads.

`gametools asset list [--kind <kind>]`

| Input | Meaning | Kind |
|---|---|---|
| `kind` | Only this kind | cloth, face, haptic, light, lightbake, material, motion, motionrun, ntex, skin, skintraining, terrain, terrain-model, voxel, voxelbake |

| Result | Meaning | Kind |
|---|---|---|
| `assets` | The assets, by name | list |

### asset.preview

Make a small PNG picture of an asset. Only reads.

`gametools asset preview <asset> [--maxPixel <maxPixel>]`

| Input | Meaning | Kind |
|---|---|---|
| `asset` | The asset's name or id | asset, required |
| `maxPixel` | The longest side in pixels | whole number, 16 to 1024, default 1024 |

| Result | Meaning | Kind |
|---|---|---|
| `path` | The full path of the PNG file | text |
| `width` | Pixels across | whole number |
| `height` | Pixels down | whole number |

### asset.rebuild

Make an asset again from its sources, in its place. Writes files.

`gametools asset rebuild <asset>`

| Input | Meaning | Kind |
|---|---|---|
| `asset` | The asset's name or id | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The asset's id, which stays | text |
| `name` | Its name | text |
| `command` | The command that makes it | text |
| `made` | What that command answered | JSON object |

### asset.remove

Move an asset to the project's removed items. Writes files. From the CLI or an agent, it needs a person's approval.

`gametools asset remove <asset>`

| Input | Meaning | Kind |
|---|---|---|
| `asset` | The asset's name or id | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The asset's id | text |
| `name` | Its name | text |

### asset.rename

Give an asset another name. Writes files.

`gametools asset rename <asset> <name>`

| Input | Meaning | Kind |
|---|---|---|
| `asset` | The asset's name or id | asset, required |
| `name` | The new name | text, required |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The asset's id | text |
| `name` | Its name | text |
| `kind` | Its kind | text |
| `tool` | The tool that made it | text |
| `path` | Its path in the project. The full path of a linked file | text |
| `sha256` | Its recorded hash | text |
| `state` | current, outOfDate, changedOutside, missing or notAllowed | text |
| `linked` | The file is outside the project | yes or no |
| `allowed` | The project may read it. False only for a linked file that no person on this Mac has allowed | yes or no |

### asset.restore

Go back to a kept version of an asset. Undo brings the present state back. Writes files.

`gametools asset restore <asset> <version>`

| Input | Meaning | Kind |
|---|---|---|
| `asset` | The asset's name or id | asset, required |
| `version` | The version's name or id | text, required |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The asset's id | text |
| `name` | Its name | text |
| `sha256` | Its recorded hash | text |
| `state` | Its state, such as current or outOfDate | text |
| `version` | The version it has now | JSON object |
| `changed` | False when it was like that already | yes or no |

### asset.vary

Make a new asset from another one with some settings changed. Writes files.

`gametools asset vary <asset> <name> --settings <settings>`

| Input | Meaning | Kind |
|---|---|---|
| `asset` | The asset to start from. It stays as it is | asset, required |
| `name` | The new asset's name | text, required |
| `settings` | The new values by setting, such as {"heightStrength": 0.4} for a material or {"rain": 2} for a terrain | JSON object, required |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The new asset's id | text |
| `name` | Its name | text |
| `settings` | The values it got | JSON object |

### asset.versions

List the kept versions of an asset, newest first. Only reads.

`gametools asset versions <asset> [--pictures]`

| Input | Meaning | Kind |
|---|---|---|
| `asset` | The asset's name or id | asset, required |
| `pictures` | Also make a small PNG picture of each | yes or no, default false |

| Result | Meaning | Kind |
|---|---|---|
| `versions` | Each has: id, name, date, by, sha256, isCurrent, and picture with the full path of a PNG file when pictures were asked for and there is one | list |

## cloth

### cloth.check

Check that a cloth project can be trained. Everything runs on the CPU and nothing is trained. Only reads.

`gametools cloth check <cloth> [--measure]`

| Input | Meaning | Kind |
|---|---|---|
| `cloth` | The cloth project | asset, required |
| `measure` | Also compare the trained cloth with plain skinning over every frame, which can take minutes | yes or no, default false |

| Result | Meaning | Kind |
|---|---|---|
| `issues` | What the tool found, with what to do about it | list |
| `parameters` | Numbers that training adjusts | whole number |
| `energy` | Mean energy per frame without and with the trained model. Less is better | JSON object |

### cloth.create

Make a cloth project: the tool's demo sleeve, a glTF scene with a body and a garment, or a copy of a .nclothproject. Writes files.

`gametools cloth create <name> [--from <from>] [--scene <scene>] [--body <body>] [--garment <garment>] [--clips <clips>] [--framesPerSecond <framesPerSecond>] [--model <model>] [--license <license>] [--commercialUse <commercialUse>]`

| Input | Meaning | Kind |
|---|---|---|
| `name` | Name of the new asset | text, required |
| `from` | A .nclothproject folder to copy, with its trained model | existing path |
| `scene` | A .glb or .gltf scene with a skinned body, a garment and at least one animation | existing path |
| `body` | The body's mesh in the scene; the tool's suggestion if left out | text |
| `garment` | The garment's mesh in the scene; the tool's suggestion if left out | text |
| `clips` | Names of the animations to use; all of them if left out | list |
| `framesPerSecond` | Frames per second for the scene's animations; 30 if left out | number, 1 to 1000 |
| `model` | A .nclothmodel that was trained for this garment | existing path |
| `license` | License of the scene, such as CC0-1.0 | text |
| `commercialUse` | Whether the scene may be used commercially | yes, no, unknown |

| Result | Meaning | Kind |
|---|---|---|
| `asset` | Its id | text |
| `facts` | What is in it | JSON object |

### cloth.export

Write files a game can load: the trained model, an animated scene, a point cache or the runtime's source code. Writes files.

`gametools cloth export <cloth> [--format <format>] [--body] [--motion <motion>] [--pushOut] [--metal] [--profile <profile>] [--name <name>]`

| Input | Meaning | Kind |
|---|---|---|
| `cloth` | The cloth project | asset, required |
| `format` | What to write. Only nclothmodel and runtime need a trained model | nclothmodel, glb, usda, usdz, pc2, runtime, default glb |
| `body` | Put the body into a glb, usda or usdz as well; true if left out | yes or no |
| `motion` | Name of the motion for a pc2; the first one if left out | text |
| `pushOut` | Push the cloth of a pc2 out of the body; false if left out | yes or no |
| `metal` | Add the Metal runtime to the source code; false if left out | yes or no |
| `profile` | Folder inside Exports | text, default cloth |
| `name` | Name of the file; the asset's name if left out | text |

| Result | Meaning | Kind |
|---|---|---|
| `files` | Where they are | list |
| `origin` | Tool, sources and licenses | JSON object |

### cloth.inspect

Show the meshes, motions, settings and trained model of a cloth project. Only reads.

`gametools cloth inspect <cloth>`

| Input | Meaning | Kind |
|---|---|---|
| `cloth` | The cloth project | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `facts` | What is in it | JSON object |
| `state` | Whether the folder is current | text |

### cloth.preview

Make a small picture of the body and the cloth at one frame. Nothing is trained. Only reads.

`gametools cloth preview <cloth> [--view <view>] [--motion <motion>] [--frame <frame>] [--maxPixel <maxPixel>]`

| Input | Meaning | Kind |
|---|---|---|
| `cloth` | The cloth project | asset, required |
| `view` | The trained cloth, or plain skinning; trained when there is a model | trained, skinned |
| `motion` | Name of the motion; the first one if left out | text |
| `frame` | Which frame, counted from 0; a quarter into the motion if left out | whole number, 0 to 10000000 |
| `maxPixel` | Longest side in pixels | whole number, 16 to 1024, default 384 |

| Result | Meaning | Kind |
|---|---|---|
| `view` | What it shows | text |

### cloth.set

Change one setting of a cloth project. A trained model that no longer fits is set aside, and undo brings it back. Writes files.

`gametools cloth set <cloth> <setting> <value>`

| Input | Meaning | Kind |
|---|---|---|
| `cloth` | The cloth project | asset, required |
| `setting` | Such as stretchStiffness, arealDensity, staticSteps, basisSize or validationSequences | text, required |
| `value` | The new value; none clears an optional one | text, required |

| Result | Meaning | Kind |
|---|---|---|
| `before` | The old value | text |
| `changed` | False when it already had this value | yes or no |
| `trained` | Whether it still has a trained model that fits | yes or no |

### cloth.train

Train the cloth on the GPU. A job that was stopped, ran out of time or crashed can be resumed. Starts a GPU job and returns its number. From the CLI or an agent, it waits for a person's approval.

`gametools cloth train <cloth> [--resume <resume>] [--name <name>] [--minutes <minutes>]`

| Input | Meaning | Kind |
|---|---|---|
| `cloth` | The cloth project to train | asset, required |
| `resume` | Number of a stopped cloth.train job to go on from | whole number, 1 to 1000000000 |
| `name` | Name of the new, trained cloth | text |
| `minutes` | Longest time it may run, in minutes. It can be resumed after that | number, 0.05 to 10080, default 240 |

| Result | Meaning | Kind |
|---|---|---|
| `completedSteps` | Steps that are already done | whole number |
| `totalSteps` | Steps in all | whole number |
| `timeLimit` | Seconds before it is stopped | number |
| `diskEstimate` | Bytes needed | whole number |

## face

### face.check

Check that a face project opens, keeps a sound history and gives a face track the tool can read. Only reads.

`gametools face check <faceProject>`

| Input | Meaning | Kind |
|---|---|---|
| `faceProject` | The face project | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `duration` | Seconds | number |
| `phonemes` | Sounds in the line | whole number |
| `metrics` | The numbers under the tool's viewport | JSON object |
| `track` | What the tool says about the exported track | text |

### face.create

Make a face project from a timed line of speech or a kana reading, or copy in an existing .faceproject file. Writes files.

`gametools face create <name> [line] [--from <from>] [--kana <kana>] [--duration <duration>] [--speech <speech>] [--style <style>] [--targets <targets>] [--reactions <reactions>] [--sentences <sentences>] [--language <language>] [--emotion <emotion>] [--seed <seed>]`

| Input | Meaning | Kind |
|---|---|---|
| `name` | Name of the new asset | text, required |
| `line` | A speech-info .json file with the times of the sounds; the tool's sample line if left out | existing path |
| `from` | A .faceproject file to copy, with its history | existing path |
| `kana` | A Japanese reading in kana to time without a recording | text |
| `duration` | Seconds for the whole kana line; 0.15 for each mora if left out | number, 0.001 to 600 |
| `speech` | The spoken line as a 16-bit mono .wav at 24 kHz; NPCVoice's voice files do not open yet | existing path |
| `style` | A .facestyle file | existing path |
| `targets` | A .json file with things to look at | existing path |
| `reactions` | A .json file with timed reactions | existing path |
| `sentences` | The spoken sentences, which let the emotion rise and fall | text |
| `language` | The language of the sentences | en, ja |
| `emotion` | The emotion; the line's own, or neutral, if left out | neutral, happy, sad, angry, fear, surprise, disgust, contempt, pain, exertion, concentration, fatigue |
| `seed` | Another number gives other blinks and glances | whole number, 0 to 65535 |

| Result | Meaning | Kind |
|---|---|---|
| `asset` | Its id | text |
| `facts` | What is in it | JSON object |

### face.export

Write files a game or Blender can load from a face project. Writes files.

`gametools face export <faceProject> [--format <format>] [--head <head>] [--rig <rig>] [--lipContact <lipContact>] [--blinkContact <blinkContact>] [--profile <profile>] [--name <name>]`

| Input | Meaning | Kind |
|---|---|---|
| `faceProject` | The face project | asset, required |
| `format` | facetrack is the track for games; glb and gltf are an animated head; csv and json are tables; facestyle is the style alone | facetrack, glb, gltf, csv, json, facestyle, default facetrack |
| `head` | The head in a glb or gltf file: the tool's mask, or a sample head; mask if left out | mask, s11, sorrel |
| `rig` | Your own .glb or .gltf head with the 52 named morph targets, in place of head | existing path |
| `lipContact` | fitted closes the lips of S-11 fully; source keeps the head's own shapes; fitted if left out | fitted, source |
| `blinkContact` | The same for the eyelids of S-11; fitted if left out | fitted, source |
| `profile` | Folder inside Exports | text, default face |
| `name` | Name of the file; the asset's name if left out | text |

| Result | Meaning | Kind |
|---|---|---|
| `file` | Where it is | text |
| `origin` | Tool, sources and licenses | JSON object |

### face.inspect

Show the line, controls, cues and history of a face project. Only reads.

`gametools face inspect <faceProject>`

| Input | Meaning | Kind |
|---|---|---|
| `faceProject` | The face project | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `facts` | What is in it | JSON object |
| `state` | Whether the file is current | text |

### face.preview

Make a small picture of one moment of a face project. Only reads.

`gametools face preview <faceProject> [--view <view>] [--head <head>] [--time <time>] [--maxPixel <maxPixel>]`

| Input | Meaning | Kind |
|---|---|---|
| `faceProject` | The face project | asset, required |
| `view` | face is the whole face, visemes moves only the mouth, channels shows all 52 values | face, visemes, channels, default face |
| `head` | The tool's mask, or a sample head without its pictures | mask, s11, sorrel, default mask |
| `time` | Seconds into the line; a quarter of it if left out | number, 0 to 600 |
| `maxPixel` | Longest side in pixels | whole number, 16 to 1024, default 512 |

| Result | Meaning | Kind |
|---|---|---|
| `view` | What the picture shows | text |
| `licenses` | Credit to show beside the picture | list |

### face.set

Change one control, mouth shape or gaze setting of a face project. Writes files.

`gametools face set <faceProject> <setting> <value>`

| Input | Meaning | Kind |
|---|---|---|
| `faceProject` | The face project | asset, required |
| `setting` | Such as emotion, intensity, blink, language, gaze.pursuit or pose.E.jawOpen | text, required |
| `value` | The new value; default puts a mouth shape back | text, required |

| Result | Meaning | Kind |
|---|---|---|
| `before` | The old value | text |
| `changed` | False when it already had this value | yes or no |

## haptic

### haptic.check

Check that haptic rules open, keep a sound history and render on time. Only reads.

`gametools haptic check <rules> [--contacts <contacts>]`

| Input | Meaning | Kind |
|---|---|---|
| `rules` | The haptic rules | asset, required |
| `contacts` | A JSON file of timed contacts to use instead of the stored ones | existing path |

| Result | Meaning | Kind |
|---|---|---|
| `seconds` | Length | number |
| `contacts` | Contacts rendered | whole number |
| `voiceSteals` | Contacts cut short by others | whole number |
| `rejected` | Updates lost if everything is queued ahead | whole number |
| `driveSHA256` | Hash of the rendered drive | text |

### haptic.create

Make haptic rules, or copy in an existing .hapticrules file. Writes files.

`gametools haptic create <name> [--from <from>] [--contacts <contacts>]`

| Input | Meaning | Kind |
|---|---|---|
| `name` | Name of the new asset | text, required |
| `from` | A .hapticrules file to copy, with its history | existing path |
| `contacts` | A JSON file of timed contacts to store in the rules | existing path |

| Result | Meaning | Kind |
|---|---|---|
| `asset` | Its id | text |
| `facts` | What is in it | JSON object |

### haptic.export

Write a complete Tactile library folder with patterns, drive clips and trigger feedback. Writes files.

`gametools haptic export <rules> [--contacts <contacts>] [--profile <profile>] [--name <name>]`

| Input | Meaning | Kind |
|---|---|---|
| `rules` | The haptic rules | asset, required |
| `contacts` | A JSON file of timed contacts to use instead of the stored ones | existing path |
| `profile` | Folder inside Exports | text, default haptic |
| `name` | Name of the folder; the asset's name if left out | text |

| Result | Meaning | Kind |
|---|---|---|
| `file` | Where it is | text |
| `origin` | Tool, sources and licenses | JSON object |

### haptic.inspect

Show the controls, rules, materials and history of haptic rules. Only reads.

`gametools haptic inspect <rules>`

| Input | Meaning | Kind |
|---|---|---|
| `rules` | The haptic rules | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `facts` | What is in it | JSON object |
| `state` | Whether the file is current | text |

### haptic.render

Write one file a game can load: drive samples, a pattern or trigger feedback. Writes files.

`gametools haptic render <rules> [--format <format>] [--contacts <contacts>] [--profile <profile>] [--name <name>]`

| Input | Meaning | Kind |
|---|---|---|
| `rules` | The haptic rules | asset, required |
| `format` | s8 is signed 8-bit stereo at 3 kHz | s8, tactilepattern, tactiletrigger, default s8 |
| `contacts` | A JSON file of timed contacts to use instead of the stored ones | existing path |
| `profile` | Folder inside Exports | text, default haptic |
| `name` | Name of the file; the asset's name if left out | text |

| Result | Meaning | Kind |
|---|---|---|
| `file` | Where it is | text |
| `origin` | Tool, sources and licenses | JSON object |

### haptic.set

Change one control, rule, material or bench value. Writes files.

`gametools haptic set <rules> <setting> <value>`

| Input | Meaning | Kind |
|---|---|---|
| `rules` | The haptic rules | asset, required |
| `setting` | Such as gain, bench.force, rule.impact.pitch or material.wood.loss | text, required |
| `value` | The new value; any clears a rule's material or tag | text, required |

| Result | Meaning | Kind |
|---|---|---|
| `before` | The old value | text |
| `changed` | False when it already had this value | yes or no |

## job

### job.approve

Let a waiting job start. Writes files. Only a person may run it: the open window asks. Without one, the terminal asks for the job's number.

`gametools job approve <job>`

| Input | Meaning | Kind |
|---|---|---|
| `job` | The job's number | whole number, 1 to 1000000000, required |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The job's number | whole number |
| `command` | What it runs | text |
| `state` | Such as waitingForApproval, running or done | text |
| `progress` | 0 to 1 | number |
| `message` | What it is doing | text |
| `metrics` | Its latest numbers | JSON object |
| `asset` | The id of the asset it added | text |
| `error` | Why it failed | JSON object |
| `log` | Its log, in the project | text |
| `timeLimit` | Seconds until it is stopped | number |
| `diskEstimate` | Bytes it may need | whole number |

### job.cancel

Stop a job. Writes files.

`gametools job cancel <job>`

| Input | Meaning | Kind |
|---|---|---|
| `job` | The job's number | whole number, 1 to 1000000000, required |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The job's number | whole number |
| `command` | What it runs | text |
| `state` | Such as waitingForApproval, running or done | text |
| `progress` | 0 to 1 | number |
| `message` | What it is doing | text |
| `metrics` | Its latest numbers | JSON object |
| `asset` | The id of the asset it added | text |
| `error` | Why it failed | JSON object |
| `log` | Its log, in the project | text |
| `timeLimit` | Seconds until it is stopped | number |
| `diskEstimate` | Bytes it may need | whole number |

### job.list

List the project's jobs. Only reads.

`gametools job list [--active]`

| Input | Meaning | Kind |
|---|---|---|
| `active` | Leave out finished jobs | yes or no, default false |

| Result | Meaning | Kind |
|---|---|---|
| `jobs` | The jobs, newest first | list |

### job.result

Show what a finished job made. Only reads.

`gametools job result <job>`

| Input | Meaning | Kind |
|---|---|---|
| `job` | The job's number | whole number, 1 to 1000000000, required |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The job's number | whole number |
| `command` | What it runs | text |
| `state` | Such as waitingForApproval, running or done | text |
| `progress` | 0 to 1 | number |
| `message` | What it is doing | text |
| `metrics` | Its latest numbers | JSON object |
| `asset` | The id of the asset it added | text |
| `error` | Why it failed | JSON object |
| `log` | Its log, in the project | text |
| `timeLimit` | Seconds until it is stopped | number |
| `diskEstimate` | Bytes it may need | whole number |
| `made` | The asset it added | JSON object |

### job.status

Show how a job is doing. Only reads.

`gametools job status <job>`

| Input | Meaning | Kind |
|---|---|---|
| `job` | The job's number | whole number, 1 to 1000000000, required |

| Result | Meaning | Kind |
|---|---|---|
| `id` | The job's number | whole number |
| `command` | What it runs | text |
| `state` | Such as waitingForApproval, running or done | text |
| `progress` | 0 to 1 | number |
| `message` | What it is doing | text |
| `metrics` | Its latest numbers | JSON object |
| `asset` | The id of the asset it added | text |
| `error` | Why it failed | JSON object |
| `log` | Its log, in the project | text |
| `timeLimit` | Seconds until it is stopped | number |
| `diskEstimate` | Bytes it may need | whole number |

## light

### light.bake

Bake a scene's indirect light into a small network. It can be stopped but not resumed. Starts a GPU job and returns its number. From the CLI or an agent, it waits for a person's approval.

`gametools light bake <light> [--name <name>] [--what <what>] [--cpuReference] [--gpuTiming] [--fit <fit>] [--corrections <corrections>] [--degrees <degrees>]`

| Input | Meaning | Kind |
|---|---|---|
| `light` | The light project | asset, required |
| `name` | Name of the new bake; the project's name if left out | text |
| `what` | field is the light field; states adds the project's moving parts; door is the tool's door study | field, states, door, default field |
| `cpuReference` | Also trace the reference on the CPU; field only | yes or no, default false |
| `gpuTiming` | Also time each decoder on the GPU; field only | yes or no, default false |
| `fit` | How to fit each pose; states only | standard, refine, balance, condition |
| `corrections` | Fit a correction file for overlapping poses; states only | none, pairs, joint |
| `degrees` | How far the door opens, in degrees; door only | number, 0 to 90 |

| Result | Meaning | Kind |
|---|---|---|
| `samples` | Light samples | whole number |
| `fieldBytes` | Size of one field | whole number |
| `timeLimit` | Seconds before it is stopped | number |
| `diskEstimate` | Bytes needed | whole number |

### light.check

Check that a light project opens, keeps a sound history and can be baked. It does not bake. Only reads.

`gametools light check <light>`

| Input | Meaning | Kind |
|---|---|---|
| `light` | The light project | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `triangles` | Triangles in the scene | whole number |
| `samples` | Light samples a bake would trace | whole number |
| `fieldBytes` | Size of the baked field | whole number |

### light.create

Make a light project, or start one from a .nlightproject or .gltf file. Writes files.

`gametools light create <name> [--from <from>] [--scene <scene>] [--sceneLights] [--license <license>] [--commercialUse <commercialUse>]`

| Input | Meaning | Kind |
|---|---|---|
| `name` | Name of the new asset | text, required |
| `from` | A .nlightproject file to copy, with its history | existing path |
| `scene` | A .gltf scene with embedded buffers | existing path |
| `sceneLights` | Use the lights in the .gltf file too | yes or no, default false |
| `license` | License of the scene, such as CC0-1.0 | text |
| `commercialUse` | Whether the scene may be used commercially | yes, no, unknown |

| Result | Meaning | Kind |
|---|---|---|
| `asset` | Its id | text |
| `facts` | What is in it | JSON object |

### light.export

Write a finished bake for a game: the field and its layer names, or the whole folder with decoders. Writes files.

`gametools light export <bake> [--format <format>] [--profile <profile>] [--name <name>]`

| Input | Meaning | Kind |
|---|---|---|
| `bake` | A finished bake from light.bake | asset, required |
| `format` | nlight is what a game loads; folder adds decoders and reports | nlight, folder, default nlight |
| `profile` | Folder inside Exports | text, default light |
| `name` | Name of the file or folder; the asset's name if left out | text |

| Result | Meaning | Kind |
|---|---|---|
| `file` | Where it is | text |
| `origin` | Tool, sources and licenses | JSON object |

### light.inspect

Show the controls, layers and history of a light project, or the files and errors of a bake. Only reads.

`gametools light inspect <light>`

| Input | Meaning | Kind |
|---|---|---|
| `light` | The light project or a finished bake | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `facts` | What is in it | JSON object |
| `state` | Whether the file is current | text |

### light.preview

Make a small picture of a scene, or of the light in a finished bake. Only reads.

`gametools light preview <light> [--view <view>] [--maxPixel <maxPixel>]`

| Input | Meaning | Kind |
|---|---|---|
| `light` | The light project or a finished bake | asset, required |
| `view` | scene needs no bake; the others compare the ways to store light | scene, reference, neural, sh2, visibility, sh1, error, default scene |
| `maxPixel` | Longest side in pixels | whole number, 16 to 1024, default 512 |

| Result | Meaning | Kind |
|---|---|---|
| `view` | What the picture shows | text |

### light.set

Change one control, or the gain or name of a light layer. Writes files.

`gametools light set <light> <setting> <value>`

| Input | Meaning | Kind |
|---|---|---|
| `light` | The light project | asset, required |
| `setting` | Such as exposure, rays, lamp0 or lamp0.name | text, required |
| `value` | The new value; an empty name restores the default | text, required |

| Result | Meaning | Kind |
|---|---|---|
| `before` | The old value | text |
| `changed` | False when it already had this value | yes or no |
| `needsBake` | True when finished bakes no longer fit | yes or no |

## link

### link.send

Send an asset to a game that is running on this Mac. Writes files. From the CLI or an agent, it needs a person's approval.

`gametools link send <asset> [--channel <channel>] [--id <id>] [--format <format>] [--changesPlay]`

| Input | Meaning | Kind |
|---|---|---|
| `asset` | The asset's name or id | asset, required |
| `channel` | The channel the game listens on | text, default preview |
| `id` | The id the game knows it by. Otherwise the asset's name | text |
| `format` | What to send. Otherwise what the tool itself sends | facestyle, facetrack, hapticrules, nlight, nmotion, nskinmodel, svo, terrain_bundle, terrain_scatter |
| `changesPlay` | Allow a new terrain, which changes play and not only looks | yes or no, default false |

| Result | Meaning | Kind |
|---|---|---|
| `channel` | The channel | text |
| `number` | Its number in the channel, for link.status | whole number |
| `id` | The id the game sees | text |
| `kind` | The kind the game sees | text |
| `tool` | The tool named in the ticket | text |
| `formatVersion` | The version of that kind | whole number |
| `bytes` | Its size | whole number |
| `crc32` | The checksum in the ticket | whole number |
| `sha256` | The hash of what was written | text |
| `authority` | presentation, or simulation when it changes play | text |
| `file` | The full path of the file for the game | text |
| `programs` | Programs that have the channel open | list |

### link.status

Show what was last sent to a game, and whether the game took it. Only reads. Needs no project.

`gametools link status [--channel <channel>] [--number <number>]`

| Input | Meaning | Kind |
|---|---|---|
| `channel` | The channel the game listens on | text, default preview |
| `number` | The number from link.send. Otherwise the last one | whole number, 1 to 9007199254740991 |

| Result | Meaning | Kind |
|---|---|---|
| `channel` | The channel | text |
| `folder` | Where the channel is on this Mac | text |
| `programs` | Programs that have the channel open. A game that listens is one of them | list |
| `state` | nothing, waiting, applied or rejected | text |
| `message` | The game's own words | text |
| `sent` | The ticket: its number, kind, id, size and checksum | JSON object |
| `sentAt` | When it was sent | text |
| `waiting` | How many the game has not answered | whole number |

## material

### material.derive

Make a material's maps again with another preset or settings. Writes files.

`gametools material derive <material> [--preset <preset>] [--heightStrength <heightStrength>] [--normalStrength <normalStrength>] [--roughness <roughness>] [--roughnessVariation <roughnessVariation>] [--aoRadius <aoRadius>] [--aoStrength <aoStrength>] [--metalness <metalness>] [--equalize <equalize>] [--seamless <seamless>] [--tileMetres <tileMetres>] [--midRelief <midRelief>] [--detailEvenness <detailEvenness>] [--roughnessAlbedoLimit <roughnessAlbedoLimit>] [--substrateRelief <substrateRelief>] [--nativeDetail <nativeDetail>] [--seamlessMode <seamlessMode>] [--repair <repair>] [--tile] [--bentNormal] [--directx] [--invertHeight]`

| Input | Meaning | Kind |
|---|---|---|
| `material` | The material | asset, required |
| `preset` | The kind of material; see material.presets | red-brick, painted-brick, cinder-block, rubble-wall, cobblestone, slate, sandstone, polished-marble, terracotta-roof, roof-shingles, concrete, polished-concrete, plaster, stucco, asphalt, ceramic-tile, floor-tile, wood-planks, varnished-wood, raw-wood, bark, soil, sand, gravel, grass, moss, canvas, denim, carpet, leather, brushed-steel, galvanized-steel, diamond-plate, copper, rusted-steel, painted-metal, plastic, rubber, cardboard, painted-sheet-metal, bare-sheet-metal, riveted-plate, perforated-sheet, grating, rubber-flooring, quilted-insulation, technical-fabric, moulded-tile, flat, stone, fabric, organic, coated-metal, bare-metal |
| `heightStrength` | Depth of the relief | number, 0 to 0.5 |
| `normalStrength` | Strength of the normals | number, 0 to 16 |
| `roughness` | Base roughness, 0 glossy to 1 matte | number, 0 to 1 |
| `roughnessVariation` | How much roughness varies | number, 0 to 1 |
| `aoRadius` | Occlusion radius, in pixels of a 1024 map | number, 0 to 64 |
| `aoStrength` | Strength of the occlusion | number, 0 to 4 |
| `metalness` | Metalness of the whole surface; also adds the packed ORM map | number, 0 to 1 |
| `equalize` | Evens out lighting in the base colour | number, 0 to 1 |
| `seamless` | Width of the edge blend that makes it tile | number, 0 to 0.45 |
| `tileMetres` | Real width of the tile in metres; 0 is unknown | number, 0 to 64 |
| `midRelief` | Least share of relief from seams, chips and dents | number, 0 to 0.8 |
| `detailEvenness` | Lifts fine relief in quiet areas | number, 0 to 1 |
| `roughnessAlbedoLimit` | How far roughness may follow brightness; 1 is no limit | number, 0 to 1 |
| `substrateRelief` | Fine unevenness of paint, flat preset only | number, 0 to 1 |
| `nativeDetail` | Fine roughness detail above 1024 pixels | number, 0 to 1 |
| `seamlessMode` | How the edges are joined: cut for bricks and planks, blend for sand and noise | cut, blend |
| `repair` | Rebuild the base colour so it tiles | off, auto, quilt, blend |
| `tile` | Treat the edges as repeating | yes or no |
| `bentNormal` | Also write a bent normal map | yes or no |
| `directx` | Write normals with green pointing down (DirectX) | yes or no |
| `invertHeight` | Dark areas are raised instead of bright ones | yes or no |

| Result | Meaning | Kind |
|---|---|---|
| `asset` | The changed material | JSON object |
| `size` | Width of the maps | whole number |
| `recipe` | The settings used | JSON object |

### material.export

Write a material for a game engine or 3D tool. Writes files.

`gametools material export <material> --format <format> [--green <green>] [--profile <profile>] [--name <name>]`

| Input | Meaning | Kind |
|---|---|---|
| `material` | The material | asset, required |
| `format` | What to write | glb, usdz, materialx, unreal, unity, unity-hdrp, godot, blender, substance, roblox, minecraft-labpbr, required |
| `green` | Which way green points in the normal map, for a game with its own shaders; as the format's engine expects if left out | up, down |
| `profile` | Only the name of the folder inside Exports; the format if left out. An engine profile of that name is not read: green sets the direction of the normals | text |
| `name` | Name of the export; the material's name if left out | text |

| Result | Meaning | Kind |
|---|---|---|
| `format` | The format written | text |
| `folder` | Where it is | text |
| `origin` | Tool, sources and licenses | JSON object |

### material.import

Make a material from a picture. Writes files.

`gametools material import <picture> [--name <name>] [--size <size>] [--preset <preset>] [--heightStrength <heightStrength>] [--normalStrength <normalStrength>] [--roughness <roughness>] [--roughnessVariation <roughnessVariation>] [--aoRadius <aoRadius>] [--aoStrength <aoStrength>] [--metalness <metalness>] [--equalize <equalize>] [--seamless <seamless>] [--tileMetres <tileMetres>] [--midRelief <midRelief>] [--detailEvenness <detailEvenness>] [--roughnessAlbedoLimit <roughnessAlbedoLimit>] [--substrateRelief <substrateRelief>] [--nativeDetail <nativeDetail>] [--seamlessMode <seamlessMode>] [--repair <repair>] [--tile] [--bentNormal] [--directx] [--invertHeight] [--license <license>] [--commercialUse <commercialUse>]`

| Input | Meaning | Kind |
|---|---|---|
| `picture` | The picture | existing path, required |
| `name` | Name of the new material; the file name if left out | text |
| `size` | Width of the maps in pixels; the picture's shorter side up to 1024 if left out | whole number, 2 to 4096 |
| `preset` | The kind of material; see material.presets | red-brick, painted-brick, cinder-block, rubble-wall, cobblestone, slate, sandstone, polished-marble, terracotta-roof, roof-shingles, concrete, polished-concrete, plaster, stucco, asphalt, ceramic-tile, floor-tile, wood-planks, varnished-wood, raw-wood, bark, soil, sand, gravel, grass, moss, canvas, denim, carpet, leather, brushed-steel, galvanized-steel, diamond-plate, copper, rusted-steel, painted-metal, plastic, rubber, cardboard, painted-sheet-metal, bare-sheet-metal, riveted-plate, perforated-sheet, grating, rubber-flooring, quilted-insulation, technical-fabric, moulded-tile, flat, stone, fabric, organic, coated-metal, bare-metal |
| `heightStrength` | Depth of the relief | number, 0 to 0.5 |
| `normalStrength` | Strength of the normals | number, 0 to 16 |
| `roughness` | Base roughness, 0 glossy to 1 matte | number, 0 to 1 |
| `roughnessVariation` | How much roughness varies | number, 0 to 1 |
| `aoRadius` | Occlusion radius, in pixels of a 1024 map | number, 0 to 64 |
| `aoStrength` | Strength of the occlusion | number, 0 to 4 |
| `metalness` | Metalness of the whole surface; also adds the packed ORM map | number, 0 to 1 |
| `equalize` | Evens out lighting in the base colour | number, 0 to 1 |
| `seamless` | Width of the edge blend that makes it tile | number, 0 to 0.45 |
| `tileMetres` | Real width of the tile in metres; 0 is unknown | number, 0 to 64 |
| `midRelief` | Least share of relief from seams, chips and dents | number, 0 to 0.8 |
| `detailEvenness` | Lifts fine relief in quiet areas | number, 0 to 1 |
| `roughnessAlbedoLimit` | How far roughness may follow brightness; 1 is no limit | number, 0 to 1 |
| `substrateRelief` | Fine unevenness of paint, flat preset only | number, 0 to 1 |
| `nativeDetail` | Fine roughness detail above 1024 pixels | number, 0 to 1 |
| `seamlessMode` | How the edges are joined: cut for bricks and planks, blend for sand and noise | cut, blend |
| `repair` | Rebuild the base colour so it tiles | off, auto, quilt, blend |
| `tile` | Treat the edges as repeating | yes or no |
| `bentNormal` | Also write a bent normal map | yes or no |
| `directx` | Write normals with green pointing down (DirectX) | yes or no |
| `invertHeight` | Dark areas are raised instead of bright ones | yes or no |
| `license` | License of the picture, such as CC0-1.0 | text |
| `commercialUse` | Whether the picture may be used commercially | yes, no, unknown |

| Result | Meaning | Kind |
|---|---|---|
| `asset` | The new material | JSON object |
| `size` | Width of the maps | whole number |
| `recipe` | The settings used | JSON object |

### material.inspect

Show a material's maps, settings and problems. Only reads.

`gametools material inspect <material>`

| Input | Meaning | Kind |
|---|---|---|
| `material` | The material | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `asset` | The material | JSON object |
| `state` | Whether its files are current | text |
| `facts` | What its files say | JSON object |

### material.presets

List the material presets. Only reads. Needs no project.

`gametools material presets`

| Result | Meaning | Kind |
|---|---|---|
| `presets` | Each preset's id, title and category | list |

### material.preview

Make a small picture of one map, 1024 pixels or less. Only reads.

`gametools material preview <material> [--map <map>] [--maxPixel <maxPixel>]`

| Input | Meaning | Kind |
|---|---|---|
| `material` | The material | asset, required |
| `map` | The map to show | albedo, height, normal, roughness, ao, cavity, convexity, slope, edge, bent_normal, orm, default albedo |
| `maxPixel` | Longest side in pixels | whole number, 16 to 1024, default 512 |

| Result | Meaning | Kind |
|---|---|---|
| `map` | The map shown | text |

## motion

### motion.check

Check that a motion project opens, keeps a sound history and gives a working controller. Only reads.

`gametools motion check <motion> [--quality]`

| Input | Meaning | Kind |
|---|---|---|
| `motion` | The motion project | asset, required |
| `quality` | Also look for jumps, sliding feet and other faults in each clip | yes or no, default false |

| Result | Meaning | Kind |
|---|---|---|
| `frames` | Frames at 60 Hz | whole number |
| `joints` | Joints in the skeleton | whole number |
| `clips` | Name and frames of each clip | list |
| `contacts` | Planted frames of each foot | JSON object |
| `cleanup` | What foot cleaning did | JSON object |
| `retarget` | How the motion fits the rig | JSON object |
| `quality` | The tool's clip report | JSON object |

### motion.create

Make a motion project from animation clips, or copy in an existing .nmotionproject file. Writes files.

`gametools motion create <name> [clips] [--from <from>] [--bvhScale <bvhScale>] [--bvhRoot <bvhRoot>] [--rig <rig>] [--license <license>] [--commercialUse <commercialUse>]`

| Input | Meaning | Kind |
|---|---|---|
| `name` | Name of the new asset | text, required |
| `clips` | A .bvh, .glb or .gltf file, or a folder of them; the tool's generated motion if left out | existing path |
| `from` | A .nmotionproject file to copy, with its history | existing path |
| `bvhScale` | Meters for one unit in a BVH file; 0.01 if left out | number, 0.001 to 1 |
| `bvhRoot` | How to read a BVH root with an offset and a position; channel if left out | channel, add |
| `rig` | A rig .json, .glb or .gltf file to move the motion onto | existing path |
| `license` | License of the clips, such as CC0-1.0 | text |
| `commercialUse` | Whether the clips may be used commercially | yes, no, unknown |

| Result | Meaning | Kind |
|---|---|---|
| `asset` | Its id | text |
| `facts` | What is in it | JSON object |

### motion.export

Write files a game or Blender can load from a motion project or a training run. Writes files.

`gametools motion export <motion> [--format <format>] [--profile <profile>] [--name <name>]`

| Input | Meaning | Kind |
|---|---|---|
| `motion` | The motion project or run | asset, required |
| `format` | nmotion is the controller; glb and bvh are animation clips; networks and metrics need a run | nmotion, nmotiondb, nmguide, nmclock, nbref, glb, bvh, cloth, runtime, networks, metrics, default nmotion |
| `profile` | Folder inside Exports | text, default motion |
| `name` | Name of the file or folder; the asset's name if left out | text |

| Result | Meaning | Kind |
|---|---|---|
| `file` | Where it is | text |
| `origin` | Tool, sources and licenses | JSON object |

### motion.inspect

Show the clips, controls, tags and history of a motion project, or the results of a training run. Only reads.

`gametools motion inspect <motion>`

| Input | Meaning | Kind |
|---|---|---|
| `motion` | The motion project or run | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `facts` | What is in it | JSON object |
| `state` | Whether the file is current | text |

### motion.preview

Make a small picture of one frame of a motion project. Only reads.

`gametools motion preview <motion> [--view <view>] [--time <time>] [--maxPixel <maxPixel>]`

| Input | Meaning | Kind |
|---|---|---|
| `motion` | The motion project | asset, required |
| `view` | clip is the source motion; match is what the controller picks | clip, match, default clip |
| `time` | Where in the motion, from 0 to 1 | number, 0 to 1, default 0.25 |
| `maxPixel` | Longest side in pixels | whole number, 16 to 1024, default 512 |

| Result | Meaning | Kind |
|---|---|---|
| `view` | What the picture shows | text |

### motion.set

Change one control, switch or clip range of a motion project. Writes files.

`gametools motion set <motion> <setting> <value>`

| Input | Meaning | Kind |
|---|---|---|
| `motion` | The motion project | asset, required |
| `setting` | Such as speed, footPosition, cleanFeet, up, tag or clip.1.trim | text, required |
| `value` | The new value | text, required |

| Result | Meaning | Kind |
|---|---|---|
| `before` | The old value | text |
| `changed` | False when it already had this value | yes or no |

### motion.train

Train small networks that replace the motion database, on the CPU. It can be stopped but not resumed. Starts a GPU job and returns its number. From the CLI or an agent, it waits for a person's approval.

`gametools motion train <motion> [--name <name>] [--conditioned]`

| Input | Meaning | Kind |
|---|---|---|
| `motion` | The motion project | asset, required |
| `name` | Name of the new run; the project's name if left out | text |
| `conditioned` | Use the conditioned fit; the project's own setting if left out | yes or no |

| Result | Meaning | Kind |
|---|---|---|
| `frames` | Frames it learns from | whole number |
| `conditionedFit` | Which fit is used | yes or no |
| `timeLimit` | Seconds before it is stopped | number |
| `diskEstimate` | Bytes needed | whole number |

## project

### project.export

Export assets for a game engine. Writes files.

`gametools project export [--profile <profile>] [--profileFile <profileFile>] [--assets <assets>] [--name <name>]`

| Input | Meaning | Kind |
|---|---|---|
| `profile` | An engine profile, such as generic or blender, or the name of a file in the project's Profiles folder | text |
| `profileFile` | An engine profile file, instead of a name | existing path |
| `assets` | Names or ids. Otherwise every asset the profile has a format for | list |
| `name` | The new folder under Exports/<profile>/ | text, default Export |

| Result | Meaning | Kind |
|---|---|---|
| `folder` | The new folder | text |
| `assets` | What was exported, with formats | list |
| `profile` | The profile's name, its hash, and whether it came from the project, the shared folder, Game Tools or a file | JSON object |

### project.info

Describe the open project. Only reads.

`gametools project info`

| Result | Meaning | Kind |
|---|---|---|
| `root` | Where the project is | text |
| `assets` | How many assets it has | whole number |
| `kinds` | How many of each kind | JSON object |
| `attention` | Assets that are not up to date | list |
| `jobs` | Jobs that are not finished | whole number |

### project.init

Make a new project folder. Writes files. Only a person may run it. Needs no project.

`gametools project init <folder>`

| Input | Meaning | Kind |
|---|---|---|
| `folder` | The new folder | text, required |

| Result | Meaning | Kind |
|---|---|---|
| `root` | Where the project is | text |

### project.outdated

List the assets that are out of date, sources first. Only reads.

`gametools project outdated`

| Result | Meaning | Kind |
|---|---|---|
| `assets` | The assets in the order to rebuild them. Each has: id, name, kind, the command to run, whether it is a job and uses the gpu, timeLimit in seconds, diskEstimate in bytes, follows when it is only out of date after its sources are rebuilt, after with the ids of those sources, and problem when it can't be rebuilt | list |

### project.redo

Redo the last undone step. Writes files.

`gametools project redo`

| Result | Meaning | Kind |
|---|---|---|
| `step` | The name of the step | text |

### project.undo

Undo the last step in the project. Writes files.

`gametools project undo`

| Result | Meaning | Kind |
|---|---|---|
| `step` | The name of the step | text |

## skin

### skin.check

Check that a skin project opens, keeps a sound history and can be solved at its bend. Nothing is trained. Only reads.

`gametools skin check <skin>`

| Input | Meaning | Kind |
|---|---|---|
| `skin` | The skin project | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `metrics` | What the tool measured, such as the volume and the energy | JSON object |
| `triangles` | Triangles in the preview | whole number |

### skin.create

Make a skin project for one joint that bends around one axis, or copy in an existing .nskinproject file. Writes files.

`gametools skin create <name> [--from <from>] [--mesh <mesh>] [--contacts <contacts>] [--joint <joint>] [--axis <axis>] [--license <license>] [--commercialUse <commercialUse>]`

| Input | Meaning | Kind |
|---|---|---|
| `name` | Name of the new asset | text, required |
| `from` | A .nskinproject file to copy, with its history | existing path |
| `mesh` | A rigged .glb or .gltf character; the sample arm if left out | existing path |
| `contacts` | A .json file with contact shapes, for the solver only | existing path |
| `joint` | Which joint of the character bends, counted from 0. Only this one is corrected | whole number, 0 to 4095 |
| `axis` | The one axis it bends around | x, y, z |
| `license` | License of the character, such as CC0-1.0 | text |
| `commercialUse` | Whether the character may be used commercially | yes, no, unknown |

| Result | Meaning | Kind |
|---|---|---|
| `asset` | Its id | text |
| `facts` | What is in it | JSON object |

### skin.export

Write files a game can load from a finished training, or the solver's pose of a skin project as OBJ. Writes files.

`gametools skin export <skin> [--format <format>] [--profile <profile>] [--name <name>]`

| Input | Meaning | Kind |
|---|---|---|
| `skin` | The training, or the skin project for obj | asset, required |
| `format` | nskinmodel for a training and obj for a skin project if left out | obj, nskinmodel, elastic, gltf, glb, cloth |
| `profile` | Folder inside Exports | text, default skin |
| `name` | Name of the file; the asset's name if left out | text |

| Result | Meaning | Kind |
|---|---|---|
| `file` | Where it is | text |
| `origin` | Tool, sources and licenses | JSON object |

### skin.inspect

Show the joint, the settings and the runs of a skin project, or the results of a training. Only reads.

`gametools skin inspect <skin>`

| Input | Meaning | Kind |
|---|---|---|
| `skin` | The skin project or training | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `facts` | What is in it | JSON object |
| `state` | Whether the file is current | text |

### skin.preview

Make a small picture of a skin project, or of a training's learned skin. Nothing is trained. Only reads.

`gametools skin preview <skin> [--view <view>] [--bend <bend>] [--maxPixel <maxPixel>]`

| Input | Meaning | Kind |
|---|---|---|
| `skin` | The skin project or training | asset, required |
| `view` | What to show of a project: two plain blends, or the solver's result. A training always shows the learned skin | character, lattice, linear, dual, solve |
| `bend` | Bend in degrees; the project's own if left out | number, 0 to 135 |
| `maxPixel` | Longest side in pixels | whole number, 16 to 1024, default 384 |

| Result | Meaning | Kind |
|---|---|---|
| `view` | What it shows | text |

### skin.set

Change one setting of a skin project. Writes files.

`gametools skin set <skin> <setting> <value>`

| Input | Meaning | Kind |
|---|---|---|
| `skin` | The skin project | asset, required |
| `setting` | Such as bend, stiffness, cell, joint, axis or guardedTraining | text, required |
| `value` | The new value | text, required |

| Result | Meaning | Kind |
|---|---|---|
| `before` | The old value | text |
| `changed` | False when it already had this value | yes or no |

### skin.train

Train the correction for the skin's one joint and one axis. It can be stopped but not resumed. Starts a GPU job and returns its number. From the CLI or an agent, it waits for a person's approval.

`gametools skin train <skin> [--name <name>] [--elastic] [--cloth]`

| Input | Meaning | Kind |
|---|---|---|
| `skin` | The skin project to train | asset, required |
| `name` | Name of the new training; the project's name if left out | text |
| `elastic` | Also make the model with elastic contacts | yes or no, default false |
| `cloth` | Also make the corrected body cache, a full cycle at 60 Hz, which can be large | yes or no, default false |

| Result | Meaning | Kind |
|---|---|---|
| `timeLimit` | Seconds before it is stopped | number |
| `diskEstimate` | Bytes needed | whole number |

## terrain

### terrain.check

Check that a landscape opens, keeps a sound history and can be built. Only reads.

`gametools terrain check <terrain> [--full]`

| Input | Meaning | Kind |
|---|---|---|
| `terrain` | The landscape | asset, required |
| `full` | Build it at its full size, which takes longer | yes or no, default false |

| Result | Meaning | Kind |
|---|---|---|
| `metrics` | What the tool measured, such as the peak and the rivers | JSON object |
| `triangles` | Triangles in the preview | whole number |

### terrain.create

Make a landscape, or copy in an existing .terrainproject file. Writes files.

`gametools terrain create <name> [--from <from>] [--heights <heights>] [--landform <landform>] [--size <size>] [--seed <seed>]`

| Input | Meaning | Kind |
|---|---|---|
| `name` | Name of the new asset | text, required |
| `from` | A .terrainproject file to copy, with its history | existing path |
| `heights` | A square height map to start from. A .pgm or .r16 is resampled to size, a .u16 keeps its own | existing path |
| `landform` | The shape of the ground; valley if left out | valley, highlands, canyon, caldera, islands |
| `size` | Samples along each side, 1 m apart; 257 if left out | 65, 129, 257, 513, 1025, 2049 |
| `seed` | Another seed gives another landscape | whole number, 0 to 999 |

| Result | Meaning | Kind |
|---|---|---|
| `asset` | Its id | text |
| `facts` | What is in it | JSON object |

### terrain.export

Write files a game can load: a terrain folder, height and weight maps, or traversal maps. Writes files.

`gametools terrain export <terrain> [--format <format>] [--mesh <mesh>] [--glb] [--maxGrade <maxGrade>] [--maxDepth <maxDepth>] [--profile <profile>] [--name <name>]`

| Input | Meaning | Kind |
|---|---|---|
| `terrain` | The landscape | asset, required |
| `format` | terrain has everything, with a glTF mesh | terrain, maps, traversal, default terrain |
| `mesh` | Vertices along each side of the mesh; terrain only | 65, 129, 257, 513, 1025 |
| `glb` | Also write the mesh as scene.glb; terrain only | yes or no, default false |
| `maxGrade` | Steepest slope one can walk, in percent; traversal only | whole number, 0 to 1000 |
| `maxDepth` | Deepest water one can cross, in millimeters; traversal only | whole number, 0 to 65535 |
| `profile` | Folder inside Exports | text, default terrain |
| `name` | Name of the folder; the asset's name if left out | text |

| Result | Meaning | Kind |
|---|---|---|
| `file` | Where it is | text |
| `origin` | Tool, sources and licenses | JSON object |

### terrain.inspect

Show the controls, strokes, plants, caves and history of a landscape. Only reads.

`gametools terrain inspect <terrain>`

| Input | Meaning | Kind |
|---|---|---|
| `terrain` | The landscape | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `facts` | What is in it | JSON object |
| `state` | Whether the file is current | text |

### terrain.preview

Make a small picture of a landscape from above. Only reads.

`gametools terrain preview <terrain> [--view <view>] [--maxPixel <maxPixel>]`

| Input | Meaning | Kind |
|---|---|---|
| `terrain` | The landscape | asset, required |
| `view` | What the colors show | shaded, surface, rivers, wetness, strata, default shaded |
| `maxPixel` | Longest side in pixels | whole number, 16 to 1024, default 257 |

| Result | Meaning | Kind |
|---|---|---|
| `view` | What the colors show | text |

### terrain.set

Change one control, stroke or plant layer of a landscape. Writes files.

`gametools terrain set <terrain> <setting> <value>`

| Input | Meaning | Kind |
|---|---|---|
| `terrain` | The landscape | asset, required |
| `setting` | Such as rain, size, landform, stroke.1.strength or scatter.ground-cover.density | text, required |
| `value` | The new value | text, required |

| Result | Meaning | Kind |
|---|---|---|
| `before` | The old value | text |
| `changed` | False when it already had this value | yes or no |

### terrain.train

Train a network that estimates erosion. It can be stopped but not resumed. Starts a GPU job and returns its number. From the CLI or an agent, it waits for a person's approval.

`gametools terrain train <name> [--network <network>] [--steps <steps>]`

| Input | Meaning | Kind |
|---|---|---|
| `name` | Name of the new model | text, required |
| `network` | unet trains on the GPU; small is fitted on the CPU and always gives the same model | unet, small, default unet |
| `steps` | Training steps for unet; 64 if left out | whole number, 1 to 2048 |

| Result | Meaning | Kind |
|---|---|---|
| `network` | Which network | text |
| `timeLimit` | Seconds before it is stopped | number |
| `diskEstimate` | Bytes needed | whole number |

## texture

### texture.decode

Write a neural texture's channels as pictures. Writes files.

`gametools texture decode <texture> [--mip <mip>] [--profile <profile>] [--name <name>]`

| Input | Meaning | Kind |
|---|---|---|
| `texture` | The neural texture | asset, required |
| `mip` | Size step: 0 is full size, each step halves it | whole number, 0 to 9, default 0 |
| `profile` | Folder inside Exports | text, default decoded |
| `name` | Name of the export; the texture's name if left out | text |

| Result | Meaning | Kind |
|---|---|---|
| `folder` | Where it is | text |
| `origin` | Tool, sources and licenses | JSON object |

### texture.inspect

Show a neural texture's channels and size. Only reads.

`gametools texture inspect <texture>`

| Input | Meaning | Kind |
|---|---|---|
| `texture` | The neural texture | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `asset` | The texture | JSON object |
| `state` | Whether its file is current | text |
| `facts` | What its file says | JSON object |

### texture.preview

Make a small picture of one channel, 1024 pixels or less. Only reads.

`gametools texture preview <texture> [--channel <channel>] [--maxPixel <maxPixel>]`

| Input | Meaning | Kind |
|---|---|---|
| `texture` | The neural texture | asset, required |
| `channel` | The channel to show | albedo, normal, roughness, ambientOcclusion, height, metallic, emissive, bentNormal, cavity, opacity, default albedo |
| `maxPixel` | Longest side in pixels | whole number, 16 to 1024, default 512 |

| Result | Meaning | Kind |
|---|---|---|
| `channel` | The channel shown | text |

### texture.report

Measure how close a neural texture is to its material. Only reads.

`gametools texture report <texture> [--material <material>]`

| Input | Meaning | Kind |
|---|---|---|
| `texture` | The neural texture | asset, required |
| `material` | The material to compare with; the one it was trained from if left out | asset |

| Result | Meaning | Kind |
|---|---|---|
| `meanPSNR` | Average quality in dB at full size; higher is closer | number |
| `mips` | Quality of every channel at every size | list |
| `sameMaterial` | Whether the material is unchanged since training | yes or no |

### texture.scan

Show what training on a material would use, and any problems. Only reads.

`gametools texture scan <material>`

| Input | Meaning | Kind |
|---|---|---|
| `material` | The material | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `trainable` | Whether it can be trained | yes or no |
| `size` | Width it would train at | whole number |
| `channels` | Each channel, its file and size | list |
| `problems` | What is wrong or left out | list |
| `presets` | File size for each preset | list |

### texture.train

Train a neural texture from a material. It can be stopped but not resumed. Starts a GPU job and returns its number. From the CLI or an agent, it waits for a person's approval.

`gametools texture train <material> [--name <name>] [--length <length>] [--preset <preset>] [--seed <seed>] [--maxSize <maxSize>] [--backend <backend>] [--steps <steps>]`

| Input | Meaning | Kind |
|---|---|---|
| `material` | The material | asset, required |
| `name` | Name of the new texture; the material's name if left out | text |
| `length` | How long to train | preview, standard, thorough, default standard |
| `preset` | Quality against file size | quality-plus, quality, balanced, compact, default quality |
| `seed` | Start value; the same seed gives the same start | whole number, 0 to 9007199254740991, default 1 |
| `maxSize` | Train at this width at most | whole number, 16 to 8192 |
| `backend` | What to train on; cpu is slower and gives the same file every time | auto, gpu, cpu, default auto |
| `steps` | Exact number of steps, in place of length | whole number, 1 to 1000000 |

| Result | Meaning | Kind |
|---|---|---|
| `steps` | Training steps | whole number |
| `size` | Width it trains at | whole number |
| `fileBytes` | Size of the finished file | whole number |
| `timeLimit` | Seconds before it is stopped | number |
| `diskEstimate` | Bytes needed | whole number |
| `memoryBytes` | Memory needed | whole number |

## voxel

### voxel.bake

Bake a project into a .svo octree. A project set to use Metal waits for approval. Starts a job and returns its number.

`gametools voxel bake <voxel> [--name <name>] [--format <format>] [--previous <previous>]`

| Input | Meaning | Kind |
|---|---|---|
| `voxel` | The voxel project | asset, required |
| `name` | Name of the new bake; the project's name if left out | text |
| `format` | svo is one snapshot; stream has a version for each chunk and says whether it is solid | svo, stream, default svo |
| `previous` | An older stream; chunks that did not change keep their version. stream only | asset |

| Result | Meaning | Kind |
|---|---|---|
| `lane` | cpu, or gpu when the project uses Metal | text |
| `cells` | About how many cells it will have | whole number |
| `timeLimit` | Seconds before it is stopped | number |
| `diskEstimate` | Bytes needed | whole number |

### voxel.check

Check that a voxel project opens, keeps a sound history and can be voxelized, or that a bake is whole. It does not bake. Only reads.

`gametools voxel check <voxel>`

| Input | Meaning | Kind |
|---|---|---|
| `voxel` | The voxel project or a finished bake | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `metrics` | What the tool measured, such as the preview cells | JSON object |
| `cells` | About how many cells a bake will have | whole number |

### voxel.create

Make a voxel project from a mesh or a terrain folder, or copy in an existing .svoproject file. Writes files.

`gametools voxel create <name> [--from <from>] [--mesh <mesh>] [--distanceBricks] [--cell <cell>] [--solid] [--license <license>] [--commercialUse <commercialUse>]`

| Input | Meaning | Kind |
|---|---|---|
| `name` | Name of the new asset | text, required |
| `from` | A .svoproject file to copy, with its history, or a .svobake recipe beside its mesh | existing path |
| `mesh` | An .obj, .gltf, .glb or .svo file, or a .terrain or .voxelscan folder. The tool's sample if left out | existing path |
| `distanceBricks` | Read the caves of a .terrain folder as a solid volume | yes or no, default false |
| `cell` | Cell size in centimeters | number, 0.5 to 100 |
| `solid` | Fill the inside of a closed mesh | yes or no |
| `license` | License of the mesh, such as CC0-1.0 | text |
| `commercialUse` | Whether the mesh may be used commercially | yes, no, unknown |

| Result | Meaning | Kind |
|---|---|---|
| `asset` | Its id | text |
| `facts` | What is in it | JSON object |

### voxel.export

Write a finished bake for a game: the octree, or occluders, density or far-field boxes made from it. Writes files.

`gametools voxel export <bake> [--format <format>] [--cap <cap>] [--factor <factor>] [--occupancy] [--level <level>] [--merge] [--profile <profile>] [--name <name>]`

| Input | Meaning | Kind |
|---|---|---|
| `bake` | A finished bake from voxel.bake | asset, required |
| `format` | svo is the bake itself; flat turns a stream into one snapshot; occluders and density need a solid stream | svo, flat, occluders, density, farfield, default svo |
| `cap` | Most boxes in each 16 m tile; occluders only | whole number, 1 to 2000000 |
| `factor` | Voxels along each sample, a power of two; density only | whole number, 1 to 1024 |
| `occupancy` | Store one bit for each sample instead of a distance; density only | yes or no, default false |
| `level` | Octree level of the boxes; farfield only | whole number, 0 to 10 |
| `merge` | Join boxes that touch; farfield only | yes or no, default false |
| `profile` | Folder inside Exports | text, default voxel |
| `name` | Name of the file; the asset's name if left out | text |

| Result | Meaning | Kind |
|---|---|---|
| `file` | Where it is | text |
| `origin` | Tool, sources and licenses | JSON object |

### voxel.inspect

Show the source, settings, edits and history of a voxel project, or the grid of a bake. Only reads.

`gametools voxel inspect <voxel>`

| Input | Meaning | Kind |
|---|---|---|
| `voxel` | The voxel project or a finished bake | asset, required |

| Result | Meaning | Kind |
|---|---|---|
| `facts` | What is in it | JSON object |
| `state` | Whether the file is current | text |

### voxel.preview

Make a small picture of a voxel project or a finished bake. Only reads.

`gametools voxel preview <voxel> [--view <view>] [--maxPixel <maxPixel>]`

| Input | Meaning | Kind |
|---|---|---|
| `voxel` | The voxel project or a finished bake | asset, required |
| `view` | What the colors show; a bake only has shaded | shaded, normals, chunks, depth, default shaded |
| `maxPixel` | Longest side in pixels | whole number, 16 to 1024, default 256 |

| Result | Meaning | Kind |
|---|---|---|
| `view` | What the colors show | text |

### voxel.set

Change one setting of a voxel project, or add or remove a solid edit. Writes files.

`gametools voxel set <voxel> <setting> <value>`

| Input | Meaning | Kind |
|---|---|---|
| `voxel` | The voxel project | asset, required |
| `setting` | Such as cell, scale, solid, metal, pose, edit.add or edit.remove | text, required |
| `value` | The new value; an edit is written as cut,0,1,0,0.5 | text, required |

| Result | Meaning | Kind |
|---|---|---|
| `before` | The old value; for edits, how many there were | text |
| `changed` | False when it already had this value | yes or no |
