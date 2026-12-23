import SwiftUI
import AppKit
import Observation
import Foundation
import CoreGraphics
import IOKit.pwr_mgt
import IOKit.ps
import ServiceManagement
import ApplicationServices

@MainActor
@Observable
final class GameModeController {
    // Hardware capabilities
    let hasLid: Bool

    // Game Mode
    var isActive = false
    var isBusy = false
    var activeMain = ""
    var activeSec = "NONE"
    var activeOpts = "NONE"
    var telemetry = LiveTelemetry()
    var isPopoverVisible = false
    var launchAtLogin = false
    var lastError: String?

    // System helper installation state (for DMG / standalone app installs)
    var needsHelperInstall = false
    var needsHelperUpdate = false
    var isInstallingHelper = false
    var helperInstallError: String?

    var hasBundledHelper: Bool {
        Bundle.main.url(forResource: "clutchbar-ctl", withExtension: nil) != nil
    }

    // Silent app updater (GitHub Releases)
    var availableUpdate: AppUpdateInfo?
    var isUpdatingApp = false
    var updateStatusText: String?
    var updateError: String?

    var hasUpdateAvailable: Bool {
        availableUpdate != nil
    }

    var games: [GameEntry] {
        didSet { saveGames() }
    }

    var selectedGameId: String {
        didSet { UserDefaults.standard.set(selectedGameId, forKey: "gm_selectedGame") }
    }

    var eCoresEnabled: Bool {
        didSet { UserDefaults.standard.set(eCoresEnabled, forKey: "cb_eCoresEnabled") }
    }

    var apps: [AppEntry] {
        didSet { saveApps() }
    }

    var selectedAppIds: Set<String> {
        didSet { UserDefaults.standard.set(Array(selectedAppIds), forKey: "gm_selectedApps") }
    }

    var optimizations: BackgroundOptimizations {
        didSet { saveOptimizations() }
    }

    // Input Guard (Shift + Scroll & Shortcut Blocker)
    var inputGuardTapActive = false
    var accessibilityGranted = false
    var needsAccessibilityPermission = false

    var shiftScrollFixEnabled: Bool {
        didSet {
            UserDefaults.standard.set(shiftScrollFixEnabled, forKey: "gm_shiftScrollFixEnabled")
            updateInputGuardState()
        }
    }

    var shortcutBlockerEnabled: Bool {
        didSet {
            UserDefaults.standard.set(shortcutBlockerEnabled, forKey: "gm_shortcutBlockerEnabled")
            updateInputGuardState()
        }
    }

    var blockedShortcuts: [BlockedShortcut] {
        didSet {
            saveBlockedShortcuts()
            updateInputGuardState()
        }
    }

    var isRecordingShortcut = false {
        didSet { updateInputGuardState() }
    }

    var autoEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoEnabled, forKey: "gm_autoEnabled")
            suppressedTarget = nil
            missedChecks = 0
            if autoEnabled && isActive {
                startedByAuto = true
                if activeAutoTarget == nil {
                    activeAutoTarget = targetMatching(ctlPattern: activeMain)
                }
            }
            updateSlowMonitorState()
        }
    }

    var autoWatchGames: Set<String> {
        didSet { UserDefaults.standard.set(Array(autoWatchGames), forKey: "gm_autoWatchGames") }
    }

    // Power / Lid & Keep Awake
    var lidMode: LidMode = .systemDefault
    var lidBusy = false
    var isLidClosed = false
    var powerInfo = PowerInfo(isOnAC: true, batteryPercent: nil)
    var powerNote: String?

    var selectedTimerSeconds: Int {
        didSet { UserDefaults.standard.set(selectedTimerSeconds, forKey: "cb_awakeTimerSeconds") }
    }
    var keepDisplayAwake: Bool {
        didSet {
            UserDefaults.standard.set(keepDisplayAwake, forKey: "cb_keepDisplayAwake")
            if lidMode == .awake {
                startCaffeinate()
            }
        }
    }
    var awakeEndDate: Date?
    var awakeRemainingSeconds: Int = 0

    var isAwakeTimerRunning: Bool {
        awakeEndDate != nil && awakeRemainingSeconds > 0
    }

    var batteryGuardEnabled: Bool {
        didSet {
            UserDefaults.standard.set(batteryGuardEnabled, forKey: "gm_batteryGuardEnabled")
            updatePowerMonitorState()
        }
    }

    var startedByAuto = false
    var activeAutoTarget: WatchTarget?
    var suppressedTarget: WatchTarget?
    var onRequestClosePopover: (() -> Void)?

    private var savedBaseLidMode: LidMode = .systemDefault
    private var hasCleanedUp = false
    private var lastLidClosed = false
    private var lastSleepTrigger = Date.distantPast
    private var missedChecks = 0
    private var slowMonitorTask: Task<Void, Never>?
    private var autoActivityToken: NSObjectProtocol?
    private var telemetryTask: Task<Void, Never>?
    private var lidSensorMonitor: LidSensorMonitor?
    private var powerSourceMonitor: PowerSourceMonitor?
    private var inputGuardMonitor: InputGuardMonitor?
    private var sleepRetryTask: Task<Void, Never>?
    private var wakeCheckTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var launchUpdateCheckTask: Task<Void, Never>?
    private var lastUpdateCheckDate: Date?
    private var isCheckingForUpdates = false
    private var caffeinateProcess: Process?

    init() {
        let d = UserDefaults.standard
        let detectedLid = LidSensorMonitor.hasLidSensor()
        self.hasLid = detectedLid

        let loadedGames: [GameEntry]
        if let data = d.data(forKey: "gm_games_v1"),
           let decoded = try? JSONDecoder().decode([GameEntry].self, from: data) {
            loadedGames = decoded
        } else {
            loadedGames = defaultGames
        }

        let storedGame = d.string(forKey: "gm_selectedGame") ?? "cs2"
        let initialGameId = loadedGames.contains(where: { $0.id == storedGame })
            ? storedGame
            : (loadedGames.first?.id ?? "")

        var loadedApps: [AppEntry]
        var didMigrateApps = false
        if let data = d.data(forKey: "gm_apps_v1"),
           let decoded = try? JSONDecoder().decode([AppEntry].self, from: data) {
            loadedApps = decoded.filter { !$0.isBuiltInNone }
            if loadedApps.count != decoded.count {
                didMigrateApps = true
            }
        } else {
            loadedApps = defaultApps
        }
        if !d.bool(forKey: "cb_added_steamhelper_v1") {
            if !loadedApps.contains(where: { $0.ctlPattern.caseInsensitiveCompare("SteamHelper") == .orderedSame }) {
                loadedApps.insert(
                    AppEntry(id: "SteamHelper", name: "Steam WebHelper", ctlPattern: "SteamHelper", icon: "macwindow"),
                    at: 0
                )
                didMigrateApps = true
            }
            d.set(true, forKey: "cb_added_steamhelper_v1")
        }

        let validAppIds = Set(loadedApps.map(\.id))
        let initialAppIds: Set<String>
        if let savedApps = d.stringArray(forKey: "gm_selectedApps") {
            initialAppIds = Set(savedApps).intersection(validAppIds)
        } else {
            initialAppIds = []
        }

        let loadedOptimizations: BackgroundOptimizations
        if let data = d.data(forKey: "cb_optimizations_v1"),
           let decoded = try? JSONDecoder().decode(BackgroundOptimizations.self, from: data) {
            loadedOptimizations = decoded
        } else {
            loadedOptimizations = BackgroundOptimizations()
        }

        let loadedShortcuts: [BlockedShortcut]
        if let data = d.data(forKey: "cb_blockedShortcuts_v1"),
           let decoded = try? JSONDecoder().decode([BlockedShortcut].self, from: data) {
            loadedShortcuts = decoded
        } else {
            loadedShortcuts = defaultBlockedShortcuts
        }

        let initialAutoWatch: Set<String>
        if let savedWatch = d.stringArray(forKey: "gm_autoWatchGames") {
            let validGameIds = Set(loadedGames.map(\.id))
            initialAutoWatch = Set(savedWatch).intersection(validGameIds)
        } else {
            initialAutoWatch = Set(loadedGames.map(\.id))
        }

        let initialTimerSeconds: Int
        if d.object(forKey: "cb_awakeTimerSeconds") != nil {
            let stored = d.integer(forKey: "cb_awakeTimerSeconds")
            initialTimerSeconds = awakeTimerStops.contains(stored) ? stored : 0
        } else {
            let legacy = d.integer(forKey: "gm_awakeTimer")
            initialTimerSeconds = awakeTimerStops.contains(legacy) ? legacy : 0
        }
        let initialKeepDisplayAwake = d.bool(forKey: "cb_keepDisplayAwake")

        let rawLid = d.string(forKey: "gm_baseLidMode") ?? LidMode.systemDefault.rawValue
        let restoredLid = LidMode(rawValue: rawLid) ?? .systemDefault
        var initialBaseLid: LidMode = (restoredLid == .awake) ? .systemDefault : restoredLid
        if !detectedLid && initialBaseLid == .sleepOnLid {
            initialBaseLid = .systemDefault
        }

        let initialBatteryGuard = d.object(forKey: "gm_batteryGuardEnabled") == nil
            ? true
            : d.bool(forKey: "gm_batteryGuardEnabled")

        self.games = loadedGames
        self.selectedGameId = initialGameId
        self.eCoresEnabled = d.bool(forKey: "cb_eCoresEnabled")
        self.apps = loadedApps
        self.selectedAppIds = initialAppIds
        self.optimizations = loadedOptimizations
        self.shiftScrollFixEnabled = d.object(forKey: "gm_shiftScrollFixEnabled") == nil
            ? true
            : d.bool(forKey: "gm_shiftScrollFixEnabled")
        self.shortcutBlockerEnabled = d.object(forKey: "gm_shortcutBlockerEnabled") == nil
            ? true
            : d.bool(forKey: "gm_shortcutBlockerEnabled")
        self.blockedShortcuts = loadedShortcuts
        self.autoEnabled = d.bool(forKey: "gm_autoEnabled")
        self.autoWatchGames = initialAutoWatch
        self.selectedTimerSeconds = initialTimerSeconds
        self.keepDisplayAwake = initialKeepDisplayAwake
        self.batteryGuardEnabled = initialBatteryGuard
        self.savedBaseLidMode = initialBaseLid
        self.lidMode = initialBaseLid

        let currentLid = detectedLid ? LidSensorMonitor.readCurrentLidClosed() : false
        self.isLidClosed = currentLid
        self.lastLidClosed = currentLid
        self.powerInfo = Self.readPowerInfo()
        self.accessibilityGranted = AXIsProcessTrusted()

        registerSystemObservers()

        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)

        if didMigrateApps {
            saveApps()
        }

        // Ensure disablesleep is never left stuck after a crash or reboot.
        Task.detached(priority: .utility) {
            _ = Self.execCtl(["clamshell-off"])
        }

        refreshAll()
        updateLidMonitorState()
        updatePowerMonitorState()
        updateSlowMonitorState()
        scheduleLaunchUpdateCheck()
    }

    private func registerSystemObservers() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cleanupBeforeQuit()
            }
        }

        let wsCenter = NSWorkspace.shared.notificationCenter

        wsCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cleanupBeforeQuit()
            }
        }

        wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSystemWillSleep()
            }
        }

        wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSystemDidWake()
            }
        }
    }

    private func saveGames() {
        if let data = try? JSONEncoder().encode(games) {
            UserDefaults.standard.set(data, forKey: "gm_games_v1")
        }
    }

    private func saveApps() {
        if let data = try? JSONEncoder().encode(apps) {
            UserDefaults.standard.set(data, forKey: "gm_apps_v1")
        }
    }

    private func saveBlockedShortcuts() {
        if let data = try? JSONEncoder().encode(blockedShortcuts) {
            UserDefaults.standard.set(data, forKey: "cb_blockedShortcuts_v1")
        }
    }

    private func saveOptimizations() {
        if let data = try? JSONEncoder().encode(optimizations) {
            UserDefaults.standard.set(data, forKey: "cb_optimizations_v1")
        }
    }

    var menuBarIconName: String {
        if isActive { return "bolt.fill" }
        if lidMode == .awake { return "cup.and.saucer.fill" }
        return "bolt"
    }

    var hasBattery: Bool {
        powerInfo.batteryPercent != nil
    }

    var availableLidModes: [LidMode] {
        hasLid ? [.sleepOnLid, .awake, .systemDefault] : [.systemDefault, .awake]
    }

    var baseLidModeTitle: String {
        savedBaseLidMode.title
    }

    var activeBlockedShortcuts: [BlockedShortcut] {
        blockedShortcuts.filter(\.isEnabled)
    }

    var isAnyInputGuardEnabled: Bool {
        shiftScrollFixEnabled || (shortcutBlockerEnabled && !activeBlockedShortcuts.isEmpty)
    }

    var inputGuardConfig: InputGuardConfig {
        InputGuardConfig(
            fixShiftScroll: shiftScrollFixEnabled,
            blockShortcuts: shortcutBlockerEnabled,
            activeShortcuts: activeBlockedShortcuts,
            isPausedForRecording: isRecordingShortcut
        )
    }

    var selectedGameEntry: GameEntry? {
        games.first(where: { $0.id == selectedGameId })
    }

    var resolvedGamePattern: String {
        selectedGameEntry?.ctlPattern ?? ""
    }

    var resolvedAppPattern: String {
        guard eCoresEnabled else { return "NONE" }
        let patterns = apps
            .filter { !$0.isBuiltInNone && selectedAppIds.contains($0.id) }
            .map(\.ctlPattern)
        return sanitizeSecPatterns(patterns.joined(separator: ","))
    }

    var resolvedOptsPattern: String {
        optimizations.ctlPattern
    }

    var activeOptSet: Set<String> {
        normalizedOptSet(activeOpts)
    }

    var selectedAppsCount: Int {
        apps.filter { !$0.isBuiltInNone && selectedAppIds.contains($0.id) }.count
    }

    var effectiveMainPatternForApply: String {
        if autoEnabled && isActive && !activeMain.isEmpty {
            return activeMain
        }
        return resolvedGamePattern
    }

    var selectionDiffersFromActive: Bool {
        guard isActive else { return false }
        let gameDiffers = !autoEnabled && !resolvedGamePattern.isEmpty && resolvedGamePattern != activeMain
        let appsDiffer = normalizedSecSet(resolvedAppPattern) != normalizedSecSet(activeSec)
        let optsDiffer = normalizedOptSet(resolvedOptsPattern) != normalizedOptSet(activeOpts)
        return gameDiffers || appsDiffer || optsDiffer
    }

    var activeWatchTargets: [WatchTarget] {
        games.compactMap { game in
            guard autoWatchGames.contains(game.id) else { return nil }
            return WatchTarget(
                gameId: game.id,
                ctlPattern: game.ctlPattern,
                detectPattern: game.effectiveDetectPattern
            )
        }
    }

    func gameDisplayName(for ctlPattern: String) -> String {
        if let match = games.first(where: { $0.ctlPattern == ctlPattern }) {
            return match.name
        }
        return ctlPattern
    }

    func appDisplaySummary(for rawPattern: String) -> String {
        let clean = sanitizeSecPatterns(rawPattern)
        if clean == "NONE" { return "None" }
        let names = clean.split(separator: ",").map { token -> String in
            let pat = String(token)
            if let match = apps.first(where: { $0.ctlPattern == pat }) {
                return match.name
            }
            return pat
        }
        if names.count <= 2 {
            return names.joined(separator: ", ")
        }
        return "\(names[0]), \(names[1]) +\(names.count - 2)"
    }

    var activeSummary: String {
        if isActive {
            let mainName = gameDisplayName(for: activeMain)
            let secName = appDisplaySummary(for: activeSec)
            let prefix = startedByAuto ? "Auto: " : ""
            return "\(prefix)\(mainName) • \(secName)"
        }
        if lidMode == .awake {
            if awakeEndDate != nil && awakeRemainingSeconds > 0 {
                return "Keep Awake: \(formatRemaining(awakeRemainingSeconds)) left"
            }
            return "Keep Awake: sleep prevented"
        }
        if autoEnabled {
            if let suppressed = suppressedTarget {
                let name = gameDisplayName(for: suppressed.ctlPattern)
                return "Auto: paused (\(name))"
            }
            let targets = activeWatchTargets
            if targets.isEmpty { return "Auto: select at least 1 game" }
            if targets.count == 1 {
                let name = gameDisplayName(for: targets[0].ctlPattern)
                return "Auto: waiting for \(name)…"
            }
            return "Auto: watching \(targets.count) games…"
        }
        return (hasLid && lidMode == .sleepOnLid) ? "Lid sleeps Mac" : "Off"
    }

    var powerStatusText: String {
        let source = powerInfo.isOnAC ? "AC Power" : "Battery"
        if let pct = powerInfo.batteryPercent {
            return "\(source) (\(pct)%)"
        }
        return source
    }

    // MARK: - Game list management

    func addGame(name rawName: String, pattern rawPattern: String, icon: String) -> String? {
        let cleanName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return "Enter a game name." }

        let patternSource = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? cleanName : rawPattern
        let cleanPattern = sanitizePattern(patternSource)
        guard !cleanPattern.isEmpty else { return "Process pattern must contain letters or digits." }

        let newEntry = GameEntry(
            id: UUID().uuidString,
            name: cleanName,
            ctlPattern: cleanPattern,
            detectPattern: nil,
            icon: icon
        )
        games.append(newEntry)
        selectedGameId = newEntry.id
        if autoEnabled {
            autoWatchGames.insert(newEntry.id)
        }
        return nil
    }

    func updateGameIcon(id: String, icon: String) {
        if let idx = games.firstIndex(where: { $0.id == id }) {
            games[idx].icon = icon
        }
    }

    func removeGame(id: String) {
        games.removeAll { $0.id == id }
        autoWatchGames.remove(id)
        if suppressedTarget?.gameId == id {
            suppressedTarget = nil
        }
        if selectedGameId == id {
            selectedGameId = games.first?.id ?? ""
        }
    }

    func restoreDefaultGames() {
        games = defaultGames
        selectedGameId = games.first?.id ?? ""
        autoWatchGames = Set(games.map(\.id))
    }

    // MARK: - Background apps management (E-cores, multi-select)

    func toggleAppSelection(_ app: AppEntry) {
        if app.isBuiltInNone {
            selectedAppIds.removeAll()
        } else if selectedAppIds.contains(app.id) {
            selectedAppIds.remove(app.id)
        } else {
            selectedAppIds.insert(app.id)
        }
    }

    func addApp(name rawName: String, pattern rawPattern: String, icon: String) -> String? {
        let cleanName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return "Enter an app name." }

        let patternSource = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? cleanName : rawPattern
        let cleanPattern = sanitizePattern(patternSource)
        guard !cleanPattern.isEmpty, cleanPattern.uppercased() != "NONE" else {
            return "Process pattern must be a valid name."
        }

        let newEntry = AppEntry(
            id: UUID().uuidString,
            name: cleanName,
            ctlPattern: cleanPattern,
            icon: icon
        )
        apps.append(newEntry)
        selectedAppIds.insert(newEntry.id)
        return nil
    }

    func updateAppIcon(id: String, icon: String) {
        if let idx = apps.firstIndex(where: { $0.id == id }) {
            apps[idx].icon = icon
        }
    }

    func removeApp(id: String) {
        guard let target = apps.first(where: { $0.id == id }), !target.isBuiltInNone else { return }
        apps.removeAll { $0.id == id }
        selectedAppIds.remove(id)
    }

    func restoreDefaultApps() {
        apps = defaultApps
        let valid = Set(apps.filter { !$0.isBuiltInNone }.map(\.id))
        selectedAppIds = selectedAppIds.intersection(valid)
    }

    func listRunningApplications() -> [RunningAppCandidate] {
        let myPid = ProcessInfo.processInfo.processIdentifier
        let excludedBundleIds: Set<String> = [
            "com.apple.finder",
            "com.apple.dock",
            "com.apple.systemuiserver",
            "com.apple.loginwindow"
        ]
        var seen = Set<String>()
        var results: [RunningAppCandidate] = []

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  app.processIdentifier != myPid,
                  !app.isTerminated else { continue }
            if let bid = app.bundleIdentifier?.lowercased(), excludedBundleIds.contains(bid) {
                continue
            }

            let execName = app.executableURL?.lastPathComponent ?? ""
            let display = (app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                $0.isEmpty ? nil : $0
            } ?? execName
            guard !display.isEmpty else { continue }

            let rawPattern = execName.isEmpty ? display : execName
            let cleanPattern = sanitizePattern(rawPattern)
            guard !cleanPattern.isEmpty, cleanPattern.uppercased() != "NONE" else { continue }

            let key = cleanPattern.lowercased()
            guard seen.insert(key).inserted else { continue }

            results.append(RunningAppCandidate(
                id: key,
                displayName: display,
                processPattern: cleanPattern
            ))
        }

        return results.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    // MARK: - Blocked shortcuts management

    func toggleShortcut(id: String) {
        if let idx = blockedShortcuts.firstIndex(where: { $0.id == id }) {
            blockedShortcuts[idx].isEnabled.toggle()
        }
    }

    func addCustomShortcut(name rawName: String, keyCode: UInt16, modifiers: ShortcutModifiers) -> String? {
        guard modifiers.hasPrimaryModifier else {
            return "Include at least one modifier (⌘, ⌃, ⌥, or Fn)."
        }

        let duplicate = blockedShortcuts.contains {
            !$0.isPreset && $0.keyCode == keyCode && $0.modifiers == modifiers
        }
        if duplicate {
            return "This shortcut is already in your list."
        }

        let temp = BlockedShortcut(
            id: UUID().uuidString,
            name: "",
            keyCode: keyCode,
            modifiers: modifiers,
            isEnabled: true,
            isPreset: false,
            presetKind: nil
        )
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "Custom (\(temp.shortcutBadge))" : trimmed

        let entry = BlockedShortcut(
            id: temp.id,
            name: finalName,
            keyCode: keyCode,
            modifiers: modifiers,
            isEnabled: true,
            isPreset: false,
            presetKind: nil
        )
        blockedShortcuts.append(entry)
        return nil
    }

    func removeShortcut(id: String) {
        guard let target = blockedShortcuts.first(where: { $0.id == id }), !target.isPreset else { return }
        blockedShortcuts.removeAll { $0.id == id }
    }

    func restoreDefaultShortcuts() {
        blockedShortcuts = defaultBlockedShortcuts
    }

    func toggleAutoWatch(_ id: String) {
        if autoWatchGames.contains(id) {
            autoWatchGames.remove(id)
            if suppressedTarget?.gameId == id {
                suppressedTarget = nil
            }
        } else {
            autoWatchGames.insert(id)
        }
    }

    private func targetMatching(ctlPattern: String) -> WatchTarget? {
        guard !ctlPattern.isEmpty else { return nil }
        if let game = games.first(where: { $0.ctlPattern == ctlPattern }) {
            return WatchTarget(
                gameId: game.id,
                ctlPattern: game.ctlPattern,
                detectPattern: game.effectiveDetectPattern
            )
        }
        return WatchTarget(gameId: ctlPattern, ctlPattern: ctlPattern, detectPattern: ctlPattern)
    }

    private func detectPattern(for ctlPattern: String) -> String {
        if let game = games.first(where: { $0.ctlPattern.caseInsensitiveCompare(ctlPattern) == .orderedSame }) {
            return game.effectiveDetectPattern
        }
        return ctlPattern
    }

    // MARK: - Power, Lid & Keep Awake Timer

    func setLidMode(_ mode: LidMode, sleepIfClosedNow: Bool = false) {
        if !hasLid && mode == .sleepOnLid { return }
        guard mode != lidMode else { return }
        powerNote = nil
        lastError = nil
        lidMode = mode

        if mode != .awake {
            savedBaseLidMode = mode
            UserDefaults.standard.set(mode.rawValue, forKey: "gm_baseLidMode")
        }

        if mode == .awake {
            startCaffeinate()
            clearAwakeTimer()
            lidBusy = true
            Task {
                let (code, output) = await Task.detached(priority: .userInitiated) {
                    Self.execCtl(["clamshell-on"])
                }.value
                lidBusy = false
                if code != 0 {
                    lastError = output.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        } else {
            stopCaffeinate()
            clearAwakeTimer()
            lastLidClosed = hasLid ? LidSensorMonitor.readCurrentLidClosed() : false
            isLidClosed = lastLidClosed
            lidBusy = true
            Task {
                let (code, output) = await Task.detached(priority: .userInitiated) {
                    Self.execCtl(["clamshell-off"])
                }.value
                lidBusy = false
                if code != 0 {
                    lastError = output.trimmingCharacters(in: .whitespacesAndNewlines)
                } else if hasLid && sleepIfClosedNow && mode == .sleepOnLid && LidSensorMonitor.readCurrentLidClosed() {
                    lastSleepTrigger = Date()
                    _ = await Task.detached(priority: .userInitiated) {
                        Self.execCtl(["sleep-now"])
                    }.value
                }
            }
        }

        updateLidMonitorState()
        updatePowerMonitorState()
        updateSlowMonitorState()
    }

    func selectAwakeTimerSeconds(_ seconds: Int) {
        guard selectedTimerSeconds != seconds else { return }
        selectedTimerSeconds = seconds
    }

    func startAwakeTimer() {
        guard lidMode == .awake else { return }
        configureAwakeTimer(selectedTimerSeconds)
    }

    func cancelAwakeTimer() {
        clearAwakeTimer()
    }

    private func configureAwakeTimer(_ seconds: Int) {
        countdownTask?.cancel()
        countdownTask = nil

        guard seconds > 0 else {
            awakeEndDate = nil
            awakeRemainingSeconds = 0
            return
        }

        let end = Date().addingTimeInterval(TimeInterval(seconds))
        awakeEndDate = end
        awakeRemainingSeconds = seconds

        countdownTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.lidMode == .awake, let endDate = self.awakeEndDate else { break }
                let remaining = Int(ceil(endDate.timeIntervalSinceNow))
                if remaining <= 0 {
                    self.awakeRemainingSeconds = 0
                    self.awakeEndDate = nil
                    let fallback = self.savedBaseLidMode
                    self.setLidMode(fallback, sleepIfClosedNow: true)
                    self.powerNote = "Keep Awake timer finished — reverted to \(fallback.title)"
                    break
                }
                self.awakeRemainingSeconds = remaining
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    break
                }
            }
        }
    }

    private func clearAwakeTimer() {
        countdownTask?.cancel()
        countdownTask = nil
        awakeEndDate = nil
        awakeRemainingSeconds = 0
    }

    func sleepDisplaysNow() {
        onRequestClosePopover?()
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            await Task.detached(priority: .userInitiated) {
                Self.runPmset(["displaysleepnow"])
            }.value
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        lastError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            lastError = "Launch at Login: \(error.localizedDescription)"
        }
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    private func updateLidMonitorState() {
        if hasLid && lidMode == .sleepOnLid {
            if lidSensorMonitor == nil {
                lastLidClosed = LidSensorMonitor.readCurrentLidClosed()
                isLidClosed = lastLidClosed
                lidSensorMonitor = LidSensorMonitor { [weak self] closed in
                    MainActor.assumeIsolated {
                        self?.handleLidStateChanged(closed)
                    }
                }
            }
        } else {
            lidSensorMonitor?.stop()
            lidSensorMonitor = nil
            cancelSleepTasks()
        }
    }

    private func cancelSleepTasks() {
        sleepRetryTask?.cancel()
        sleepRetryTask = nil
        wakeCheckTask?.cancel()
        wakeCheckTask = nil
    }

    private func handleLidStateChanged(_ closed: Bool) {
        guard hasLid else { return }
        let wasClosed = lastLidClosed
        isLidClosed = closed
        lastLidClosed = closed

        if !closed {
            cancelSleepTasks()
            lastSleepTrigger = .distantPast
            return
        }

        guard lidMode == .sleepOnLid else { return }

        if !wasClosed {
            let now = Date()
            if now.timeIntervalSince(lastSleepTrigger) > 0.35 {
                lastSleepTrigger = now
                triggerSleepSequence()
            }
        }
    }

    private func handleSystemWillSleep() {
        sleepRetryTask?.cancel()
        sleepRetryTask = nil
        if isActive {
            isActive = false
            activeMain = ""
            activeSec = "NONE"
            activeOpts = "NONE"
            telemetry = LiveTelemetry()
            startedByAuto = false
            activeAutoTarget = nil
            updateTelemetryMonitorState()
            updateInputGuardState()
            _ = Self.execCtl(["stop"], timeout: 2.5)
        }
    }

    private func handleSystemDidWake() {
        lastSleepTrigger = .distantPast
        let closedNow = hasLid ? LidSensorMonitor.readCurrentLidClosed() : false
        isLidClosed = closedNow
        lastLidClosed = closedNow
        refreshAll()

        guard hasLid && lidMode == .sleepOnLid else { return }

        wakeCheckTask?.cancel()
        wakeCheckTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self, self.hasLid, self.lidMode == .sleepOnLid else { return }
            let stillClosed = LidSensorMonitor.readCurrentLidClosed()
            self.isLidClosed = stillClosed
            self.lastLidClosed = stillClosed
            if stillClosed {
                self.lastSleepTrigger = Date()
                self.triggerSleepSequence()
            }
        }
    }

    private func triggerSleepSequence() {
        let ok = Self.sleepSystemImmediately()
        if !ok {
            Task.detached(priority: .userInitiated) {
                Self.runPmset(["sleepnow"])
            }
        }

        sleepRetryTask?.cancel()
        sleepRetryTask = Task { [weak self] in
            for attempt in 1...3 {
                do {
                    try await Task.sleep(for: .milliseconds(1200))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self, self.hasLid, self.lidMode == .sleepOnLid else { return }
                guard LidSensorMonitor.readCurrentLidClosed() else {
                    self.isLidClosed = false
                    self.lastLidClosed = false
                    return
                }
                if attempt == 1 {
                    if !Self.sleepSystemImmediately() {
                        await Task.detached(priority: .userInitiated) {
                            Self.runPmset(["sleepnow"])
                        }.value
                    }
                } else if attempt == 2 {
                    await Task.detached(priority: .userInitiated) {
                        Self.runPmset(["sleepnow"])
                    }.value
                } else {
                    _ = await Task.detached(priority: .userInitiated) {
                        Self.execCtl(["sleep-now"])
                    }.value
                }
            }
        }
    }

    private var needsSlowMonitor: Bool {
        autoEnabled
    }

    private var needsPowerMonitor: Bool {
        isPopoverVisible || (lidMode == .awake && batteryGuardEnabled && hasBattery)
    }

    func setPopoverVisible(_ visible: Bool) {
        isPopoverVisible = visible
        if visible {
            refreshAll()
            checkForUpdatesIfNeeded(force: false)
        } else {
            isRecordingShortcut = false
            telemetryTask?.cancel()
            telemetryTask = nil
        }
        updateTelemetryMonitorState()
        updatePowerMonitorState()
        updateInputGuardState()
    }

    func updateInputGuardState() {
        accessibilityGranted = AXIsProcessTrusted()
        let cfg = inputGuardConfig
        if isActive && cfg.needsTap {
            if inputGuardMonitor == nil {
                inputGuardMonitor = InputGuardMonitor()
            }
            if let monitor = inputGuardMonitor, monitor.apply(config: cfg) {
                inputGuardTapActive = true
                needsAccessibilityPermission = false
            } else {
                inputGuardMonitor = nil
                inputGuardTapActive = false
                needsAccessibilityPermission = true
            }
        } else {
            inputGuardMonitor?.stop()
            inputGuardMonitor = nil
            inputGuardTapActive = false
            needsAccessibilityPermission = false
        }
    }

    func requestAccessibilityPermission() {
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func updateTelemetryMonitorState() {
        if isPopoverVisible && isActive {
            if telemetryTask == nil {
                telemetryTask = Task { [weak self] in
                    while !Task.isCancelled {
                        do {
                            try await Task.sleep(for: .seconds(3))
                        } catch {
                            break
                        }
                        guard let self, self.isPopoverVisible, self.isActive else { break }
                        await self.refreshTelemetryOnly()
                    }
                }
            }
        } else {
            telemetryTask?.cancel()
            telemetryTask = nil
        }
    }

    private func updatePowerMonitorState() {
        if needsPowerMonitor {
            if powerSourceMonitor == nil {
                powerSourceMonitor = PowerSourceMonitor { [weak self] in
                    MainActor.assumeIsolated {
                        self?.handlePowerSourceChanged()
                    }
                }
            }
        } else {
            powerSourceMonitor?.stop()
            powerSourceMonitor = nil
        }
    }

    private func handlePowerSourceChanged() {
        let power = Self.readPowerInfo()
        powerInfo = power
        evaluateBatteryGuard(with: power)
    }

    private func evaluateBatteryGuard(with power: PowerInfo) {
        if lidMode == .awake,
           batteryGuardEnabled,
           !power.isOnAC,
           let pct = power.batteryPercent,
           pct <= batteryCutoffPercent {
            let fallback = savedBaseLidMode
            setLidMode(fallback, sleepIfClosedNow: true)
            powerNote = "Keep Awake stopped (battery ≤ \(batteryCutoffPercent)%)"
        }
    }

    private func updateSlowMonitorState() {
        if needsSlowMonitor {
            if autoActivityToken == nil {
                autoActivityToken = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep,
                    reason: "ClutchBar Auto game detection"
                )
            }
            if slowMonitorTask == nil {
                slowMonitorTask = Task { [weak self] in
                    while !Task.isCancelled {
                        guard let self else { break }
                        if self.autoEnabled {
                            await self.gameAutoTick()
                        }
                        do {
                            try await Task.sleep(for: .seconds(5))
                        } catch {
                            break
                        }
                    }
                }
            }
        } else {
            slowMonitorTask?.cancel()
            slowMonitorTask = nil
            if let token = autoActivityToken {
                ProcessInfo.processInfo.endActivity(token)
                autoActivityToken = nil
            }
        }
    }

    private func startCaffeinate() {
        stopCaffeinate()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        var args = ["-i", "-s", "-w", "\(ProcessInfo.processInfo.processIdentifier)"]
        if keepDisplayAwake {
            args.insert("-d", at: 0)
        }
        proc.arguments = args
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            caffeinateProcess = proc
        } catch {
            lastError = "caffeinate error: \(error.localizedDescription)"
        }
    }

    private func stopCaffeinate() {
        if let proc = caffeinateProcess {
            if proc.isRunning {
                proc.terminate()
            }
            caffeinateProcess = nil
        }
    }

    func cleanupBeforeQuit() {
        guard !hasCleanedUp else { return }
        hasCleanedUp = true

        telemetryTask?.cancel()
        telemetryTask = nil
        slowMonitorTask?.cancel()
        slowMonitorTask = nil
        launchUpdateCheckTask?.cancel()
        launchUpdateCheckTask = nil
        if let token = autoActivityToken {
            ProcessInfo.processInfo.endActivity(token)
            autoActivityToken = nil
        }
        cancelSleepTasks()
        lidSensorMonitor?.stop()
        lidSensorMonitor = nil
        powerSourceMonitor?.stop()
        powerSourceMonitor = nil
        inputGuardMonitor?.stop()
        inputGuardMonitor = nil
        clearAwakeTimer()
        stopCaffeinate()
        if isActive {
            isActive = false
            _ = Self.execCtl(["stop"], timeout: 3.0)
        }
        if lidMode == .awake {
            _ = Self.execCtl(["clamshell-off"], timeout: 2.5)
        }
    }

    // MARK: - Game Mode Control & Telemetry

    func refreshAll(checkUpdates: Bool = false) {
        let checkLid = hasLid
        if checkUpdates {
            checkForUpdatesIfNeeded(force: true)
        }
        Task {
            let (gmStatus, power, lid) = await Task.detached(priority: .userInitiated) {
                (
                    Self.execCtl(["status"]),
                    Self.readPowerInfo(),
                    checkLid ? LidSensorMonitor.readCurrentLidClosed() : false
                )
            }.value
            applyStatus(code: gmStatus.0, output: gmStatus.1)
            powerInfo = power
            evaluateBatteryGuard(with: power)
            isLidClosed = lid
            accessibilityGranted = AXIsProcessTrusted()
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            if isActive && isPopoverVisible {
                await refreshTelemetryOnly()
            }
            updateTelemetryMonitorState()
            updatePowerMonitorState()
            updateSlowMonitorState()
        }
    }

    private func refreshTelemetryOnly() async {
        guard isActive, !activeMain.isEmpty else {
            telemetry = LiveTelemetry()
            return
        }
        guard isPopoverVisible else { return }
        let mainDet = detectPattern(for: activeMain)
        let secPats = Array(normalizedSecSet(activeSec))
        let snap = await Task.detached(priority: .utility) {
            Self.measureTelemetry(mainDetectPattern: mainDet, secPatterns: secPats)
        }.value
        if isActive {
            telemetry = snap
            if needsAccessibilityPermission || !accessibilityGranted {
                updateInputGuardState()
            }
        }
    }

    func start(
        mainPattern: String,
        secPattern: String,
        optsPattern: String? = nil,
        fromAuto: Bool = false
    ) {
        let cleanMain = sanitizePattern(mainPattern)
        guard !cleanMain.isEmpty else {
            lastError = "Select or add a game from the list."
            return
        }
        let cleanSec = sanitizeSecPatterns(secPattern)
        let rawOpts = optsPattern ?? resolvedOptsPattern
        let cleanOpts = sanitizeSecPatterns(rawOpts)

        isBusy = true
        lastError = nil
        if !fromAuto {
            startedByAuto = false
            activeAutoTarget = nil
            suppressedTarget = nil
            missedChecks = 0
        }

        Task {
            let (code, output) = await Task.detached(priority: .userInitiated) {
                Self.execCtl(["start", cleanMain, cleanSec, cleanOpts], timeout: 10.0)
            }.value
            isBusy = false
            var hadError = false
            if code != 0 {
                hadError = true
                let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
                lastError = trimmed.isEmpty ? "clutchbar-ctl start failed (exit \(code))." : trimmed
                if fromAuto {
                    startedByAuto = false
                    activeAutoTarget = nil
                }
            }
            let (sCode, sOut) = await Task.detached(priority: .userInitiated) {
                Self.execCtl(["status"])
            }.value
            applyStatus(code: sCode, output: sOut, preserveError: hadError)
            if isActive && isPopoverVisible {
                await refreshTelemetryOnly()
            }
            updateTelemetryMonitorState()
            updateSlowMonitorState()
        }
    }

    func forceReset() {
        isBusy = true
        lastError = nil
        startedByAuto = false
        activeAutoTarget = nil
        suppressedTarget = nil
        missedChecks = 0

        Task {
            let (code, output) = await Task.detached(priority: .userInitiated) {
                Self.execCtl(["reset"], timeout: 6.0)
            }.value
            isBusy = false
            if code != 0 {
                lastError = output.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                isActive = false
                activeMain = ""
                activeSec = "NONE"
                activeOpts = "NONE"
                telemetry = LiveTelemetry()
                lastError = nil
            }
            updateTelemetryMonitorState()
            updateInputGuardState()
            updateSlowMonitorState()
        }
    }

    func stop(fromAuto: Bool = false) {
        let previousTarget = activeAutoTarget ?? targetMatching(ctlPattern: activeMain)
        isBusy = true
        lastError = nil
        startedByAuto = false
        activeAutoTarget = nil
        missedChecks = 0
        if !fromAuto && autoEnabled {
            suppressedTarget = previousTarget
        }

        Task {
            let (code, output) = await Task.detached(priority: .userInitiated) {
                Self.execCtl(["stop"], timeout: 10.0)
            }.value
            isBusy = false
            var hadError = false
            if code != 0 {
                hadError = true
                let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
                lastError = trimmed.isEmpty ? "clutchbar-ctl stop failed (exit \(code))." : trimmed
            }
            let (sCode, sOut) = await Task.detached(priority: .userInitiated) {
                Self.execCtl(["status"])
            }.value
            applyStatus(code: sCode, output: sOut, preserveError: hadError)
            updateSlowMonitorState()
        }
    }

    private func gameAutoTick() async {
        guard autoEnabled, !isBusy else { return }

        let watchedTargets = activeWatchTargets
        let currentAuto = activeAutoTarget ?? (isActive ? targetMatching(ctlPattern: activeMain) : nil)
        let suppressed = suppressedTarget

        var patternsToCheck: [WatchTarget] = watchedTargets
        if let currentAuto, !patternsToCheck.contains(currentAuto) {
            patternsToCheck.append(currentAuto)
        }
        if let suppressed, !patternsToCheck.contains(suppressed) {
            patternsToCheck.append(suppressed)
        }
        guard !patternsToCheck.isEmpty else { return }

        let (statusResult, runningTargets) = await Task.detached(priority: .utility) {
            let status = Self.execCtl(["status"])
            let lines = Self.snapshotProcessCommands()
            let running = Set(patternsToCheck.filter { Self.matches(pattern: $0.detectPattern, in: lines) })
            return (status, running)
        }.value

        guard autoEnabled, !isBusy else { return }
        applyStatus(code: statusResult.0, output: statusResult.1, preserveError: lastError != nil)

        if let suppressed, !runningTargets.contains(suppressed) {
            suppressedTarget = nil
        }

        if isActive {
            let activeTarget = activeAutoTarget ?? targetMatching(ctlPattern: activeMain)
            if let activeTarget, runningTargets.contains(activeTarget) {
                activeAutoTarget = activeTarget
                startedByAuto = true
                missedChecks = 0
            } else if let nextTarget = watchedTargets.first(where: {
                runningTargets.contains($0) && $0 != suppressedTarget
            }) {
                missedChecks = 0
                startedByAuto = true
                activeAutoTarget = nextTarget
                selectedGameId = nextTarget.gameId
                start(mainPattern: nextTarget.ctlPattern, secPattern: resolvedAppPattern, fromAuto: true)
            } else {
                missedChecks += 1
                if missedChecks >= 2 {
                    stop(fromAuto: true)
                }
            }
        } else {
            missedChecks = 0
            if lastError == nil, let detected = watchedTargets.first(where: {
                runningTargets.contains($0) && $0 != suppressedTarget
            }) {
                startedByAuto = true
                activeAutoTarget = detected
                selectedGameId = detected.gameId
                start(mainPattern: detected.ctlPattern, secPattern: resolvedAppPattern, fromAuto: true)
            }
        }
    }

    private func applyStatus(code: Int32, output: String, preserveError: Bool = false) {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("ON|") {
            let parts = trimmed.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            isActive = true
            activeMain = parts.count > 1 ? parts[1] : ""
            activeSec = parts.count > 2 ? parts[2] : "NONE"
            activeOpts = parts.count > 3 ? parts[3] : "awdl,photos,icloud,spotlight,tm"
            needsHelperInstall = false
            helperInstallError = nil
            needsHelperUpdate = Self.isBundledHelperDifferentFromInstalled()
            if !preserveError { lastError = nil }
        } else if trimmed == "OFF" {
            isActive = false
            activeMain = ""
            activeSec = "NONE"
            activeOpts = "NONE"
            telemetry = LiveTelemetry()
            startedByAuto = false
            activeAutoTarget = nil
            needsHelperInstall = false
            helperInstallError = nil
            needsHelperUpdate = Self.isBundledHelperDifferentFromInstalled()
            if !preserveError { lastError = nil }
        } else if code != 0 {
            isActive = false
            activeOpts = "NONE"
            telemetry = LiveTelemetry()
            startedByAuto = false
            activeAutoTarget = nil
            let lower = trimmed.lowercased()
            let ctlMissing = !FileManager.default.isExecutableFile(atPath: "/usr/local/bin/clutchbar-ctl")
            let isAuthOrMissing = ctlMissing
                || lower.contains("password is required")
                || lower.contains("not allowed")
                || lower.contains("command not found")
                || lower.contains("no such file")
            needsHelperInstall = isAuthOrMissing
            needsHelperUpdate = false
            if isAuthOrMissing && hasBundledHelper {
                lastError = nil
            } else {
                lastError = trimmed.isEmpty ? "Missing sudoers permission for clutchbar-ctl" : trimmed
            }
        }
        updateTelemetryMonitorState()
        updateInputGuardState()
    }

    // MARK: - In-app helper installation (DMG / standalone app)

    func installHelper() {
        guard !isInstallingHelper else { return }
        guard let bundledURL = Bundle.main.url(forResource: "clutchbar-ctl", withExtension: nil) else {
            helperInstallError = "Bundled clutchbar-ctl not found inside app bundle. Run ./install.sh instead."
            return
        }
        let user = NSUserName()
        guard user.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else {
            helperInstallError = "Unsupported macOS username format. Run ./install.sh instead."
            return
        }

        isInstallingHelper = true
        helperInstallError = nil

        Task {
            let (code, output) = await Task.detached(priority: .userInitiated) {
                Self.runPrivilegedHelperInstall(bundledCtlURL: bundledURL, username: user)
            }.value

            isInstallingHelper = false
            if code == 0 {
                needsHelperInstall = false
                needsHelperUpdate = false
                helperInstallError = nil
                lastError = nil
                refreshAll()
            } else {
                let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.contains("-128") || trimmed.localizedCaseInsensitiveContains("User canceled") {
                    helperInstallError = nil
                } else {
                    helperInstallError = trimmed.isEmpty
                        ? "Helper installation failed (exit \(code))."
                        : trimmed
                }
            }
        }
    }

    nonisolated private static func isBundledHelperDifferentFromInstalled() -> Bool {
        guard let bundledURL = Bundle.main.url(forResource: "clutchbar-ctl", withExtension: nil),
              let bundledData = try? Data(contentsOf: bundledURL),
              let installedData = try? Data(contentsOf: URL(fileURLWithPath: "/usr/local/bin/clutchbar-ctl")) else {
            return false
        }
        return bundledData != installedData
    }

    nonisolated private static func runPrivilegedHelperInstall(bundledCtlURL: URL, username: String) -> (Int32, String) {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("clutchbar-setup-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return (-1, "Could not create temporary setup directory: \(error.localizedDescription)")
        }
        defer { try? fm.removeItem(at: tmpDir) }

        let stagedCtl = tmpDir.appendingPathComponent("clutchbar-ctl")
        let stagedSudoers = tmpDir.appendingPathComponent("clutchbar-ctl.sudoers")
        let setupScript = tmpDir.appendingPathComponent("setup.sh")

        let sudoersContent = """
        # Managed by ClutchBar installer
        # Allows \(username) to invoke only the root-owned /usr/local/bin/clutchbar-ctl helper.
        \(username) ALL=(root) NOPASSWD: /usr/local/bin/clutchbar-ctl start *, /usr/local/bin/clutchbar-ctl stop, /usr/local/bin/clutchbar-ctl reset, /usr/local/bin/clutchbar-ctl status, /usr/local/bin/clutchbar-ctl clamshell-on, /usr/local/bin/clutchbar-ctl clamshell-off, /usr/local/bin/clutchbar-ctl clamshell-status, /usr/local/bin/clutchbar-ctl sleep-now

        """

        let scriptContent = """
        #!/bin/bash
        set -euo pipefail
        DIR="$(cd "$(dirname "$0")" && pwd)"
        mkdir -p /usr/local/bin /etc/sudoers.d
        install -o root -g wheel -m 0755 "${DIR}/clutchbar-ctl" /usr/local/bin/clutchbar-ctl
        if [[ "$(/usr/local/bin/clutchbar-ctl status 2>/dev/null || true)" == ON* ]]; then
          /usr/local/bin/clutchbar-ctl stop >/dev/null 2>&1 || true
        fi
        visudo -cf "${DIR}/clutchbar-ctl.sudoers" >/dev/null
        install -o root -g wheel -m 0440 "${DIR}/clutchbar-ctl.sudoers" /etc/sudoers.d/clutchbar-ctl
        """

        do {
            try fm.copyItem(at: bundledCtlURL, to: stagedCtl)
            try sudoersContent.write(to: stagedSudoers, atomically: true, encoding: .utf8)
            try scriptContent.write(to: setupScript, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: setupScript.path)
        } catch {
            return (-1, "Failed to stage helper files: \(error.localizedDescription)")
        }

        let appleScript = """
        on run argv
            set scriptPath to item 1 of argv
            do shell script "/bin/bash " & quoted form of scriptPath with administrator privileges with prompt "ClutchBar needs administrator privileges to install its system helper (/usr/local/bin/clutchbar-ctl) and scoped sudoers rule."
        end run
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript, "--", setupScript.path]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
        } catch {
            return (-1, "Failed to launch macOS authorization dialog: \(error.localizedDescription)")
        }

        let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: outputData, as: UTF8.self)
        return (process.terminationStatus, output)
    }

    // MARK: - Silent app updates (GitHub Releases)

    private func scheduleLaunchUpdateCheck() {
        launchUpdateCheckTask?.cancel()
        launchUpdateCheckTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.checkForUpdatesIfNeeded(force: false)
        }
    }

    func checkForUpdatesIfNeeded(force: Bool) {
        guard !isCheckingForUpdates, !isUpdatingApp else { return }
        if !force, let last = lastUpdateCheckDate, Date().timeIntervalSince(last) < 12 * 3600 {
            return
        }
        isCheckingForUpdates = true
        lastUpdateCheckDate = Date()

        Task {
            let latest = await AppUpdater.checkLatestRelease()
            isCheckingForUpdates = false
            if let latest {
                availableUpdate = latest
            } else if force {
                availableUpdate = nil
            }
        }
    }

    func installAvailableUpdate() {
        guard let update = availableUpdate, !isUpdatingApp else { return }

        let targetAppURL = Bundle.main.bundleURL
        guard let downloadURL = update.downloadURL, targetAppURL.pathExtension == "app" else {
            NSWorkspace.shared.open(update.releasePageURL)
            return
        }
        guard let signatureURL = update.signatureURL else {
            updateError = AppUpdaterError.missingSignature.localizedDescription
            return
        }

        isUpdatingApp = true
        updateError = nil
        updateStatusText = "Downloading v\(update.version)…"

        Task {
            do {
                let staged = try await Task.detached(priority: .userInitiated) {
                    try await AppUpdater.downloadAndStageApp(from: downloadURL, signatureURL: signatureURL) { status in
                        Task { @MainActor [weak self] in
                            self?.updateStatusText = status
                        }
                    }
                }.value

                updateStatusText = "Installing and restarting…"
                try AppUpdater.launchSwapAndRelaunch(
                    stagedAppURL: staged.stagedAppURL,
                    tempDirURL: staged.tempDirURL,
                    targetAppURL: targetAppURL
                )
                cleanupBeforeQuit()
                NSApp.terminate(nil)
            } catch {
                isUpdatingApp = false
                updateStatusText = nil
                let msg = error.localizedDescription
                if !msg.contains("-128") && !msg.localizedCaseInsensitiveContains("User canceled") {
                    updateError = msg
                }
            }
        }
    }

    // MARK: - System helpers

    nonisolated static func execCtl(_ args: [String], timeout: TimeInterval = 6.0) -> (Int32, String) {
        final class OutputBox: @unchecked Sendable {
            private let lock = NSLock()
            private var data = Data()
            private var closed = false

            func append(_ chunk: Data) {
                lock.lock()
                data.append(chunk)
                lock.unlock()
            }

            func markClosed() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if closed { return false }
                closed = true
                return true
            }

            func snapshot() -> Data {
                lock.lock()
                defer { lock.unlock() }
                return data
            }
        }

        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-n", "/usr/local/bin/clutchbar-ctl"] + args
        process.standardOutput = pipe
        process.standardError = pipe

        let box = OutputBox()
        let procSem = DispatchSemaphore(value: 0)
        let eofGroup = DispatchGroup()
        let readHandle = pipe.fileHandleForReading

        eofGroup.enter()
        readHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                if box.markClosed() { eofGroup.leave() }
            } else {
                box.append(chunk)
            }
        }

        process.terminationHandler = { _ in
            procSem.signal()
        }

        do {
            try process.run()
        } catch {
            readHandle.readabilityHandler = nil
            if box.markClosed() { eofGroup.leave() }
            return (-1, error.localizedDescription)
        }

        if procSem.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            readHandle.readabilityHandler = nil
            if box.markClosed() { eofGroup.leave() }
            return (-2, "clutchbar-ctl timed out (\(Int(timeout))s). Use \"Force Reset\".")
        }

        _ = eofGroup.wait(timeout: .now() + 0.3)
        readHandle.readabilityHandler = nil
        if box.markClosed() { eofGroup.leave() }
        let text = String(decoding: box.snapshot(), as: UTF8.self)
        return (process.terminationStatus, text)
    }

    nonisolated private static func runCommandOutput(_ path: String, arguments: [String]) -> String? {
        let proc = Process()
        let pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        } catch {
            return nil
        }
    }

    nonisolated private static func matchesSingle(
        pattern: String,
        regex: NSRegularExpression?,
        in text: String
    ) -> Bool {
        if let regex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            return regex.firstMatch(in: text, range: range) != nil
        }
        return !pattern.isEmpty && text.localizedCaseInsensitiveContains(pattern)
    }

    nonisolated static func measureTelemetry(mainDetectPattern: String, secPatterns: [String]) -> LiveTelemetry {
        guard let out = runCommandOutput("/bin/ps", arguments: ["-axo", "pid=,ni=,state=,command="]) else {
            return LiveTelemetry()
        }

        var parsed: [(pid: Int32, nice: Int, state: String, cmd: String)] = []
        for rawLine in out.split(separator: "\n") {
            let trimmed = rawLine.drop(while: { $0 == " " || $0 == "\t" })
            guard let firstSpace = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
            guard let pid = Int32(trimmed[..<firstSpace]) else { continue }

            let rest1 = trimmed[firstSpace...].drop(while: { $0 == " " || $0 == "\t" })
            guard let secondSpace = rest1.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
            let nice = Int(rest1[..<secondSpace]) ?? 0

            let rest2 = rest1[secondSpace...].drop(while: { $0 == " " || $0 == "\t" })
            guard let thirdSpace = rest2.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
            let state = String(rest2[..<thirdSpace])

            let cmd = String(rest2[thirdSpace...].drop(while: { $0 == " " || $0 == "\t" }))
            if cmd.contains("clutchbar-ctl") || cmd.contains("clutchbar-menu") || cmd.hasPrefix("/bin/ps ") {
                continue
            }
            parsed.append((pid, nice, state, cmd))
        }

        let myPid = ProcessInfo.processInfo.processIdentifier
        let mainRegex = mainDetectPattern.isEmpty
            ? nil
            : try? NSRegularExpression(pattern: mainDetectPattern, options: [.caseInsensitive])

        var gameCount = 0
        for item in parsed where item.pid != myPid {
            if matchesSingle(pattern: mainDetectPattern, regex: mainRegex, in: item.cmd) {
                gameCount += 1
            }
        }

        var matchedSecPids = Set<Int32>()
        for sp in secPatterns where !sp.isEmpty && sp != "NONE" {
            let expanded = expandedSecRegexPattern(sp)
            let rx = try? NSRegularExpression(pattern: expanded, options: [.caseInsensitive])
            for item in parsed where item.pid != myPid {
                if matchesSingle(pattern: sp, regex: rx, in: item.cmd) {
                    matchedSecPids.insert(item.pid)
                }
            }
        }

        var eCoresCount = 0
        for pid in matchedSecPids {
            if let item = parsed.first(where: { $0.pid == pid }), item.nice >= 10 {
                eCoresCount += 1
            }
        }

        let photosProcs: Set<String> = ["photoanalysisd", "mediaanalysisd", "photolibraryd"]
        let icloudProcs: Set<String> = ["cloudd", "bird"]
        let spotlightPids = readPidFile("/var/run/clutchbar/spotlight.pids")

        var photosFrozen = 0
        var photosActive = 0
        var icloudFrozen = 0
        var icloudActive = 0
        var spotlightThrottled = false

        for item in parsed where item.pid != myPid {
            let firstToken = String(item.cmd.split(separator: " ", maxSplits: 1).first ?? "")
            let exeName = URL(fileURLWithPath: firstToken).lastPathComponent
            let isFrozen = item.state.hasPrefix("T")

            if photosProcs.contains(exeName) {
                if isFrozen { photosFrozen += 1 } else { photosActive += 1 }
            } else if icloudProcs.contains(exeName) {
                if isFrozen { icloudFrozen += 1 } else { icloudActive += 1 }
            } else if exeName == "mds_stores" {
                if spotlightPids.contains(item.pid) {
                    spotlightThrottled = true
                }
            }
        }

        return LiveTelemetry(
            gameDetected: gameCount > 0,
            gameProcessCount: gameCount,
            eCoresCount: eCoresCount,
            photosFrozen: photosFrozen,
            photosActive: photosActive,
            icloudFrozen: icloudFrozen,
            icloudActive: icloudActive,
            backupActive: isTimeMachineRunning(),
            awdlDown: isAwdlDown(),
            spotlightThrottled: spotlightThrottled
        )
    }

    nonisolated private static func isTimeMachineRunning() -> Bool {
        guard let text = runCommandOutput("/usr/bin/tmutil", arguments: ["status"]) else { return false }
        return text.contains("Running = 1")
    }

    nonisolated private static func readPidFile(_ path: String) -> Set<Int32> {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return Set(text.split(whereSeparator: \.isNewline).compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) })
    }

    nonisolated private static func isAwdlDown() -> Bool {
        guard let firstLine = runCommandOutput("/sbin/ifconfig", arguments: ["awdl0"])?.split(separator: "\n").first else {
            return false
        }
        let line = String(firstLine)
        let rx = try? NSRegularExpression(pattern: #"\bUP\b"#)
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        return rx?.firstMatch(in: line, range: range) == nil
    }

    nonisolated private static func expandedSecRegexPattern(_ pat: String) -> String {
        if pat.caseInsensitiveCompare("Safari") == .orderedSame {
            return #"Safari|Web App\.app|com\.apple\.WebKit\.WebContent"#
        }
        if pat.caseInsensitiveCompare("Music") == .orderedSame {
            return #"Music\.app"#
        }
        if pat.caseInsensitiveCompare("SteamHelper") == .orderedSame {
            return #"steamwebhelper|Steam Helper"#
        }
        return pat
    }

    nonisolated static func sleepSystemImmediately() -> Bool {
        let port = IOPMFindPowerManagement(kIOMainPortDefault)
        guard port != 0 else { return false }
        defer { IOServiceClose(port) }
        return IOPMSleepSystem(port) == kIOReturnSuccess
    }

    nonisolated static func runPmset(_ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    nonisolated static func readPowerInfo() -> PowerInfo {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return PowerInfo(isOnAC: true, batteryPercent: nil)
        }
        let providingType = IOPSGetProvidingPowerSourceType(snapshot)?.takeRetainedValue() as? String
        var onAC = (providingType != kIOPMBatteryPowerKey)
        var percent: Int?

        if let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let desc = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] else {
                    continue
                }
                if providingType == nil, let state = desc[kIOPSPowerSourceStateKey] as? String {
                    onAC = (state == kIOPMACPowerKey)
                }
                if let cur = desc[kIOPSCurrentCapacityKey] as? Int,
                   let max = desc[kIOPSMaxCapacityKey] as? Int,
                   max > 0 {
                    percent = Int((Double(cur) / Double(max) * 100.0).rounded())
                }
            }
        }
        return PowerInfo(isOnAC: onAC, batteryPercent: percent)
    }

    nonisolated static func snapshotProcessCommands() -> [String] {
        guard let output = runCommandOutput("/bin/ps", arguments: ["-axo", "command="]) else { return [] }
        return output.split(separator: "\n").compactMap { rawLine in
            let line = String(rawLine)
            if line.contains("clutchbar-ctl") || line.contains("clutchbar-menu") || line.hasPrefix("/bin/ps ") {
                return nil
            }
            return line
        }
    }

    nonisolated static func matches(pattern: String, in lines: [String]) -> Bool {
        guard !pattern.isEmpty, pattern != "NONE" else { return false }
        let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        return lines.contains { matchesSingle(pattern: pattern, regex: regex, in: $0) }
    }
}
