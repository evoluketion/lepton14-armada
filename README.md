# Lepton 14 (DCL-Armada)

A Steam compatibility tool that runs Android apps on [Armada](https://github.com/armada-os/armada)
with Steam's Lepton 14 (app 5181730) instead of the Android 11 Lepton that Armada's own
`Lepton (Armada)` wraps. It is maintained alongside
[Decky Compat Loader](https://github.com/evoluketion/decky-compat-loader) (DCL) and is not part of
Armada or made by its developers.

It is Armada's `lepton-armada` wrapper, pointed at Lepton 14: controllers, phone density, the home
folder and SD cards, split APKs and keeping app data between launches all carry over. The second
screen and Armada's own file picker build do not, because Armada builds those for Android 11.

Lepton 14's Android ignores a controller's real stick ranges, which pins the sticks and drops the
right stick and triggers. The tool fixes this by patching a copy of `libinputreader.so` using
`lepton14_dcl/libinputreader.patch`. Steam's install is left untouched. The patch is found by the
code around it, not by a fixed offset, so it survives Lepton 14 updates that only rebuild the library.
If an update changes that code, the tool logs a warning and leaves the library as it is, and the
sticks stop working until the patch file is updated.

Lepton 14 normally shows only the app's own windows, and the screen freezes when another app's window
covers them, such as Android's file picker or Settings. The tool shows all of Android instead, as Valve's
development containers do, so Android's status and navigation bars can appear over an app.

Lepton 14 delivers an app's frames unevenly, some a screen refresh early or late. The tool turns off the
timing feedback that causes this, so a steady 30 or 60 fps game reaches the screen evenly.

Apps that request All files access get it at every launch. They can then read and change your home
folder and SD cards, and turning it off in Android only lasts until the next launch.

Each release names the Lepton 14 build it was tested with in `lepton14_dcl/tested-lepton`. When
Steam has that build fully installed, the tool keeps a copy of it in
`~/.local/share/lepton14-dcl/lepton/` and runs the copy from then on, so a Lepton 14 update from
Steam, or its removal, does not change what apps run on. On a btrfs drive such as SteamOS's or
Armada's home, the copy shares its data with Steam's install. If Steam only has another build, the
tool runs that one, untested, and says so in `~/.local/share/lepton14-dcl/launch.log`.

## Install

1. Install Lepton 14 from a desktop terminal: `steam steam://install/5181730`
2. Copy the `lepton14_dcl` folder to `~/.local/share/Steam/compatibilitytools.d/`
3. Restart Steam, then set an app's compatibility tool to "Lepton 14 (DCL-Armada)"

Decky Compat Loader does step 2 with a button, offers the Steam restart, and keeps the tool updated.

Releases before 0.2.0 were named "Lepton 14 (Armada)", with the folder `lepton14_armada` and data in
`~/.local/share/lepton14-armada`. Decky Compat Loader moves games set to the old name over to the new
one after the Steam restart and then removes the old folder; the tool moves the old data on its first
launch.

## Tests

    bash tests/wrapper-test.sh

## Releases

Publish a GitHub release tagged `v<version>` and CI attaches `lepton14_dcl-<version>.tar.gz` and its
`.sha256sum`. To build the same archive locally: `./scripts/package.sh <version>`.

## Upstream

`lepton14_dcl/` and `tests/wrapper-test.sh` started as copies of Armada's files at the commit in
`UPSTREAM`. Like those files, this repository is licensed GPL-2.0-or-later (see `LICENSE`).
Split APK installation on Lepton 14 v3.3.11 follows Armada's Lepton 3.3 support,
[armada-os/armada#1163](https://github.com/armada-os/armada/pull/1163).
