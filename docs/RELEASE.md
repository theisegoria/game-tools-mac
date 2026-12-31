# Making a release

1. `script/build.sh GameToolsApp build Release` builds `build/DerivedData/Build/Products/Release/Game Tools.app` for Apple silicon
   and macOS 27. The `.dSYM` files beside it turn crash reports into names and lines. Keep them; they are not part of the app.
2. `script/check_release.sh` reads that app and never opens it. It fails when
   - the signature is broken, the hardened runtime is missing, or a debugger could attach;
   - it holds debug libraries, model weights, or names of folders on this Mac;
   - a linked tool's NOTICE or THIRD_PARTY_NOTICES.md is not on the Licenses page;
   - its commands differ from `docs/COMMANDS.md`;
   - this repository or a linked tool has uncommitted changes, or a tool is not at the commit in `tools.lock.json`.

## Distribution

- Decide the version: `MARKETING_VERSION` in `targets/app.yml`. It is 0.1.
- Check the tag against the tested source commit and review the installer contents. Include the app, sample and licenses. Keep build logs, signing settings, archives and debugging symbols off the download page.
- Turn on private vulnerability reporting in the public repository's settings. SECURITY.md sends people there.
- Sign with a Developer ID certificate. The build is signed only for this Mac. The helper goes first, then the app:
  `codesign --force --options runtime --timestamp --sign "Developer ID Application" "<app>/Contents/MacOS/gametools"`, then `"<app>"`.
- Notarize. Store the password once with `xcrun notarytool store-credentials <profile>`. Then:
  `ditto -c -k --keepParent "<app>" GameTools.zip`, `xcrun notarytool submit GameTools.zip --keychain-profile <profile> --wait`,
  `xcrun stapler staple "<app>"`, and pack the stapled app again.
- Xcode can also submit a Developer ID archive that contains both executables. Validate the ticket on the exported app and the copy installed from the final image. Check the command list and exercise MCP on a disposable copy of the sample.
- Open the finished app on another Mac before general availability. Mark a single-Mac preview clearly in the release notes.
