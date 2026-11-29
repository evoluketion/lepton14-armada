# Lepton 14 (Armada)

A Steam compatibility tool that runs Android apps on [Armada](https://github.com/armada-os/armada)
with Steam's Lepton 14 (app 5181730) instead of the Android 11 Lepton that Armada's own
`Lepton (Armada)` wraps.

It is Armada's `lepton-armada` wrapper, pointed at Lepton 14: controllers, phone density, the home
folder and SD cards, split APKs and keeping app data between launches all carry over. The second
screen and the file picker fix do not, because Armada builds those for Android 11.

## Install

1. Install Lepton 14 from a desktop terminal: `steam steam://install/5181730`
2. Copy the `lepton14_armada` folder to `~/.local/share/Steam/compatibilitytools.d/`
3. Restart Steam, then set an app's compatibility tool to "Lepton 14 (Armada)"

## Tests

    bash tests/wrapper-test.sh

## Upstream

`lepton14_armada/` and `tests/wrapper-test.sh` started as copies of Armada's files at the commit in
`UPSTREAM`. Like those files, this repository is licensed GPL-2.0-or-later (see `LICENSE`).
