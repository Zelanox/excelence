# Publishing a client update

Run these on the server PC. (During development replace `excelence-server` with `python server_entry.py`.)

## Publish

```
excelence-server publish-update --version 1.2.0 --build 7 --notes "Faster sorting" ^
  --windows C:\builds\excelence-windows.zip --android C:\builds\app-release.apk
```

- `--version` is three numbers. `--build` is the number after the `+` in the app's `pubspec.yaml` version (1.2.0+7) and must always go up.
- Give one or both packages. The Windows one is a zip of the Flutter `Release` folder; the Android one is the release APK, always built with the same keystore.
- `--minimum-build N` makes the update required for apps whose build is below N.
- Nothing is published unless every check passes; the message says what to fix. The server keeps running and needs no restart.

## Check

```
excelence-server update-status
```

Shows the version, build and file the apps are offered for each platform.

## Where the files go

`updates` next to the server (`excelence-server config set updates D:\ExcelenceUpdates` moves it; restart afterwards). It holds the packages and `manifest.json`. Do not edit them by hand: publish again instead.

## Checking it from another machine

With the access token: `GET http://<server>:8000/updates/manifest` returns the manifest. The app side (check, offer, download, install) is phase 2.

## What goes in the Windows package

Zip the **contents** of `frontend\build\windows\x64\runner\Release` (so `frontend.exe` and `data\` are at the top of the zip; one wrapping folder is also accepted). Build it with the version and build number you will publish (`version: 1.2.0+7` in `pubspec.yaml`, or `flutter build windows --build-name 1.2.0 --build-number 7`). The app compares its own build number with the published one.

```
Compress-Archive -Path frontend\build\windows\x64\runner\Release\* -DestinationPath excelence-windows.zip -Force
excelence-server publish-update --version 1.2.0 --build 7 --notes "What changed" --windows excelence-windows.zip
```

## What the person sees

At start the app checks quietly; Help > Check for updates always answers. Update now downloads, saves unsaved work, closes, replaces the app folder and starts the new version. The old folder stays beside it as `<folder>.old` (and `<folder>.update.log` says what happened) until the next update.

The app folder must be one the person can write to (for example an unzipped Release folder on E:\), not Program Files.
