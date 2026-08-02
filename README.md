# Clean MTMR Touch Bar preset

A fast, icon-first Touch Bar for MTMR, with a friendly installer that lets you choose only the features you want.

## Why I built this

I wanted my Touch Bar to feel like a native control strip, not a row of tiny status reports. The presets I tried were either covered in labels or became painfully slow because they queried Bluetooth devices, VPN state, browser tabs, or Accessibility UI every few hundred milliseconds. They also blurred together controls that should be distinct: previous track is not the same thing as going back ten seconds, and switching audio output should not require reading a setup message on the Touch Bar.

This preset grew out of fixing those frustrations one by one. It keeps the interface compact, puts the controls under the fingers where I expect them, supports individual browser media sessions and favicons, remembers different output-device volume levels, and moves slow work out of MTMR. Cached state and event-driven updates make taps feel immediate. The installer also lets other people use the useful parts without needing my exact combination of Galaxy Buds, X-VPN, Zen, and Super Productivity.

## Quick start

1. Install the required dependencies below.
2. Clone this repository:

   ```bash
   git clone https://github.com/AleesJaved/my-mtmr-touchbar.git
   cd my-mtmr-touchbar
   ```

3. Run the interactive setup:

   ```bash
   ./setup.sh
   ```

4. Answer the feature questions. The installer validates the generated layout, compiles its local helpers, backs up an existing MTMR preset, and configures automatic startup.

Rerun `./setup.sh` whenever you want to change the selected features. Your saved audio-device names are reused.

For the complete preset without questions:

```bash
./setup.sh --all
```

For an unattended custom install:

```bash
./setup.sh --features keyboard,display,volume,media,audio
```

## Dependencies

The preset is intended for a Mac with a physical Touch Bar. The installer supports Apple silicon and Intel MTMR builds, but the hardware-specific brightness controls naturally require the corresponding MacBook hardware.

Required:

| Dependency | Why it is needed | Install |
|---|---|---|
| [Homebrew](https://brew.sh/) | The easiest way to install MTMR and optional command-line tools | Follow the command on brew.sh |
| [MTMR](https://mtmr.app/) 0.27 | Hosts the custom Touch Bar | `brew install --cask mtmr` |
| Xcode Command Line Tools | Compiles the small native compatibility helpers locally | `xcode-select --install` |
| [jq](https://jqlang.github.io/jq/) | Builds and validates the selected layout | `brew install jq` |

Feature-specific dependencies:

| Feature | Dependency | Install or setup |
|---|---|---|
| Speaker/earbud switching | SwitchAudioSource | `brew install switchaudio-osx` |
| Super Productivity task | Super Productivity 18.1+ | `brew install --cask super-productivity`, then enable its local REST API |
| Zen per-tab media | Zen Browser | `brew install --cask zen`; the bundled local bridge is installed only when selected |
| X-VPN button | X-VPN for macOS | Install X-VPN from its official site; no Homebrew cask is currently available |
| Galaxy Buds2 Pro modes | Paired Galaxy Buds2 Pro | No extra package; the helper uses macOS's built-in Bluetooth framework |
| Spotify/VLC/Chrome media | The corresponding app | For example: `brew install --cask spotify vlc google-chrome` |

Homebrew can install the common required packages together:

```bash
brew install jq
brew install --cask mtmr
xcode-select --install
```

Add this only if you select audio-output switching:

```bash
brew install switchaudio-osx
```

## Choose your features

The interactive installer offers:

- Keyboard-backlight control
- Built-in display brightness
- System volume
- Media controls, the Now Playing panel, per-app/per-tab sessions and favicons
- Zen per-tab media support
- Speaker/earbud output switching
- Galaxy Buds2 Pro ANC/off/transparency control
- X-VPN connection control
- Super Productivity current-task display

`buds` requires `audio`, and `zen` requires `media`; the installer checks these relationships before changing anything. Unselected media and productivity features are disabled in the background agent, so choosing a smaller layout does not leave their discovery loops running.

## The complete layout

With every feature selected, the compact layout is arranged like this:

- Left: hold `⌨️` to reveal the keyboard-illumination slider temporarily, followed by rendered `☀️` and the built-in-display slider, then rendered `🔉` and the system-output volume slider
- Middle: the current Super Productivity task, or `▶ Start` when nothing is being tracked
- Right: X-VPN, up to four secondary active-session icons, adjacent back/forward 10-second controls, previous track, the current playing session icon, next track, the connected Buds2 Pro noise mode, then the audio destination at the far right

The earbud audio button is absent while the saved earbuds are disconnected; its main-bar and sound-panel slots both collapse to true zero width so the right-aligned player controls use the freed space. When available, it shows the current route: `🔊` while the saved Mac speakers are active and `🎧` while the saved earbuds are active. Tapping still switches to the other route. The same icon and behavior appear in both bars. CoreAudio default-output and device-list event listeners update their shared cache when the output or earbud availability changes; they do not poll hardware. The same route-change event reads the newly selected device's own virtual master volume and updates both the main and sound-panel sliders on the AppKit thread. It repeats that in-process assignment after 80 and 250 milliseconds to cover Bluetooth routes that publish their volume shortly after becoming default; it never copies the old device's level onto the new one. Each software-volume-capable output therefore retains and displays its independent stored volume. Fixed-volume HDMI/DisplayPort devices do not expose a writable CoreAudio scalar, so macOS cannot provide a separate adjustable level for those routes. The VPN button shows current state: `🔒` while connected and `🔓` while disconnected. A single in-process renderer reads the tiny state files together with the Super Productivity cache; it never inspects hardware, Bluetooth, VPN, processes, or Accessibility state while rendering. The installed layout has no recurring MTMR shell-script items.

When the saved Galaxy Buds2 Pro are connected, a compact noise-control button appears immediately before the audio-output button. It shows the current mode: `🔇` for active noise cancellation, `○` for off, and `🥛` for ambient/transparency. Each tap cycles `ANC → Off → Ambient → ANC`. The icon cache changes before Bluetooth work starts; one locked background worker then sends Samsung's direct `NOISE_CONTROLS` command through the Buds2 Pro SPP service. The installer resolves and stores the paired Bluetooth address and stable RFCOMM service channel once, avoiding a fresh SDP scan on every tap. The command is sent as soon as the channel opens and confirmation waits are bounded to 240 milliseconds. Rendering never scans Bluetooth, and repeated taps cannot open overlapping RFCOMM channels. The button collapses to zero width when the saved earbuds are unavailable.

The three modes match Samsung's [Buds2 Pro user guide](https://www.samsung.com/uk/support/model/SM-R510NLVAEUA/#downloads). The direct macOS transport uses the open protocol implementation documented by [GalaxyBudsClient](https://github.com/ThePBone/GalaxyBudsClient), including the Buds2 Pro service UUID and `NOISE_CONTROLS` message. No GalaxyBudsClient code or binary is bundled. Samsung does not publish this SPP protocol, so a future Buds firmware change or a future macOS release that removes the legacy IOBluetooth framework could require an update. The installer and helper fail closed rather than sending guessed commands to a different device.

## Installer details

`setup.sh` is the recommended entry point. If you select audio switching, connect the earbuds once before installation so their exact output name can be detected. `install.sh` remains available for automation:

```bash
bash install.sh --features keyboard,display,volume,media,audio
```

For selected features, the installer detects or asks for the two audio outputs, resolves a paired Galaxy Buds address, installs the Zen bridge, or detects X-VPN's macOS Network Extension service only when each integration is enabled. It backs up the old preset/helper directory, generates the chosen layout, builds the compatibility helpers, tests the selected physical brightness controls when available, and starts MTMR through per-user LaunchAgents. Both jobs are explicitly enabled for the graphical login session, start at every login, and remain active so launchd restarts either process after a crash. A five-second launch throttle prevents a broken binary from becoming a rapid restart loop. The installer verifies that both managed jobs are actually running before it reports success. If the MacBook lid is closed and only an external display is online, internal-brightness verification is honestly deferred rather than reported as successful.

For unattended installation, provide exact names:

```bash
bash install.sh --earbuds "My Galaxy Buds2 Pro" --speakers "MacBook Pro Speakers"
```

MTMR needs Accessibility permission for browser keyboard fallbacks. macOS may separately ask permission for MTMR to control Music, Spotify, QuickTime Player, Safari, or System Events.

MTMR has no built-in keyboard-brightness slider: it exposes only `illuminationUp` and `illuminationDown`, while its slider types are display brightness and volume. Apple also documents that direct Touch Bar gesture events have only a meaningful horizontal component, so the earlier custom vertical hold-and-drag cannot be made reliable in AppKit. This preset therefore uses the stable compact interaction: tap `⌨️` once to reveal MTMR's native 128-point slider, adjust it normally, and it collapses after three seconds without slider activity (or immediately when `⌨️` is tapped again). The slider is routed to macOS's private `KeyboardBrightnessClient` directly inside MTMR because the legacy illumination HID events show the prohibited symbol on Apple silicon. It does not start a helper process while dragging. The 112-point controller remains independently tagged as built-in display brightness. The first manual keyboard adjustment disables automatic keyboard brightness so the ambient-light controller does not immediately overwrite the requested level. Re-enable “Adjust keyboard brightness in low light” in System Settings > Keyboard whenever automatic control is preferred again.

macOS can temporarily pin the keyboard-backlight reading at zero because of ambient-light, lid, or hardware state even while CoreBrightness accepts the request. The installer reports that condition without inventing a successful level change.

## Brightness

MTMR 0.27's native widget calls an old private CoreDisplay API with display ID `0`. On macOS 15 that can leave the slider visible but inert. This bundle keeps MTMR's real slider UI but starts MTMR with a narrowly scoped compatibility library that redirects only its brightness getter/setter to `DisplayServices` and the online built-in display ID. The installer changes brightness by four percent, reads it back, and restores it before declaring success.

This controls an online MacBook internal display only. It intentionally does not claim support for third-party external monitors; those normally need DDC software such as MonitorControl or BetterDisplay. Launch MTMR through the installed LaunchAgent (or rerun the installer) so the compatibility library is present.

## Media seeking

The ±10-second helper runs only when tapped. It targets the frontmost supported app, with direct position control for Music, Spotify, QuickTime Player, and VLC. Chrome, Brave, Arc, and Safari execute a media-element seek in the active tab instead of sending unreliable J/L shortcuts. Zen sends a seek command through the installed native extension to the playing cached tab, or the active tab when there is no cached session. Firefox remains a keyboard fallback because it has no comparable AppleScript tab API and is not covered by the Zen extension.

The previous/play/next controls are MTMR's media-key items and follow whichever macOS media session owns the system media keys.

Hold the pinned current-session icon for 0.4 seconds to open MTMR's native nested media panel without exposing the default Touch Bar. A normal tap toggles that exact cached session. A playing session remains pinned through pause/resume while no other session is playing. On a fresh launch with only old paused sessions, the ordinary play/pause fallback is shown instead of promoting an arbitrary browser tab. The pinned icon changes only when that session disappears or another session is actually playing. When no session is playing, the same button restores the original play/pause image and system media-key tap, while its hold gesture still opens the panel. Previous, the unified 34-point current-session button, and Next form one fixed run. A small inert optical pad compensates for MTMR's asymmetric native Previous/Next image margins, making the visible space on both sides of the current icon equal. The panel group remains zero-width outside that run.

The panel shows only active media sessions. Spotify and Music sessions use previous/play-next controls. QuickTime, VLC, podcasts, and browser video use 10-second back/play/10-second-forward controls. Browser audio is classified as a podcast when its metadata/URL says podcast, episode, audiobook, or spoken word, or when a long audio element is detected; other audio is treated as a song. This is deliberately metadata-based, so an unusual site can be misclassified. The panel returns to the main Touch Bar after ten seconds without activity. Pressing a control, moving its volume slider, or horizontally scrolling the session list restarts the full ten-second idle period.

Spotify, Music, QuickTime Player, and VLC receive one session row each. Active Chrome, Brave, Arc, Safari, and Zen tabs receive separate rows, up to the panel's twelve-session safety cap. Native players use their app icon; browser sessions use the individual top-level tab favicon in both bars, with the browser icon as a safe fallback when a site has no usable icon. Every media bitmap is normalized by AppKit to 24 points; main-bar media buttons are 34 points wide, so app icons and favicons keep identical five-point side padding. A working favicon remains visible until any replacement is fully cached, so a transient fetch cannot flash the generic browser icon. Chrome-family windows and tabs use their stable browser IDs instead of their changing list positions. When multiple active tabs share one favicon, the renderer adds small bottom-right `1`, `2`, and subsequent badges in stable session order. Each panel row has its own three controls. A short title appears only when two or more sessions belong to the same app; otherwise only the icon is shown. Empty rows stay hidden. The pinned current session occupies the main play/pause position and is removed from the secondary strip; up to four other playing cached sessions remain immediately before the ±10-second controls. Duplicate browser favicons remain separate tab sessions, and tapping any icon toggles only that session. The panel also contains MTMR's native, immediately interactive system-output volume slider and close control. Its audio icon mirrors the main audio-toggle icon and performs the same cached asynchronous output toggle when tapped.

A separately signed, menu-less `MTMR Media Session Agent` runs one locked, non-overlapping discovery cycle every two seconds and writes twelve cached session slots. Every AppleScript application block has a hard timeout, so an unresponsive player cannot build a queue. Session keys retain the same slot between scans, and cached rows remain visible during the first four seconds after panel entry while fresh sources reconcile in place. A missing browser snapshot then receives a five-second grace period before its row is removed; a single slow response therefore cannot make the main icons or panel collapse, reorder, and rebuild. Zen probes eligible tabs concurrently. New favicon URLs are content-addressed and converted once by at most two background workers; failed sources are suppressed for an hour, so discovery never creates an unbounded download or conversion loop. MTMR itself never performs AppleScript, browser inspection, networking, or image conversion. When a discovery cycle finishes, the agent posts a lightweight Darwin notification and the injected renderer reads all cached slots together; the old 250-millisecond cache polling and heartbeat writes are not used. The remaining short timer handles only touch release and the panel's inactivity deadline. Neither bar contains self-refreshing shell items. Its button-cell hook restores rendered content during the same highlight call, before AppKit draws, so MTMR's private identity markers never appear when a control is pressed. The panel play/pause icon flips synchronously in MTMR's touch-release handler, before its action helper process starts, then holds that optimistic state for three seconds while the selected-session action completes. Failed synchronous actions roll the cache back instead of leaving a false icon. Actions run outside MTMR with a stale-safe per-slot lock. On first use, allow the agent's macOS Automation prompt for the media apps you want it to control. Chrome and other Chromium browsers require their **Allow JavaScript from Apple Events** developer option for per-tab detection and control; Safari requires its corresponding Develop-menu permission. Opening and closing the panel switch directly without flashing macOS's default bar.

Zen uses a local WebExtension and native-messaging host because Firefox-family browsers expose neither Chrome's AppleScript interface nor per-tab media control to MTMR. It probes eligible tabs concurrently at most once every 1.8 seconds, with a single scan in flight, and sends only compact session metadata to the cache. Because this local extension is not Mozilla-signed, installation sets `xpinstall.signatures.required` to `false`; this weakens Zen's protection against unsigned extensions. It also sets `extensions.autoDisableScopes` to `0` for the first launch so Zen can activate the sideloaded bridge, then the native host removes that temporary preference immediately after confirming the bridge is active. The installer backs up an existing `user.js`, and Zen must be restarted once after installation or an extension update.

When a running Zen extension has not yet reloaded a bridge update or an embedded media frame has no icon, one locked background lookup consults Zen's local `places.sqlite` and `favicons.sqlite` databases by exact page title. Successful favicon URLs are cached; failed titles are suppressed for five minutes. This fallback never blocks MTMR or repeats a database query every discovery cycle.

## Super Productivity

Super Productivity 18.1 or newer includes a local-only REST API at `127.0.0.1:3876`. Enable **Settings > General > Misc Settings > Enable local REST API** once. The installer checks it. The background agent makes one non-overlapping native request every 1.5 seconds with a one-second timeout. It rewrites the tiny cache and notifies MTMR only when the task state actually changes. Three consecutive request failures clear a stale active task and safely return the button to idle. When a task is active, the middle button shows a compact title and opens Super Productivity when tapped. When idle, it shows `▶ Start` and invokes Super Productivity's official `superproductivity://task-toggle-start` action, which resumes the app's last selected task when one exists.

The local API has no authentication and can be reached only from this Mac, but any local application can use it. If the API is disabled or Super Productivity is closed, the button safely falls back to `▶ Start` rather than displaying stale task text.

## X-VPN

The installer records X-VPN's registered `com.mac.xvpn` Network Extension service without changing the current connection. MTMR subscribes to that service through macOS's event-driven `SCNetworkConnection` callback, so connections, disconnections, and transitional states initiated in X-VPN, System Settings, or the Touch Bar update the cached icon without polling or launching refresh commands. A tap flips the cache immediately and starts one locked background worker. If X-VPN is closed, that worker launches the application once and waits briefly for its WebKit window. The one process check occurs only on a tap, never while rendering.

X-VPN 77's registered service accepts `scutil --nc start` but can remain in `Connecting` after a cold application launch because its app supplies private provider state when Connect is pressed. Therefore disconnect uses the direct `scutil` service command, while connect posts one Darwin notification to the Accessibility-authorized MTMR process. On that tap only, MTMR performs a capped lookup for X-VPN's exact `AXButton` titled `Connect` and posts one physical-style click at that button's reported centre. There is no recurring scan or render-time process. The worker performs bounded status checks for up to fifteen seconds and rolls the icon back if X-VPN does not reach the requested state. This behavior was verified on X-VPN 77.0.2 under macOS 15.4.1. Reinstall this preset if reinstalling X-VPN changes its registered service UUID. X-VPN connection requires MTMR to remain enabled under **System Settings → Privacy & Security → Accessibility**.

## Validate

```bash
bash validate.sh
```

This validates JSON, shell and AppleScript syntax, C helper compilation, required files, forbidden Touch Bar labels, and icon fallbacks.
