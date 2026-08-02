# My MTMR Touch Bar

A fast, compact and customisable Touch Bar preset for [MTMR](https://mtmr.app/).

![The preset running on a MacBook Touch Bar](assets/touchbar-in-action.png)

_Captured from the real preset. The exact buttons depend on the features you select and the devices currently connected._

## Why I built this

I wanted my Touch Bar to feel like a native control strip, not a row of tiny status reports. Other presets I tried were either covered in labels or became slow because they repeatedly checked Bluetooth devices, VPN state, browser tabs or Accessibility UI.

This preset grew out of fixing those frustrations one by one. It keeps the interface icon-first, makes taps feel immediate, separates track controls from ten-second seeking, supports individual browser media sessions, and lets each person install only the features they actually use.

## Features

- Keyboard-backlight control
- Built-in MacBook display brightness
- System volume
- Previous, next, play/pause and ±10-second media controls
- A Now Playing panel with per-app and per-browser-tab controls
- Browser favicons for active media tabs
- Speaker/earbud output switching
- Galaxy Buds2 Pro ANC, off and transparency modes
- X-VPN connection control
- Super Productivity current-task display
- Automatic startup and crash recovery through `launchd`

## Quick start

Install the required packages:

```bash
brew install jq
brew install --cask mtmr
xcode-select --install
```

Then clone and run the interactive installer:

```bash
git clone https://github.com/AleesJaved/my-mtmr-touchbar.git
cd my-mtmr-touchbar
./setup.sh
```

Rerun `./setup.sh` whenever you want to change the selected features. Existing MTMR files are backed up before installation.

To install everything without the questions:

```bash
./setup.sh --all
```

For an unattended custom installation:

```bash
./setup.sh --features keyboard,display,volume,media,audio
```

## Dependencies

| Dependency | Required for | Installation |
|---|---|---|
| [MTMR](https://mtmr.app/) 0.27 | The Touch Bar preset | `brew install --cask mtmr` |
| Xcode Command Line Tools | Compiling the native helpers | `xcode-select --install` |
| [jq](https://jqlang.github.io/jq/) | Building and validating the chosen layout | `brew install jq` |
| SwitchAudioSource | Speaker/earbud switching only | `brew install switchaudio-osx` |
| Super Productivity 18.1+ | Current-task button only | `brew install --cask super-productivity` |
| Zen Browser | Zen per-tab media only | `brew install --cask zen` |
| X-VPN | X-VPN button only | Install it from the official X-VPN website |

Galaxy Buds2 Pro control needs no extra package. The buds must already be paired with macOS.

## Before using browser controls

- Chrome-family browsers require **Allow JavaScript from Apple Events**.
- Safari requires its equivalent Develop-menu permission.
- macOS may ask MTMR for Accessibility and Automation permission.
- Zen support installs a bundled local extension and requires one Zen restart.

## Documentation

The technical details live in the [project wiki](https://github.com/AleesJaved/my-mtmr-touchbar/wiki):

- [Architecture and performance](https://github.com/AleesJaved/my-mtmr-touchbar/wiki/Architecture-and-performance)
- [Media and browser sessions](https://github.com/AleesJaved/my-mtmr-touchbar/wiki/Media-and-browser-sessions)
- [Brightness, audio and Galaxy Buds](https://github.com/AleesJaved/my-mtmr-touchbar/wiki/Brightness-audio-and-Galaxy-Buds)
- [X-VPN and Super Productivity](https://github.com/AleesJaved/my-mtmr-touchbar/wiki/X-VPN-and-Super-Productivity)
- [Installer and validation](https://github.com/AleesJaved/my-mtmr-touchbar/wiki/Installer-and-validation)
- [Troubleshooting](https://github.com/AleesJaved/my-mtmr-touchbar/wiki/Troubleshooting)

## Limitations

- Display brightness controls the built-in MacBook panel, not third-party external monitors.
- Browser media classification depends on the metadata supplied by each site.
- Galaxy Buds control uses Samsung's unpublished protocol and could require updates after firmware or macOS changes.
- X-VPN control was designed around X-VPN 77's macOS Network Extension and UI.

## Licence

[MIT](LICENSE)
