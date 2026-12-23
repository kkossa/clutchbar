import SwiftUI
import AppKit
import Observation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let controller = GameModeController()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var lastIconName = ""
    private var lastIconBlue = false
    private var globalClickMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        self.statusItem = item

        let hosting = NSHostingController(rootView: GameModePopoverView(controller: controller))
        hosting.sizingOptions = [.preferredContentSize]

        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        controller.onRequestClosePopover = { [weak self] in
            self?.closePopover()
        }

        let wsCenter = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.willSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification
        ] {
            wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.closePopover()
                }
            }
        }

        observeIcon()
    }

    func applicationWillTerminate(_ notification: Notification) {
        removeGlobalMonitor()
        controller.cleanupBeforeQuit()
    }

    private func observeIcon() {
        let (iconName, hasUpdate) = withObservationTracking {
            (controller.menuBarIconName, controller.hasUpdateAvailable)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeIcon()
            }
        }
        updateStatusIcon(iconName, highlightBlue: hasUpdate)
    }

    private func updateStatusIcon(_ name: String, highlightBlue: Bool) {
        guard name != lastIconName || highlightBlue != lastIconBlue else { return }
        lastIconName = name
        lastIconBlue = highlightBlue
        if let button = statusItem?.button {
            if highlightBlue {
                let config = NSImage.SymbolConfiguration(paletteColors: [.systemBlue])
                let image = NSImage(systemSymbolName: name, accessibilityDescription: "ClutchBar — Update available")?
                    .withSymbolConfiguration(config)
                image?.isTemplate = false
                button.image = image
                button.toolTip = "ClutchBar — Update available"
            } else {
                let image = NSImage(systemSymbolName: name, accessibilityDescription: "ClutchBar")
                image?.isTemplate = true
                button.image = image
                button.toolTip = nil
            }
        }
    }

    private func closePopover() {
        removeGlobalMonitor()
        if popover.isShown {
            popover.performClose(nil)
            if popover.isShown {
                popover.close()
            }
        }
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            closePopover()
        } else {
            controller.setPopoverVisible(true)
            NSApp.activate()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
            installGlobalMonitor()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        controller.setPopoverVisible(false)
        removeGlobalMonitor()
    }

    private func installGlobalMonitor() {
        removeGlobalMonitor()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.popover.performClose(nil)
            }
        }
    }

    private func removeGlobalMonitor() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
    }
}

@main
struct ClutchBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
