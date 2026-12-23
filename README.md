<p align="center">
  <img src="Assets/Banner.jpeg" alt="ClutchBar" width="100%" />
</p>

# ClutchBar

A lightweight, native macOS menu bar utility (SwiftUI + AppKit) designed to eliminate frame-time spikes, Wi-Fi latency stutters, and background noise while gaming on **Apple Silicon Macs (M-series)** — with **0% CPU usage when idle**.

- **Adaptive native UI**: Uses macOS 26 **Liquid Glass** automatically on macOS 26+, and falls back cleanly to native `.ultraThinMaterial` and bordered controls on macOS 14–15.
- **Silent, cryptographically verified updates**: Checks GitHub Releases quietly (no popups or notifications) — when a newer release is available, the menu bar bolt turns **blue** and shows a one-click **Update** button inside the popover. Every downloaded DMG is verified against an embedded **Ed25519** (`CryptoKit`) public key before mounting or installing.
- **No paid Apple Developer certificate required**: Compiles locally from source with Apple's built-in `swiftc` and ad-hoc signs the app bundle.

## Screenshots

| Game Mode (Active & Live Telemetry) | Background Optimizations |
| :---: | :---: |
| <img src="Assets/Screenshots/gamemode-active.jpg" alt="Game Mode active with live telemetry" width="420" /> | <img src="Assets/Screenshots/gamemode-optimizations.jpg" alt="Configurable background optimizations" width="420" /> |

| Input Guard (Shift + Scroll & Shortcuts) | Power & Lid Control |
| :---: | :---: |
| <img src="Assets/Screenshots/input-guard.jpg" alt="Input Guard tab" width="420" /> | <img src="Assets/Screenshots/power-tab.jpg" alt="Power and lid control tab" width="420" /> |

## Features

### Game Mode
- **Manual & Auto modes**: Switch cleanly between **Manual** (pick one game and toggle Game Mode yourself) and **Auto** (check any number of games to watch — automatically activates on launch and restores everything on exit).
- **P-core game prioritization**: Elevates the active game process (`renice -10`, `taskpolicy -B`), with a **Pick running app…** dropdown to add any game or background app without manually looking up process names.
- **Optional audio-safe background throttling**: Opt-in **Throttle background apps (E-cores)** toggle expands a multi-select app list (`taskpolicy -b` + `renice 10`, including **Steam WebHelper** for Wine/CrossOver/native Steam), while automatically applying **audio-safe throttling** (`renice 12` only, without `taskpolicy -b`) to **Safari** and **Discord** so voice chat and browser audio never crackle or drop.
- **Configurable background optimizations**: Toggle each system tweak individually inside **Background optimizations**:
  - **Disable AWDL (`awdl0`)** via a lightweight `LaunchDaemon` watchdog (`local.clutchbar.watchdog`) to eliminate AirDrop/Wi-Fi ping spikes
  - **Freeze Photos** (`photoanalysisd`, `mediaanalysisd`, `photolibraryd`)
  - **Freeze iCloud** (`cloudd`, `bird`)
  - **Throttle Spotlight** (`mds_stores` → E-cores)
  - **Stop Time Machine** (non-blocking `tmutil stopbackup`)
- **Live telemetry**: Displays active game process count, E-core throttled count, Photos/iCloud freeze state, Time Machine status, `awdl0`, Spotlight, and Input guard status — polled **only** while the menu bar popover is open and Game Mode is active.
- **Failsafe & recovery**: Automatically stops Game Mode on system sleep, shutdown, or quit, protects helper calls with timeouts, and provides a one-click **Force Reset** button.

### Input (Active Only in Game Mode)
- **Fix Shift + Scroll**: Prevents macOS from converting `Shift + Mouse Wheel` into horizontal scrolling while Game Mode is active (ideal for games where `Shift` is walk/crouch and scroll changes weapons), while leaving trackpad gestures completely untouched.
- **Block macOS Shortcuts**: Suppresses distracting system shortcuts while Game Mode is active (`⌘ Space` Spotlight, `⌃ Space` Switch Input, `⌃⌘ Space` / `Fn E` Emoji, `⌘ H` / `⌘ M` Hide & Minimize, `⌃ ↑↓←→` Mission Control, plus optional `Fn / Globe Shortcuts` and `⇧⌘ 3/4/5` Screenshots — both off by default so keys like `Fn + F2/F3` in Minecraft work out of the box), along with an inline **custom shortcut recorder** (and manual modifier/key selector). `⌘ Tab`, `⌘ Q`, and `⌘ W` stay allowed by default so you can always switch out or exit cleanly.

### Power
- **Default (initial mode)**: Standard macOS energy and sleep behavior out of the box.
- **Keep Awake**: Uses `caffeinate` + `pmset disablesleep` with a timer slider (`15m` – `8h` or `Unlimited`) and explicit **Start Timer** / **Cancel** controls, an optional **Keep displays awake** toggle (`caffeinate -d`), and a **Turn Off Displays** button. Automatically reverts to your previous mode (`Default` or `Sleep`) when the timer ends.
- **Lid & Battery Controls (MacBooks only)**: On MacBooks, adds an event-driven IOKit **Sleep on Lid Close** mode (`0%` idle CPU, works even with an external display and power adapter connected) and an event-driven **Battery Guard** (reverts when battery ≤ 20%). Desktop Macs (Mac mini, Mac Studio, Mac Pro, iMac) automatically hide lid and battery controls.

---

## Requirements

- **Apple Silicon Mac** (M1 / M2 / M3 / M4 / M5 — `arm64` only; P-core/E-core scheduling is designed for Apple Silicon and Intel Macs are untested/unsupported)
- **macOS 14.0 (Sonoma)** or later
- **Xcode Command Line Tools** (`xcode-select --install`) — *only needed if building from source (Option 2)*

---

## Installation

### Option 1: Download DMG (Recommended — no Xcode required)

1. Download the latest **`ClutchBar-*-arm64.dmg`** from [GitHub Releases](https://github.com/kkossa/clutchbar/releases).
2. Open the DMG and drag **ClutchBar** into **Applications**.
3. Launch **ClutchBar**, click the bolt icon in your menu bar, and click **Install** on the **System helper required** banner (prompts once for your Mac admin password / Touch ID to install `/usr/local/bin/clutchbar-ctl` and the scoped sudoers rule).

> **First-launch note (Gatekeeper):** ClutchBar is free open-source software signed with a local ad-hoc signature (no paid Apple Developer notarization). If macOS warns that *"Apple could not verify ClutchBar"* or *"ClutchBar is damaged"*, either go to **System Settings → Privacy & Security → Open Anyway**, or run this once in Terminal:
> ```bash
> xattr -cr /Applications/ClutchBar.app
> ```

### Option 2: Build from Source (One-Command Install)

Compiles locally on your Mac with `swiftc` (requires Xcode Command Line Tools; macOS Gatekeeper never prompts on locally compiled apps):

```bash
git clone https://github.com/kkossa/clutchbar.git && cd clutchbar && ./install.sh
```

What `./install.sh` does:
1. Verifies Apple Silicon (`arm64`), macOS 14+, and Xcode Command Line Tools.
2. Detects your macOS version (`-DUSE_LIQUID_GLASS` is enabled automatically on macOS 26+ with SDK 26+).
3. Compiles `Sources/*.swift` with `swiftc` into `clutchbar-menu`, generates `AppIcon.icns` from `Assets/AppIcon_1024.jpeg`, bundles `clutchbar-ctl`, and packages `/Applications/ClutchBar.app` with a local ad-hoc signature.
4. Installs the root-owned helper script `/usr/local/bin/clutchbar-ctl` and a strictly scoped `/etc/sudoers.d/clutchbar-ctl` rule (validated with `visudo -cf`).
5. Launches **ClutchBar** in your menu bar.

*(Maintainers can also build a distributable DMG for macOS 14–26+ with `./build-dmg.sh`.)*

---

## Accessibility Permission (Input Tab: Shift + Scroll & Shortcut Blocking)

Both **Fix Shift + Scroll** and **Block macOS Shortcuts** use a single unified macOS `CGEventTap` active only while Game Mode is ON. Because macOS restricts global input taps, these features require **Accessibility** permission:

1. Open the **Input** tab and click **Grant** (or open **System Settings → Privacy & Security → Accessibility**).
2. Add and enable **ClutchBar** (`/Applications/ClutchBar.app`).

> **Tip for single-tap 🌐 (Fn):** While `CGEventTap` reliably blocks `Fn + <key>` combinations and standard shortcuts (`⌘ Space`, `⌃ Space`, `⌘ H`, etc.), a standalone tap on the Globe (`🌐`) key is handled very early by macOS WindowServer. For 100% suppression of the Emoji popup on accidental single-tap `🌐`, also set **System Settings → Keyboard → Press 🌐 key to: Do Nothing**.

> **Note when updating:** Because `./install.sh` compiles the app locally with an ad-hoc code signature (`codesign --sign -`), re-running `./install.sh` generates a new signature. After an update, macOS may occasionally treat the rebuilt app as unapproved in Accessibility — if the **Input** tab shows *"Requires System Settings → Accessibility"*, simply remove (`-`) **ClutchBar** from **System Settings → Privacy & Security → Accessibility** and add (`+`) it back.

---

## Sudoers Security

ClutchBar needs root privileges solely for low-level system controls (`ifconfig awdl0`, `pmset`, `taskpolicy`, `renice`, `tmutil`, and managing its own `LaunchDaemon`). To keep this safe and transparent:

- `/usr/local/bin/clutchbar-ctl` is installed with `root:wheel` ownership and `0755` permissions, so non-root users and processes cannot modify the script.
- `/etc/sudoers.d/clutchbar-ctl` grants passwordless `sudo` **only** to your user account and **only** for explicit `clutchbar-ctl` subcommands (`start *`, `stop`, `reset`, `status`, `clamshell-on`, `clamshell-off`, `clamshell-status`, `sleep-now`) — never general root access.
- The sudoers file is validated with `sudo visudo -cf` before it is placed in `/etc/sudoers.d/`.
- Game and background app patterns passed from the UI are strictly sanitized to `[A-Za-z0-9._-]` before invoking `clutchbar-ctl`, and `clutchbar-ctl` validates all arguments again on the root side.
- Built-in updates verify every downloaded `.dmg` against its `.dmg.sig` using an embedded **Ed25519** (`CryptoKit`) public key before mounting or extracting anything — unsigned or tampered binaries are rejected automatically.

---

## Uninstall

To completely remove the app, helper script, `LaunchDaemon`, and sudoers rule — and restore `awdl0 up`, `pmset disablesleep 0`, and resume any frozen background daemons:

```bash
./uninstall.sh
```

---

## License

Released under the [GNU General Public License v3.0](LICENSE).
