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
