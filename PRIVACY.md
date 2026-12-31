# Privacy

Game Tools works on your Mac. It has no account, no analytics, no advertising and no server of ours. It doesn't check for updates.

## What stays on your Mac

| What | Where |
|---|---|
| Your assets, exports, jobs, logs, steps and removed items | In the project folder, partly in its hidden folder `.gametools` |
| Approvals, allowed links to outside files, and locks | `~/Library/Application Support/GameTools` |
| Recent projects and settings | The app's preferences |
| Files sent with **Send to Game** | `~/Library/Application Support/StudioLink`, for a game on the same Mac |
| Paired iPhones and the secret for the Mac's certificate | Your keychain |

Removed assets stay in the project until you choose **File > Empty Removed Items…**.

**Before you share a project:** a linked asset names its full path on your Mac, and job logs can name folders too. The project also keeps earlier versions. For a game or a colleague,
share the `Exports` folder instead. Its notes give only the file names of sources.

## Agents

`gametools mcp` talks only to the program that started it, on your Mac. That program may send what it reads to a company, for example your text, asset names and pictures. Its own privacy
terms count for that. An agent reads only the project and the folders you name with `--allow-read`.

## The iPhone link

The iPhone app is not released, but its source is here. On the Mac, the link is off until you turn on **Allow paired iPhones** in Settings.

- **Local only.** The phone and the Mac talk directly on your network, encrypted with TLS 1.3. Nothing goes over the internet.
- **While it is on,** the Mac announces its name and a random id to everyone on that network. Many Macs are named after their owner. You can change the name in System Settings.
- **Pairing** takes a QR code and your yes at the Mac. The Mac keeps the phone's name, its public keys, and when it was paired and last seen.
- **The Mac sends a paired phone:** the name of the project in front, its assets' names and states, small pictures, single asset files the phone asks for, and
  jobs with their settings. A file outside the project shows only its name.
- **The phone sends the Mac:** its name, requests, signed approvals, and the captures you choose to send.
- **Remove…** in Settings ends a phone's access at once.

**Receive from a Studio App…** is separate. It takes a capture from the iPhone apps of four of the tools. It listens only while its window is open, and each transfer needs a new code and your yes.

## Captures of faces, bodies and rooms

A capture can show a real person or a home: face movement, voice, body movement, or the shape and pictures of a room. It goes from the phone to your Mac and nowhere else. What becomes
part of an asset stays in the project and its exports, so ask people before you record or share them.

Game Tools uses face data only to make the asset you asked for. It never uses it to recognize a person, and never sends it to us or anyone else.

Face ID and Touch ID stay in iOS. The phone only learns whether the check succeeded.

## Apple

macOS may send crash reports to Apple if you allowed that in System Settings. That is between you and Apple.

Questions about this page: open an issue, without private data in it.
