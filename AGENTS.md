# AGENTS.md — ClutchBar Architecture & Design Notes

This document summarizes the architecture and non-obvious engineering decisions in **ClutchBar** so future contributors and coding agents preserve hard-won fixes.

## Repository Layout

- `Sources/Models.swift` — Data models (`MenuTab`: `Game Mode` / `Input` / `Power`, `LidMode`, `awakeTimerStops`, `BackgroundOptimizations`, `BlockedShortcut`, `ShortcutModifiers`, `GameEntry`, `AppEntry`, `WatchTarget`, `RunningAppCandidate`, `PowerInfo`, `LiveTelemetry`), defaults, keyCode formatter, pattern sanitizers, and time formatting.
- `Sources/LidSensorMonitor.swift` — Event-driven IOKit `IOPMrootDomain` / `AppleClamshellState` observer (`hasLidSensor()` hardware detection hides lid controls on desktop Macs) plus event-driven `PowerSourceMonitor` (`IOPSNotificationCreateRunLoopSource`) for instant AC/Battery updates and battery guard.
- `Sources/InputGuardMonitor.swift` — Unified `CGEventTap` combining mouse-wheel Shift+Scroll normalization and macOS shortcut blocking (active only while Game Mode is ON), plus temporary `ShortcutCaptureTap` for recording global hotkeys like `⌥ Space` without triggering other apps.
- `Sources/GameModeController.swift` — `@MainActor @Observable` state controller, `sudo -n /usr/local/bin/clutchbar-ctl` runner with timeouts, telemetry collector, auto-detection loop, Power/Keep Awake & sleep/wake failsafes.
- `Sources/AdaptiveGlass.swift` — Compatibility layer: Liquid Glass (`#if USE_LIQUID_GLASS` + `@available(macOS 26.0, *)`) on macOS 26+, `.ultraThinMaterial` + `.bordered`/`.borderedProminent` on macOS 14–15.
- `Sources/Views.swift` — `IconPickerGrid` and `GameModePopoverView` (`Game Mode`, `Input`, and `Power` tabs, including custom shortcut recorder and running-app picker).
- `Sources/AppUpdater.swift` — Silent GitHub Releases update checker (`kkossa/clutchbar`, no timers/notifications; checks once on launch and at most every 12 h on popover open or manual refresh) with fail-closed **Ed25519 (`CryptoKit`) signature verification** (`SHA-256(dmg)` verified against embedded `updatePublicKeyBase64` and `.dmg.sig` before mounting), plus one-click extraction, atomic `.app` swap, and relaunch.
- `Scripts/sign-dmg.swift` — Native `CryptoKit` Ed25519 keygen/sign/verify CLI used by `build-dmg.sh` (private key stored outside repo at `~/.config/clutchbar/update-signing.key`, never committed).
- `Sources/AppDelegate.swift` — `NSStatusItem` (switches icon from template white/black to `NSColor.systemBlue` when an update is available), `NSPopover` (auto-closed before `displaysleepnow` and on `screensDidSleep`/`willSleep`/`sessionDidResignActive`), `NSApp.setActivationPolicy(.accessory)`, `withObservationTracking` icon updates, global click-outside monitor, and `@main struct ClutchBarApp`.
- `Scripts/clutchbar-ctl` — Privileged zsh helper installed at `/usr/local/bin/clutchbar-ctl` (owned `root:wheel`, `0755`), managing `local.clutchbar.watchdog` LaunchDaemon, state dir `/var/run/clutchbar`, optional per-feature optimization flags (`awdl,photos,icloud,spotlight,tm`), process priorities, daemon freezing, and `pmset`.
- `install.sh` / `build-dmg.sh` / `uninstall.sh` — Local build/install (`/Applications/ClutchBar.app`, binary `clutchbar-menu`, bundle ID `com.clutchbar.app`, embedded `Contents/Resources/clutchbar-ctl`, sudoers `/etc/sudoers.d/clutchbar-ctl`, icon generated from `Assets/AppIcon_1024.jpeg`), distributable DMG builder (`dist/ClutchBar-<version>-arm64.dmg` targeting macOS 14.0+ with runtime Liquid Glass on macOS 26+), and full system-restoring uninstaller. In-app one-click helper installation/update uses `osascript` `with administrator privileges` + `visudo -cf` validation so DMG users do not need Xcode or Terminal.

## Key Engineering Decisions

### 1. Audio-Safe Throttling for Safari & Discord (`Scripts/clutchbar-ctl`)
- Most background apps selected for E-cores receive both `taskpolicy -b -p <pid>` and `renice 10 -p <pid>`.
- **Safari** and **Discord** deliberately receive **only `renice 12 -p <pid>`** (NO `taskpolicy -b`).
- **Why**: Applying `taskpolicy -b` forces background QoS / strict E-core throttling on WebKit/WebRTC audio threads, which causes voice chat dropouts, browser audio crackling, and stutter. `renice 12` yields CPU to the game (`renice -10`) without breaking real-time audio buffers.
- Do not change this unless tested thoroughly with live Discord voice + Safari media playback under heavy GPU/CPU game load.

### 2. `InputGuardMonitor` (`Sources/InputGuardMonitor.swift`)
- Uses a single `CGEvent.tapCreate` on `.cghidEventTap` (falling back to `.cgSessionEventTap`), registering only the minimal event mask required (`.scrollWheel` and/or `.keyDown`/`.keyUp`/`.flagsChanged`).
- Automatically re-enables the tap if macOS sends `.tapDisabledByTimeout` or `.tapDisabledByUserInput`.
- **Shift + Scroll**: Checks `scrollWheelEventScrollPhase == 0 && scrollWheelEventMomentumPhase == 0` before modifying an event so **trackpad two-finger gestures and momentum scrolling remain untouched**, while discrete mouse wheel events with `.maskShift` have `.maskShift` stripped and horizontal axis-2 deltas copied back to vertical axis-1.
- **Shortcut Blocker**: Evaluates `BlockedShortcut` presets & custom user rules on `keyDown` (returning `nil` and tracking swallowed keyCodes to also swallow matching `keyUp`). Note: `ShortcutModifiers.matches(_:)` only checks `.maskSecondaryFn` when `.fn` is explicitly required, because macOS sets `.maskSecondaryFn` automatically on arrow and function keys.
- The event tap is only started while **Game Mode is ON** and at least one input guard feature is enabled (and paused while recording a new custom shortcut), and torn down immediately otherwise.

### 3. 0% CPU in Idle Principle
- **No background polling by default**:
  - `LidSensorMonitor` (`IOServiceAddInterestNotification`) and `PowerSourceMonitor` (`IOPSNotificationCreateRunLoopSource`) are purely event-driven.
  - Live telemetry (`measureTelemetry`) runs every 3 s **only** when `isPopoverVisible && isActive`. Closing the popover cancels `telemetryTask` immediately.
  - The slow monitor (`slowMonitorTask`, every 5 s) and its App Nap exemption (`autoActivityToken` via `ProcessInfo.beginActivity`) run **only** when `autoEnabled` is ON. When off, the task is cancelled and the activity token is ended.
  - The root watchdog (`local.clutchbar.watchdog`) runs **only** while Game Mode is active; `stop` / `reset` terminates it completely.
  - Update checks (`AppUpdater.checkLatestRelease`) never run a background polling timer: one check 5 s after launch, then at most once every 12 h when the popover is opened (or on manual refresh `↻`).
  - Menu bar icon updates use `withObservationTracking` instead of timers.

### 4. Non-Blocking `tmutil`, Failsafes & Timeouts
- `Scripts/clutchbar-ctl` invokes `(/usr/bin/tmutil stopbackup </dev/null >/dev/null 2>&1 &!)` detached so a hung Time Machine daemon can never block `clutchbar-ctl start`.
- `GameModeController.execCtl` enforces a strict timeout (default 6 s, 10 s for `start`/`stop`, 3 s on quit/power-off, 2.5 s on `willSleepNotification`) and surfaces a **Force Reset** button invoking `clutchbar-ctl reset` (which kills stray helper processes, boots out the daemon, resumes frozen daemons, brings `awdl0 up`, and sets `pmset -a disablesleep 0`).
- `willSleepNotification`, `willPowerOffNotification`, and `cleanupBeforeQuit()` (idempotent) stop active Game Mode before sleep, shutdown, or quit so `awdl0` and frozen daemons are never left stuck.

### 5. Test Compilation Commands (Without Installing)

Compile with Liquid Glass enabled (macOS 26+ SDK):
```bash
swiftc -O -parse-as-library \
  -target "arm64-apple-macosx$(sw_vers -productVersion | cut -d. -f1).0" \
  -DUSE_LIQUID_GLASS \
  -framework SwiftUI -framework AppKit -framework IOKit \
  -framework ServiceManagement -framework ApplicationServices \
  Sources/*.swift -o /tmp/clutchbar-glass-test
```

Compile macOS 14–15 material fallback path:
```bash
swiftc -O -parse-as-library \
  -target "arm64-apple-macosx14.0" \
  -framework SwiftUI -framework AppKit -framework IOKit \
  -framework ServiceManagement -framework ApplicationServices \
  Sources/*.swift -o /tmp/clutchbar-fallback-test
```
