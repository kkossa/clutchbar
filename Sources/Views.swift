import SwiftUI
import AppKit

struct IconPickerGrid: View {
    let icons: [String]
    let selectedIcon: String
    let tint: Color
    let onSelect: (String) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 6)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 6) {
            ForEach(icons, id: \.self) { symbol in
                let active = (symbol == selectedIcon)
                Button {
                    onSelect(symbol)
                } label: {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .foregroundStyle(active ? .primary : .secondary)
                .adaptiveGlass(
                    tint: active ? tint.opacity(0.38) : nil,
                    interactive: true,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            }
        }
    }
}

struct GameModePopoverView: View {
    @Bindable var controller: GameModeController
    @State private var activeTab: MenuTab = .gameMode

    // Game list editing
    @State private var isEditingGames = false
    @State private var isAddingGame = false
    @State private var newGameName = ""
    @State private var newGamePattern = ""
    @State private var newGameIcon = "gamecontroller.fill"
    @State private var addGameError: String?
    @State private var editingIconGameId: String?
    @State private var runningApps: [RunningAppCandidate] = []

    // Background apps & optimizations UI
    @State private var isEditingApps = false
    @State private var isAddingApp = false
    @State private var newAppName = ""
    @State private var newAppPattern = ""
    @State private var newAppIcon = "app.fill"
    @State private var addAppError: String?
    @State private var editingIconAppId: String?
    @State private var showOptimizations = false

    // Shortcut recorder & editing
    @State private var isEditingShortcuts = false
    @State private var isAddingShortcut = false
    @State private var newShortcutName = ""
    @State private var recordedKeyCode: UInt16?
    @State private var recordedModifiers: ShortcutModifiers = []
    @State private var isCapturingKey = false
    @State private var addShortcutError: String?
    @State private var keyCaptureMonitor: Any?
    @State private var keyCaptureTap: ShortcutCaptureTap?

    private var startButtonTitle: String {
        if let entry = controller.selectedGameEntry {
            return "Enable for \(entry.name)"
        }
        return "Enable Game Mode"
    }

    private var appsSectionTitle: String {
        let count = controller.selectedAppsCount
        return count > 0 ? "Apps on E-cores (\(count))" : "Apps on E-cores"
    }

    private var gamesSectionTitle: String {
        if controller.autoEnabled {
            return "Watched games (\(controller.activeWatchTargets.count)/\(controller.games.count))"
        }
        return "Games (P-cores)"
    }

    @ViewBuilder
    private func optimizationRow(
        icon: String,
        title: String,
        subtitle: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isOn.wrappedValue ? .blue : .secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.caption2.weight(.semibold))
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }

    private var shortcutsSectionTitle: String {
        let count = controller.activeBlockedShortcuts.count
        return count > 0 ? "Blocked shortcuts (\(count))" : "Blocked shortcuts"
    }

    private var recordedPreviewBadge: String? {
        guard let code = recordedKeyCode else { return nil }
        let temp = BlockedShortcut(
            id: "preview",
            name: "",
            keyCode: code,
            modifiers: recordedModifiers,
            isEnabled: true,
            isPreset: false,
            presetKind: nil
        )
        return temp.shortcutBadge
    }

    private func daemonFreezeStatus(frozen: Int, active: Int) -> (text: String, color: Color) {
        if frozen > 0 && active == 0 {
            return ("frozen (\(frozen))", .green)
        }
        if frozen > 0 && active > 0 {
            return ("partial (\(frozen))", .orange)
        }
        if active == 0 {
            return ("idle", .green)
        }
        return ("active", .orange)
    }

    @ViewBuilder
    private func telemetryRow(icon: String, label: String, status: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 12)
            Text("\(label):")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(status)
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    @ViewBuilder
    private func sectionHeader(
        title: String,
        isAdding: Bool,
        isEditing: Bool,
        addHelp: String,
        onToggleAdd: @escaping () -> Void,
        onToggleEdit: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: onToggleAdd) {
                Image(systemName: isAdding ? "xmark" : "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
            }
            .buttonStyle(.plain)
            .foregroundStyle(isAdding ? .primary : .secondary)
            .adaptiveGlass(interactive: true, in: Capsule())
            .help(addHelp)

            Button(isEditing ? "Done" : "Edit", action: onToggleEdit)
                .buttonStyle(.plain)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(isEditing ? .blue : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .adaptiveGlass(
                    tint: isEditing ? .blue.opacity(0.22) : nil,
                    interactive: true,
                    in: Capsule()
                )
        }
    }

    private func handleCapturedShortcut(keyCode: UInt16, modifiers: ShortcutModifiers) {
        if !modifiers.hasPrimaryModifier {
            addShortcutError = "Hold ⌘, ⌃, ⌥, or Fn together with a key."
            return
        }
        recordedKeyCode = keyCode
        recordedModifiers = modifiers
        addShortcutError = nil
        stopKeyCapture()
    }

    private func startKeyCapture() {
        stopKeyCapture()
        addShortcutError = nil
        isCapturingKey = true
        controller.isRecordingShortcut = true
        NSApp.activate()

        // Prefer a temporary HID-level CGEventTap so global hotkeys (e.g. ⌥Space, ⌘Space)
        // are swallowed before macOS or other apps trigger them.
        let tap = ShortcutCaptureTap(
            onCapture: { keyCode, mods in
                handleCapturedShortcut(keyCode: keyCode, modifiers: mods)
            },
            onCancel: {
                stopKeyCapture()
            }
        )
        if tap.start() {
            keyCaptureTap = tap
            return
        }

        // Fallback when Accessibility permission is not yet granted.
        keyCaptureMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stopKeyCapture()
                return nil
            }
            let mods = ShortcutModifiers.from(eventFlags: event.modifierFlags, keyCode: event.keyCode)
            handleCapturedShortcut(keyCode: event.keyCode, modifiers: mods)
            return nil
        }
    }

    private func stopKeyCapture() {
        keyCaptureTap?.stop()
        keyCaptureTap = nil
        if let monitor = keyCaptureMonitor {
            NSEvent.removeMonitor(monitor)
            keyCaptureMonitor = nil
        }
        isCapturingKey = false
        controller.isRecordingShortcut = false
    }

    private func toggleRecordedModifier(_ mod: ShortcutModifiers) {
        stopKeyCapture()
        addShortcutError = nil
        if recordedModifiers.contains(mod) {
            recordedModifiers.remove(mod)
        } else {
            recordedModifiers.insert(mod)
        }
        if recordedKeyCode == nil {
            recordedKeyCode = 49 // Default to Space for quick ⌥Space / ⌘Space setup
        }
    }

    @ViewBuilder
    private func runningAppPickerMenu(onSelect: @escaping (RunningAppCandidate) -> Void) -> some View {
        Menu {
            if runningApps.isEmpty {
                Text("No running apps found")
            } else {
                ForEach(runningApps) { candidate in
                    Button("\(candidate.displayName)  (\(candidate.processPattern))") {
                        onSelect(candidate)
                    }
                }
            }
            Divider()
            Button("Refresh list") {
                runningApps = controller.listRunningApplications()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: 10, weight: .semibold))
                Text("Pick running app…")
                    .font(.caption2.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .adaptiveGlass(interactive: true, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            AdaptiveGlassContainer(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(MenuTab.allCases) { tab in
                        Button {
                            if activeTab == .input && tab != .input {
                                stopKeyCapture()
                            }
                            activeTab = tab
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: tab.icon)
                                    .font(.system(size: 11, weight: .semibold))
                                Text(tab.title)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .padding(.horizontal, 4)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(activeTab == tab ? .primary : .secondary)
                        .adaptiveGlass(
                            tint: activeTab == tab ? .accentColor.opacity(0.32) : nil,
                            interactive: true,
                            in: Capsule()
                        )
                    }
                }
            }

            if let update = controller.availableUpdate {
                appUpdateBanner(update)
            }

            if controller.hasBundledHelper && (controller.needsHelperInstall || controller.needsHelperUpdate) {
                helperSetupBanner
            }

            switch activeTab {
            case .gameMode:
                gameModeTab
            case .input:
                inputTab
            case .power:
                powerTab
            }

            if let error = controller.lastError, !error.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Force Reset") {
                        controller.forceReset()
                    }
                    .adaptiveGlassButtonStyle()
                    .controlSize(.small)
                    .disabled(controller.isBusy)
                }
            }

            Divider()
                .opacity(0.25)

            HStack(spacing: 8) {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(controller.launchAtLogin ? .green : .secondary)
                Text("Launch at login")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { controller.launchAtLogin },
                    set: { controller.setLaunchAtLogin($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }

            Divider()
                .opacity(0.3)

            HStack {
                Text(controller.activeSummary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    controller.refreshAll(checkUpdates: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .adaptiveGlassButtonStyle()
                .controlSize(.small)
                .help("Refresh status")

                Button("Quit") {
                    stopKeyCapture()
                    controller.cleanupBeforeQuit()
                    NSApp.terminate(nil)
                }
                .adaptiveGlassButtonStyle()
                .controlSize(.small)
            }
        }
        .padding(15)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear {
            stopKeyCapture()
        }
    }

    @ViewBuilder
    private func appUpdateBanner(_ update: AppUpdateInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Update available (v\(update.version))")
                        .font(.caption.weight(.semibold))
                    Text(controller.updateStatusText ?? "Current version: v\(AppUpdater.currentVersion)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    controller.installAvailableUpdate()
                } label: {
                    if controller.isUpdatingApp {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 48)
                    } else {
                        Text("Update")
                            .font(.caption2.weight(.semibold))
                    }
                }
                .adaptiveProminentButtonStyle()
                .tint(.blue)
                .controlSize(.small)
                .disabled(controller.isUpdatingApp)
            }

            if let err = controller.updateError, !err.isEmpty {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .adaptiveGlass(
            tint: Color.blue.opacity(0.18),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    @ViewBuilder
    private var helperSetupBanner: some View {
        let isInstall = controller.needsHelperInstall
        let accent: Color = isInstall ? .orange : .blue
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: isInstall ? "lock.shield.fill" : "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(isInstall ? "System helper required" : "Helper update available")
                        .font(.caption.weight(.semibold))
                    Text(isInstall
                        ? "Installs /usr/local/bin/clutchbar-ctl and a scoped sudoers rule."
                        : "Update /usr/local/bin/clutchbar-ctl to match this app version.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button {
                    controller.installHelper()
                } label: {
                    if controller.isInstallingHelper {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 48)
                    } else {
                        Text(isInstall ? "Install" : "Update")
                            .font(.caption2.weight(.semibold))
                    }
                }
                .adaptiveProminentButtonStyle()
                .tint(accent)
                .controlSize(.small)
                .disabled(controller.isInstallingHelper)
            }

            if let err = controller.helperInstallError, !err.isEmpty {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .adaptiveGlass(
            tint: accent.opacity(0.18),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    // MARK: - Game Mode Tab

    @ViewBuilder
    private var gameModeTab: some View {
        // Manual / Auto mode switch
        AdaptiveGlassContainer(spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    controller.autoEnabled = false
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "hand.tap.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Manual")
                            .font(.caption2.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(!controller.autoEnabled ? .primary : .secondary)
                .adaptiveGlass(
                    tint: !controller.autoEnabled ? .accentColor.opacity(0.28) : nil,
                    interactive: true,
                    in: Capsule()
                )

                Button {
                    controller.autoEnabled = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "bolt.badge.automatic")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Auto")
                            .font(.caption2.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(controller.autoEnabled ? .primary : .secondary)
                .adaptiveGlass(
                    tint: controller.autoEnabled ? .blue.opacity(0.32) : nil,
                    interactive: true,
                    in: Capsule()
                )
            }
        }

        // Games section (single-select in Manual, multi-select watch in Auto)
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader(
                title: gamesSectionTitle,
                isAdding: isAddingGame,
                isEditing: isEditingGames,
                addHelp: "Add game",
                onToggleAdd: {
                    addGameError = nil
                    isAddingGame.toggle()
                    if isAddingGame {
                        runningApps = controller.listRunningApplications()
                        NSApp.activate()
                    }
                },
                onToggleEdit: {
                    isEditingGames.toggle()
                    if !isEditingGames { editingIconGameId = nil }
                }
            )

            if isAddingGame {
                VStack(alignment: .leading, spacing: 7) {
                    runningAppPickerMenu { chosen in
                        newGameName = chosen.displayName
                        newGamePattern = chosen.processPattern
                        addGameError = nil
                    }

                    TextField("Game name (e.g. GTA V)", text: $newGameName)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                    TextField("Process (optional, e.g. GTA)", text: $newGamePattern)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)

                    Text("Icon")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)

                    IconPickerGrid(icons: gameIconChoices, selectedIcon: newGameIcon, tint: .blue) { chosen in
                        newGameIcon = chosen
                    }

                    if let addGameError {
                        Text(addGameError)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }

                    HStack(spacing: 8) {
                        Button("Add Game") {
                            if let err = controller.addGame(name: newGameName, pattern: newGamePattern, icon: newGameIcon) {
                                addGameError = err
                            } else {
                                newGameName = ""
                                newGamePattern = ""
                                newGameIcon = "gamecontroller.fill"
                                addGameError = nil
                                isAddingGame = false
                            }
                        }
                        .adaptiveProminentButtonStyle()
                        .tint(.blue)
                        .controlSize(.small)

                        Button("Cancel") {
                            addGameError = nil
                            isAddingGame = false
                        }
                        .adaptiveGlassButtonStyle()
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .adaptiveGlass(tint: .blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if isEditingGames && !controller.games.isEmpty {
                Text("Click an icon on the left to change it.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if controller.games.isEmpty {
                HStack {
                    Text("No games in list.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Restore Defaults") {
                        controller.restoreDefaultGames()
                    }
                    .adaptiveGlassButtonStyle()
                    .controlSize(.small)
                }
                .padding(10)
                .adaptiveGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if controller.games.count > 4 && editingIconGameId == nil {
                ScrollView {
                    gamesListContent
                }
                .frame(height: 148)
            } else {
                gamesListContent
            }
        }

        // Collapsible Background Apps (E-cores) section
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "cpu")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(controller.eCoresEnabled ? .blue : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Throttle background apps (E-cores)")
                        .font(.caption.weight(.semibold))
                    Text(controller.eCoresEnabled
                         ? (controller.selectedAppsCount > 0
                            ? "\(controller.selectedAppsCount) selected • Safari & Discord audio-safe"
                            : "Select apps below to throttle")
                         : "Off — enable to organize background apps")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $controller.eCoresEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            if controller.eCoresEnabled {
                Divider()
                    .opacity(0.22)

                sectionHeader(
                    title: appsSectionTitle,
                    isAdding: isAddingApp,
                    isEditing: isEditingApps,
                    addHelp: "Add background app",
                    onToggleAdd: {
                        addAppError = nil
                        isAddingApp.toggle()
                        if isAddingApp {
                            runningApps = controller.listRunningApplications()
                            NSApp.activate()
                        }
                    },
                    onToggleEdit: {
                        isEditingApps.toggle()
                        if !isEditingApps { editingIconAppId = nil }
                    }
                )

                if isAddingApp {
                    VStack(alignment: .leading, spacing: 7) {
                        runningAppPickerMenu { chosen in
                            newAppName = chosen.displayName
                            newAppPattern = chosen.processPattern
                            addAppError = nil
                        }

                        TextField("App name (e.g. Spotify)", text: $newAppName)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                        TextField("Process (optional, e.g. Spotify)", text: $newAppPattern)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)

                        Text("Icon")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)

                        IconPickerGrid(icons: appIconChoices, selectedIcon: newAppIcon, tint: .blue) { chosen in
                            newAppIcon = chosen
                        }

                        if let addAppError {
                            Text(addAppError)
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }

                        HStack(spacing: 8) {
                            Button("Add App") {
                                if let err = controller.addApp(name: newAppName, pattern: newAppPattern, icon: newAppIcon) {
                                    addAppError = err
                                } else {
                                    newAppName = ""
                                    newAppPattern = ""
                                    newAppIcon = "app.fill"
                                    addAppError = nil
                                    isAddingApp = false
                                }
                            }
                            .adaptiveProminentButtonStyle()
                            .tint(.blue)
                            .controlSize(.small)

                            Button("Cancel") {
                                addAppError = nil
                                isAddingApp = false
                            }
                            .adaptiveGlassButtonStyle()
                            .controlSize(.small)
                        }
                    }
                    .padding(8)
                    .adaptiveGlass(tint: .blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if isEditingApps && !controller.apps.isEmpty {
                    Text("Click an icon on the left to change it.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if controller.apps.isEmpty {
                    HStack {
                        Text("No apps in list.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Restore Defaults") {
                            controller.restoreDefaultApps()
                        }
                        .adaptiveGlassButtonStyle()
                        .controlSize(.mini)
                    }
                } else if controller.apps.count > 4 && editingIconAppId == nil {
                    ScrollView {
                        appsListContent
                    }
                    .frame(height: 145)
                } else {
                    appsListContent
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .adaptiveGlass(
            tint: controller.eCoresEnabled ? .blue.opacity(0.10) : nil,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )

        // Collapsible Background System Optimizations (individual toggles)
        VStack(alignment: .leading, spacing: 7) {
            Button {
                showOptimizations.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(controller.optimizations.enabledCount > 0 ? .blue : .secondary)
                    Text("Background optimizations")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("\(controller.optimizations.enabledCount)/5")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                    Image(systemName: showOptimizations ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showOptimizations {
                Divider()
                    .opacity(0.22)

                VStack(spacing: 6) {
                    optimizationRow(
                        icon: "wifi.slash",
                        title: "Disable AWDL (awdl0)",
                        subtitle: "Eliminates AirDrop / Wi-Fi ping spikes",
                        isOn: $controller.optimizations.disableAwdl
                    )
                    optimizationRow(
                        icon: "photo.fill",
                        title: "Freeze Photos",
                        subtitle: "Pauses photo & media analysis daemons",
                        isOn: $controller.optimizations.freezePhotos
                    )
                    optimizationRow(
                        icon: "icloud.slash.fill",
                        title: "Freeze iCloud",
                        subtitle: "Pauses cloudd & bird background sync",
                        isOn: $controller.optimizations.freezeICloud
                    )
                    optimizationRow(
                        icon: "magnifyingglass",
                        title: "Throttle Spotlight",
                        subtitle: "Moves mds_stores indexing to E-cores",
                        isOn: $controller.optimizations.throttleSpotlight
                    )
                    optimizationRow(
                        icon: "clock.arrow.circlepath",
                        title: "Stop Time Machine",
                        subtitle: "Cancels active background backups",
                        isOn: $controller.optimizations.stopTimeMachine
                    )
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous))

        // Live telemetry (visible only when Game Mode is active)
        if controller.isActive {
            let activeOpts = controller.activeOptSet
            let photos = activeOpts.contains("photos")
                ? daemonFreezeStatus(
                    frozen: controller.telemetry.photosFrozen,
                    active: controller.telemetry.photosActive
                )
                : ("off", Color.secondary)
            let icloud = activeOpts.contains("icloud")
                ? daemonFreezeStatus(
                    frozen: controller.telemetry.icloudFrozen,
                    active: controller.telemetry.icloudActive
                )
                : ("off", Color.secondary)
            let backupStatus: (text: String, color: Color) = activeOpts.contains("tm")
                ? (controller.telemetry.backupActive ? ("active", .orange) : ("paused", .green))
                : ("off", .secondary)
            let awdlStatus: (text: String, color: Color) = activeOpts.contains("awdl")
                ? (controller.telemetry.awdlDown ? ("down", .green) : ("active", .orange))
                : ("off", .secondary)
            let spotlightStatus: (text: String, color: Color) = activeOpts.contains("spotlight")
                ? (controller.telemetry.spotlightThrottled ? ("E-cores", .blue) : ("normal", .secondary))
                : ("off", .secondary)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(controller.telemetry.gameDetected ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(controller.telemetry.gameDetected
                             ? "Game: \(controller.telemetry.gameProcessCount) proc."
                             : "Game: not running")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                    }

                    Spacer()

                    HStack(spacing: 5) {
                        Image(systemName: "cpu")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(controller.telemetry.eCoresCount > 0 ? Color.blue : Color.secondary)
                        Text("E-cores: \(controller.telemetry.eCoresCount) proc.")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                    }
                }

                Divider()
                    .opacity(0.22)

                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                    alignment: .leading,
                    spacing: 4
                ) {
                    telemetryRow(
                        icon: "photo.fill",
                        label: "Photos",
                        status: photos.text,
                        color: photos.color
                    )
                    telemetryRow(
                        icon: "icloud.slash.fill",
                        label: "iCloud",
                        status: icloud.text,
                        color: icloud.color
                    )
                    telemetryRow(
                        icon: "clock.arrow.circlepath",
                        label: "Backup",
                        status: backupStatus.text,
                        color: backupStatus.color
                    )
                    telemetryRow(
                        icon: "wifi.slash",
                        label: "AWDL0",
                        status: awdlStatus.text,
                        color: awdlStatus.color
                    )
                }

                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(spotlightStatus.color)
                    Text("Spotlight (indexing):")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(spotlightStatus.text)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(spotlightStatus.color)
                }

                if controller.isAnyInputGuardEnabled {
                    HStack(spacing: 5) {
                        Image(systemName: "keyboard")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(controller.inputGuardTapActive ? Color.green : Color.orange)
                        Text("Input guard:")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(controller.inputGuardTapActive ? "active" : "needs Accessibility")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(controller.inputGuardTapActive ? Color.green : Color.orange)
                        if !controller.inputGuardTapActive {
                            Spacer()
                            Button("Grant") {
                                controller.requestAccessibilityPermission()
                            }
                            .adaptiveGlassButtonStyle()
                            .controlSize(.mini)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .adaptiveGlass(in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }

        // Action buttons
        VStack(spacing: 8) {
            if controller.selectionDiffersFromActive {
                Button {
                    controller.start(
                        mainPattern: controller.effectiveMainPatternForApply,
                        secPattern: controller.resolvedAppPattern,
                        optsPattern: controller.resolvedOptsPattern,
                        fromAuto: controller.startedByAuto
                    )
                } label: {
                    HStack {
                        Image(systemName: "arrow.triangle.2.circlepath")
                        Text("Apply Changes")
                            .fontWeight(.semibold)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                }
                .adaptiveProminentButtonStyle()
                .tint(.blue)
                .disabled(controller.isBusy || controller.effectiveMainPatternForApply.isEmpty)
            }

            if controller.isActive {
                Button {
                    controller.stop()
                } label: {
                    HStack {
                        if controller.isBusy {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "stop.fill")
                        }
                        Text("Disable Game Mode")
                            .fontWeight(.semibold)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .adaptiveProminentButtonStyle()
                .tint(.red)
                .disabled(controller.isBusy)
            } else if !controller.autoEnabled {
                Button {
                    controller.start(
                        mainPattern: controller.resolvedGamePattern,
                        secPattern: controller.resolvedAppPattern,
                        optsPattern: controller.resolvedOptsPattern
                    )
                } label: {
                    HStack {
                        if controller.isBusy {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text(startButtonTitle)
                            .fontWeight(.semibold)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .adaptiveProminentButtonStyle()
                .tint(Color(red: 0.14, green: 0.62, blue: 0.28))
                .disabled(controller.isBusy || controller.resolvedGamePattern.isEmpty)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.badge.automatic")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.blue)
                    Text(controller.activeWatchTargets.isEmpty
                         ? "Select at least 1 game above to watch"
                         : "Watching \(controller.activeWatchTargets.count) \(controller.activeWatchTargets.count == 1 ? "game" : "games") — starts automatically")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .adaptiveGlass(tint: .blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private var gamesListContent: some View {
        AdaptiveGlassContainer(spacing: 5) {
            VStack(spacing: 5) {
                ForEach(controller.games) { game in
                    let isActiveRow = controller.autoEnabled
                        ? controller.autoWatchGames.contains(game.id)
                        : (controller.selectedGameId == game.id)
                    let isPickingIcon = isEditingGames && editingIconGameId == game.id

                    VStack(spacing: 6) {
                        HStack(spacing: 8) {
                            if isEditingGames {
                                Button {
                                    editingIconGameId = isPickingIcon ? nil : game.id
                                } label: {
                                    Image(systemName: game.icon)
                                        .font(.system(size: 12, weight: .semibold))
                                        .frame(width: 24, height: 22)
                                        .foregroundStyle(isPickingIcon ? .blue : .primary)
                                        .adaptiveGlass(
                                            tint: isPickingIcon ? .blue.opacity(0.28) : nil,
                                            interactive: true,
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                }
                                .buttonStyle(.plain)
                                .help("Change icon")
                            } else {
                                Image(systemName: game.icon)
                                    .font(.system(size: 12, weight: .semibold))
                                    .frame(width: 16)
                                    .foregroundStyle(isActiveRow ? .primary : .secondary)
                            }

                            Button {
                                if controller.autoEnabled {
                                    controller.toggleAutoWatch(game.id)
                                } else {
                                    controller.selectedGameId = game.id
                                }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(game.name)
                                            .font(.caption.weight(isActiveRow ? .semibold : .medium))
                                            .foregroundStyle(isActiveRow ? .primary : .secondary)
                                            .lineLimit(1)
                                        if isEditingGames {
                                            Text(game.ctlPattern)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    if !isEditingGames {
                                        if controller.autoEnabled {
                                            Image(systemName: isActiveRow ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(isActiveRow ? Color.blue : Color.secondary.opacity(0.45))
                                        } else if isActiveRow {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(.primary)
                                        }
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if isEditingGames {
                                Button {
                                    if editingIconGameId == game.id { editingIconGameId = nil }
                                    controller.removeGame(id: game.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.red)
                                        .padding(4)
                                }
                                .buttonStyle(.plain)
                                .help("Remove game")
                            }
                        }

                        if isPickingIcon {
                            IconPickerGrid(icons: gameIconChoices, selectedIcon: game.icon, tint: .blue) { chosen in
                                controller.updateGameIcon(id: game.id, icon: chosen)
                                editingIconGameId = nil
                            }
                            .padding(.top, 2)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .adaptiveGlass(
                        tint: isActiveRow
                            ? (controller.autoEnabled ? Color.blue.opacity(0.24) : Color.accentColor.opacity(0.30))
                            : nil,
                        interactive: true,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var appsListContent: some View {
        AdaptiveGlassContainer(spacing: 5) {
            VStack(spacing: 5) {
                ForEach(controller.apps) { app in
                    let isSelected = controller.selectedAppIds.contains(app.id)
                    let isPickingIcon = isEditingApps && editingIconAppId == app.id

                    VStack(spacing: 6) {
                        HStack(spacing: 8) {
                            if isEditingApps {
                                Button {
                                    editingIconAppId = isPickingIcon ? nil : app.id
                                } label: {
                                    Image(systemName: app.icon)
                                        .font(.system(size: 12, weight: .semibold))
                                        .frame(width: 24, height: 22)
                                        .foregroundStyle(isPickingIcon ? .blue : .primary)
                                        .adaptiveGlass(
                                            tint: isPickingIcon ? .blue.opacity(0.28) : nil,
                                            interactive: true,
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                }
                                .buttonStyle(.plain)
                                .help("Change icon")
                            } else {
                                Image(systemName: app.icon)
                                    .font(.system(size: 12, weight: .semibold))
                                    .frame(width: 16)
                                    .foregroundStyle(isSelected ? .primary : .secondary)
                            }

                            Button {
                                controller.toggleAppSelection(app)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(app.name)
                                            .font(.caption.weight(isSelected ? .semibold : .medium))
                                            .foregroundStyle(isSelected ? .primary : .secondary)
                                            .lineLimit(1)
                                        if isEditingApps {
                                            Text(app.ctlPattern)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    if !isEditingApps {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(isSelected ? .primary : .tertiary)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if isEditingApps {
                                Button {
                                    if editingIconAppId == app.id { editingIconAppId = nil }
                                    controller.removeApp(id: app.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.red)
                                        .padding(4)
                                }
                                .buttonStyle(.plain)
                                .help("Remove app")
                            }
                        }

                        if isPickingIcon {
                            IconPickerGrid(icons: appIconChoices, selectedIcon: app.icon, tint: .blue) { chosen in
                                controller.updateAppIcon(id: app.id, icon: chosen)
                                editingIconAppId = nil
                            }
                            .padding(.top, 2)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .adaptiveGlass(
                        tint: isSelected ? .accentColor.opacity(0.30) : nil,
                        interactive: true,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
            }
        }
    }

    // MARK: - Input Tab (Shift + Scroll & Shortcut Blocker)

    @ViewBuilder
    private var inputTab: some View {
        // Accessibility warning when any input guard feature is enabled without permission
        if controller.isAnyInputGuardEnabled && (!controller.accessibilityGranted || controller.needsAccessibilityPermission) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("Requires System Settings → Accessibility")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Grant") {
                    controller.requestAccessibilityPermission()
                }
                .adaptiveGlassButtonStyle()
                .controlSize(.mini)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .adaptiveGlass(tint: .orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }

        // Fix Shift + Scroll (active only during Game Mode)
        HStack(spacing: 10) {
            Image(systemName: "computermouse.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(controller.shiftScrollFixEnabled ? .green : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Fix Shift + Scroll")
                    .font(.caption.weight(.semibold))
                Text("Keep vertical mouse wheel while holding Shift")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: $controller.shiftScrollFixEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .adaptiveGlass(
            tint: controller.shiftScrollFixEnabled ? .green.opacity(0.12) : nil,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )

        // Block Shortcuts master toggle
        HStack(spacing: 10) {
            Image(systemName: "keyboard.badge.ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(controller.shortcutBlockerEnabled ? .blue : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Block macOS Shortcuts")
                    .font(.caption.weight(.semibold))
                Text("Active only while Game Mode is ON")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: $controller.shortcutBlockerEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .adaptiveGlass(
            tint: controller.shortcutBlockerEnabled ? .blue.opacity(0.12) : nil,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )

        // Shortcut list + custom recorder
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader(
                title: shortcutsSectionTitle,
                isAdding: isAddingShortcut,
                isEditing: isEditingShortcuts,
                addHelp: "Add custom shortcut",
                onToggleAdd: {
                    addShortcutError = nil
                    if isAddingShortcut {
                        stopKeyCapture()
                        isAddingShortcut = false
                    } else {
                        newShortcutName = ""
                        recordedKeyCode = nil
                        recordedModifiers = []
                        isAddingShortcut = true
                        NSApp.activate()
                    }
                },
                onToggleEdit: {
                    isEditingShortcuts.toggle()
                }
            )

            if isAddingShortcut {
                VStack(alignment: .leading, spacing: 7) {
                    TextField("Label (optional, e.g. Close Window)", text: $newShortcutName)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)

                    HStack(spacing: 8) {
                        Button {
                            if isCapturingKey {
                                stopKeyCapture()
                            } else {
                                startKeyCapture()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: isCapturingKey ? "record.circle" : "keyboard")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(isCapturingKey ? .red : .primary)
                                if isCapturingKey {
                                    Text("Press shortcut… (Esc to cancel)")
                                        .font(.caption2.weight(.semibold))
                                } else if let badge = recordedPreviewBadge {
                                    Text(badge)
                                        .font(.caption.monospaced().weight(.semibold))
                                } else {
                                    Text("Click to record shortcut")
                                        .font(.caption2.weight(.medium))
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .adaptiveGlass(
                            tint: isCapturingKey ? .red.opacity(0.22) : .blue.opacity(0.16),
                            interactive: true,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                    }

                    // Manual modifier pills + key picker (lets you pick global hotkeys like ⌥Space even without recording)
                    HStack(spacing: 4) {
                        ForEach(
                            [
                                ("⌃", ShortcutModifiers.control),
                                ("⌥", ShortcutModifiers.option),
                                ("⇧", ShortcutModifiers.shift),
                                ("⌘", ShortcutModifiers.command),
                                ("Fn", ShortcutModifiers.fn)
                            ],
                            id: \.0
                        ) { label, mod in
                            let active = recordedModifiers.contains(mod)
                            Button {
                                toggleRecordedModifier(mod)
                            } label: {
                                Text(label)
                                    .font(.caption2.weight(.semibold))
                                    .frame(minWidth: 24, minHeight: 22)
                                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(active ? .primary : .secondary)
                            .adaptiveGlass(
                                tint: active ? .blue.opacity(0.32) : nil,
                                interactive: true,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                        }

                        Spacer(minLength: 4)

                        Picker("", selection: Binding<UInt16>(
                            get: { recordedKeyCode ?? 49 },
                            set: { newCode in
                                stopKeyCapture()
                                recordedKeyCode = newCode
                                addShortcutError = nil
                            }
                        )) {
                            ForEach(selectableShortcutKeyCodes, id: \.self) { code in
                                Text(displayKeyName(for: code)).tag(code)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 82)
                    }

                    if let addShortcutError {
                        Text(addShortcutError)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }

                    HStack(spacing: 8) {
                        Button("Add Shortcut") {
                            guard let code = recordedKeyCode else {
                                addShortcutError = "Record a key combination first."
                                return
                            }
                            if let err = controller.addCustomShortcut(
                                name: newShortcutName,
                                keyCode: code,
                                modifiers: recordedModifiers
                            ) {
                                addShortcutError = err
                            } else {
                                stopKeyCapture()
                                newShortcutName = ""
                                recordedKeyCode = nil
                                recordedModifiers = []
                                addShortcutError = nil
                                isAddingShortcut = false
                            }
                        }
                        .adaptiveProminentButtonStyle()
                        .tint(.blue)
                        .controlSize(.small)
                        .disabled(recordedKeyCode == nil)

                        Button("Cancel") {
                            stopKeyCapture()
                            addShortcutError = nil
                            isAddingShortcut = false
                        }
                        .adaptiveGlassButtonStyle()
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .adaptiveGlass(tint: .blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if isEditingShortcuts {
                HStack {
                    Text("Custom shortcuts can be deleted.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset Defaults") {
                        controller.restoreDefaultShortcuts()
                    }
                    .adaptiveGlassButtonStyle()
                    .controlSize(.mini)
                }
            }

            ScrollView {
                shortcutsListContent
            }
            .frame(height: 205)
        }
    }

    @ViewBuilder
    private var shortcutsListContent: some View {
        AdaptiveGlassContainer(spacing: 5) {
            VStack(spacing: 5) {
                ForEach(controller.blockedShortcuts) { item in
                    let isOn = item.isEnabled && controller.shortcutBlockerEnabled
                    HStack(spacing: 8) {
                        Button {
                            controller.toggleShortcut(id: item.id)
                        } label: {
                            HStack(spacing: 6) {
                                Text(item.name)
                                    .font(.caption.weight(item.isEnabled ? .semibold : .medium))
                                    .foregroundStyle(isOn ? .primary : .secondary)
                                    .lineLimit(1)
                                Spacer()
                                Text(item.shortcutBadge)
                                    .font(.caption2.monospaced().weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                                if !isEditingShortcuts {
                                    Image(systemName: item.isEnabled ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(isOn ? Color.blue : Color.secondary.opacity(0.45))
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if isEditingShortcuts && !item.isPreset {
                            Button {
                                controller.removeShortcut(id: item.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.red)
                                    .padding(4)
                            }
                            .buttonStyle(.plain)
                            .help("Remove shortcut")
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .adaptiveGlass(
                        tint: isOn ? .blue.opacity(0.20) : nil,
                        interactive: true,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
            }
        }
    }

    // MARK: - Power Tab (Lid & Keep Awake)

    @ViewBuilder
    private var powerTab: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(controller.hasLid ? "Lid close behavior" : "Sleep behavior")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            AdaptiveGlassContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(controller.availableLidModes) { mode in
                        Button {
                            controller.setLidMode(mode)
                        } label: {
                            VStack(spacing: 5) {
                                Image(systemName: mode.icon(hasLid: controller.hasLid))
                                    .font(.system(size: 14, weight: .semibold))
                                Text(mode.title)
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .padding(.horizontal, 4)
                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(controller.lidMode == mode ? .primary : .secondary)
                        .adaptiveGlass(
                            tint: controller.lidMode == mode ? mode.tintColor.opacity(0.35) : nil,
                            interactive: true,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .disabled(controller.lidBusy)
                    }
                }
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            switch controller.lidMode {
            case .sleepOnLid:
                Label("Sleeps Mac and display on lid close", systemImage: "moon.zzz.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.indigo)
                Text("Works even with an external display and power adapter connected.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

            case .awake:
                HStack {
                    Label("Keep Awake Mode", systemImage: "cup.and.saucer.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                    Spacer()
                    if controller.awakeEndDate != nil && controller.awakeRemainingSeconds > 0 {
                        Text(formatRemaining(controller.awakeRemainingSeconds))
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(.orange)
                    }
                }
                Text(controller.keepDisplayAwake
                     ? (controller.hasLid
                        ? "Prevents idle and lid-close sleep and keeps displays on."
                        : "Prevents idle sleep and keeps displays on.")
                     : (controller.hasLid
                        ? "Prevents idle and lid-close sleep. Displays can still turn off."
                        : "Prevents idle sleep. Displays can still turn off."))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

            case .systemDefault:
                Label("System Settings", systemImage: controller.hasLid ? "laptopcomputer" : "desktopcomputer")
                    .font(.caption.weight(.semibold))
            }

            if controller.hasBattery {
                Divider()
                    .opacity(0.25)

                HStack {
                    Label("Power", systemImage: controller.powerInfo.isOnAC ? "powerplug.fill" : "battery.75")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(controller.powerStatusText)
                        .font(.caption2.weight(.semibold))
                }
            }
        }
        .padding(12)
        .adaptiveGlass(
            tint: controller.lidMode == .awake
                ? .orange.opacity(0.14)
                : (controller.lidMode == .sleepOnLid ? .indigo.opacity(0.10) : nil),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )

        if controller.lidMode == .awake {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Timer (reverts to \(controller.baseLidModeTitle))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(formatTimerStop(controller.selectedTimerSeconds))
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(.orange)
                }

                Slider(
                    value: Binding<Double>(
                        get: { Double(awakeTimerIndex(for: controller.selectedTimerSeconds)) },
                        set: { newVal in
                            let idx = min(max(Int(newVal.rounded()), 0), awakeTimerStops.count - 1)
                            controller.selectAwakeTimerSeconds(awakeTimerStops[idx])
                        }
                    ),
                    in: 0...Double(awakeTimerStops.count - 1),
                    step: 1
                )
                .tint(.orange)
                .controlSize(.small)

                HStack {
                    Text("15m")
                    Spacer()
                    Text("4h")
                    Spacer()
                    Text("Unlimited")
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    if controller.selectedTimerSeconds > 0 {
                        let isRestart = controller.isAwakeTimerRunning
                        Button {
                            controller.startAwakeTimer()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isRestart ? "arrow.clockwise" : "timer")
                                    .font(.system(size: 11, weight: .semibold))
                                Text(isRestart
                                     ? "Restart (\(formatTimerStop(controller.selectedTimerSeconds)))"
                                     : "Start Timer (\(formatTimerStop(controller.selectedTimerSeconds)))")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 3)
                        }
                        .adaptiveProminentButtonStyle()
                        .tint(.orange)
                        .controlSize(.small)
                    } else if !controller.isAwakeTimerRunning {
                        Text("Stays awake until turned off manually")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if controller.isAwakeTimerRunning {
                        Button("Cancel") {
                            controller.cancelAwakeTimer()
                        }
                        .adaptiveGlassButtonStyle()
                        .controlSize(.small)
                    }
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .adaptiveGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 10) {
                Image(systemName: "display")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(controller.keepDisplayAwake ? .orange : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Keep displays awake")
                        .font(.caption.weight(.semibold))
                    Text("Prevents screens from turning off until timer ends")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $controller.keepDisplayAwake)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .adaptiveGlass(
                tint: controller.keepDisplayAwake ? .orange.opacity(0.12) : nil,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )

            Button {
                controller.sleepDisplaysNow()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "moon.stars")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("Turn Off Displays")
                        .font(.caption.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .adaptiveGlass(interactive: true, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if controller.hasBattery {
                HStack(spacing: 10) {
                    Image(systemName: "battery.25")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(controller.batteryGuardEnabled ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Battery guard (≤ \(batteryCutoffPercent)%)")
                            .font(.caption.weight(.semibold))
                        Text("Disables Keep Awake on low battery")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $controller.batteryGuardEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .adaptiveGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }

        if let note = controller.powerNote, !note.isEmpty {
            Text(note)
                .font(.caption2)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
