import SwiftUI
import AppKit
import Foundation
import CoreGraphics

enum MenuTab: String, CaseIterable, Identifiable {
    case gameMode
    case input
    case power

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gameMode: return "Game Mode"
        case .input: return "Input"
        case .power: return "Power"
        }
    }

    var icon: String {
        switch self {
        case .gameMode: return "gamecontroller.fill"
        case .input: return "keyboard"
        case .power: return "power"
        }
    }
}

enum LidMode: String, CaseIterable, Identifiable {
    case sleepOnLid
    case awake
    case systemDefault

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sleepOnLid: return "Sleep"
        case .awake: return "Keep Awake"
        case .systemDefault: return "Default"
        }
    }

    func icon(hasLid: Bool) -> String {
        switch self {
        case .sleepOnLid: return "moon.zzz.fill"
        case .awake: return "cup.and.saucer.fill"
        case .systemDefault: return hasLid ? "laptopcomputer" : "desktopcomputer"
        }
    }

    var tintColor: Color {
        switch self {
        case .sleepOnLid: return .indigo
        case .awake: return .orange
        case .systemDefault: return .accentColor
        }
    }
}

/// Discrete Keep Awake timer stops (seconds): 15m through 8h, with Unlimited (0) at the far right.
let awakeTimerStops: [Int] = [
    900,    // 15m
    1800,   // 30m
    2700,   // 45m
    3600,   // 1h
    5400,   // 1h 30m
    7200,   // 2h
    9000,   // 2h 30m
    10800,  // 3h
    12600,  // 3h 30m
    14400,  // 4h
    16200,  // 4h 30m
    18000,  // 5h
    21600,  // 6h
    25200,  // 7h
    28800,  // 8h
    0       // Unlimited
]

func formatTimerStop(_ seconds: Int) -> String {
    guard seconds > 0 else { return "Unlimited" }
    let h = seconds / 3600
    let m = (seconds % 3600) / 60
    if h > 0 && m > 0 { return "\(h)h \(m)m" }
    if h > 0 { return "\(h)h" }
    return "\(m)m"
}

func awakeTimerIndex(for seconds: Int) -> Int {
    if let exact = awakeTimerStops.firstIndex(of: seconds) {
        return exact
    }
    return awakeTimerStops.count - 1
}

struct ShortcutModifiers: OptionSet, Codable, Hashable, Sendable {
    let rawValue: UInt

    static let command = ShortcutModifiers(rawValue: 1 << 0)
    static let control = ShortcutModifiers(rawValue: 1 << 1)
    static let option  = ShortcutModifiers(rawValue: 1 << 2)
    static let shift   = ShortcutModifiers(rawValue: 1 << 3)
    static let fn      = ShortcutModifiers(rawValue: 1 << 4)

    var hasPrimaryModifier: Bool {
        contains(.command) || contains(.control) || contains(.option) || contains(.fn)
    }

    var displayPrefix: String {
        var parts: [String] = []
        if contains(.fn) { parts.append("Fn") }
        if contains(.control) { parts.append("⌃") }
        if contains(.option) { parts.append("⌥") }
        if contains(.shift) { parts.append("⇧") }
        if contains(.command) { parts.append("⌘") }
        return parts.joined()
    }

    func matches(_ cgFlags: CGEventFlags) -> Bool {
        if cgFlags.contains(.maskCommand) != contains(.command) { return false }
        if cgFlags.contains(.maskControl) != contains(.control) { return false }
        if cgFlags.contains(.maskAlternate) != contains(.option) { return false }
        if cgFlags.contains(.maskShift) != contains(.shift) { return false }
        // Only require .maskSecondaryFn when the rule explicitly uses Fn,
        // because macOS sets .maskSecondaryFn automatically on arrow & function keys.
        if contains(.fn) && !cgFlags.contains(.maskSecondaryFn) { return false }
        return true
    }

    static func from(eventFlags: NSEvent.ModifierFlags, keyCode: UInt16? = nil) -> ShortcutModifiers {
        var mods: ShortcutModifiers = []
        if eventFlags.contains(.command) { mods.insert(.command) }
        if eventFlags.contains(.control) { mods.insert(.control) }
        if eventFlags.contains(.option) { mods.insert(.option) }
        if eventFlags.contains(.shift) { mods.insert(.shift) }
        if eventFlags.contains(.function), !(keyCode.map(isImplicitFnKey) ?? false) {
            mods.insert(.fn)
        }
        return mods
    }

    static func from(cgFlags: CGEventFlags, keyCode: UInt16? = nil) -> ShortcutModifiers {
        var mods: ShortcutModifiers = []
        if cgFlags.contains(.maskCommand) { mods.insert(.command) }
        if cgFlags.contains(.maskControl) { mods.insert(.control) }
        if cgFlags.contains(.maskAlternate) { mods.insert(.option) }
        if cgFlags.contains(.maskShift) { mods.insert(.shift) }
        if cgFlags.contains(.maskSecondaryFn), !(keyCode.map(isImplicitFnKey) ?? false) {
            mods.insert(.fn)
        }
        return mods
    }
}

/// Keys for which macOS automatically sets `.maskSecondaryFn` / `.function` even when Fn is not held.
func isImplicitFnKey(_ keyCode: UInt16) -> Bool {
    switch keyCode {
    case 96, 97, 98, 99, 100, 101, 103, 109, 111, 118, 120, 122, // F1-F12
         115, 116, 117, 119, 121,                                // Home/PgUp/FwdDel/End/PgDn
         123, 124, 125, 126:                                     // Arrow keys
        return true
    default:
        return false
    }
}

let selectableShortcutKeyCodes: [UInt16] = [
    49, 48, 36, 51, 50, // Space, Tab, Return, Delete, `
    0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6, // A-Z
    18, 19, 20, 21, 23, 22, 26, 28, 25, 29, // 1-0
    122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, // F1-F12
    126, 125, 123, 124 // Arrows
]

enum ShortcutPresetKind: String, Codable, Hashable, Sendable {
    case spotlight
    case inputSource
    case emoji
    case hideAndMinimize
    case missionControl
    case fnSystem
    case screenshots
}

struct BlockedShortcut: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var name: String
    var keyCode: UInt16
    var modifiers: ShortcutModifiers
    var isEnabled: Bool
    var isPreset: Bool
    var presetKind: ShortcutPresetKind?

    var shortcutBadge: String {
        if let kind = presetKind {
            switch kind {
            case .spotlight: return "⌘ Space"
            case .inputSource: return "⌃ Space"
            case .emoji: return "⌃⌘ Space · Fn E"
            case .hideAndMinimize: return "⌘ H · ⌘ M"
            case .missionControl: return "⌃ ↑↓←→"
            case .fnSystem: return "Fn + keys"
            case .screenshots: return "⇧⌘ 3/4/5"
            }
        }
        let key = displayKeyName(for: keyCode)
        let prefix = modifiers.displayPrefix
        if prefix.isEmpty { return key }
        let sep = (prefix == "Fn" || key.count > 1) ? " " : ""
        return "\(prefix)\(sep)\(key)"
    }

    func matches(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        if let kind = presetKind {
            switch kind {
            case .spotlight:
                return keyCode == 49 && ShortcutModifiers.command.matches(flags)
            case .inputSource:
                return keyCode == 49 && ShortcutModifiers.control.matches(flags)
            case .emoji:
                return (keyCode == 49 && ShortcutModifiers([.control, .command]).matches(flags))
                    || (keyCode == 14 && ShortcutModifiers.fn.matches(flags))
            case .hideAndMinimize:
                return (keyCode == 4 || keyCode == 46) && ShortcutModifiers.command.matches(flags)
            case .missionControl:
                return (keyCode == 123 || keyCode == 124 || keyCode == 125 || keyCode == 126)
                    && ShortcutModifiers.control.matches(flags)
            case .fnSystem:
                // Fn + E (Emoji), F (Fullscreen), H (Desktop), Q (Quick Note),
                // C (Control Center), N (Notifications), D (Dictation), A (Dock)
                let fnKeys: Set<UInt16> = [14, 3, 4, 12, 8, 45, 2, 0]
                return fnKeys.contains(keyCode) && ShortcutModifiers.fn.matches(flags)
            case .screenshots:
                return (keyCode == 20 || keyCode == 21 || keyCode == 23)
                    && ShortcutModifiers([.shift, .command]).matches(flags)
            }
        }
        return self.keyCode == keyCode && self.modifiers.matches(flags)
    }
}

let defaultBlockedShortcuts: [BlockedShortcut] = [
    BlockedShortcut(
        id: "preset_spotlight",
        name: "Spotlight",
        keyCode: 49,
        modifiers: .command,
        isEnabled: true,
        isPreset: true,
        presetKind: .spotlight
    ),
    BlockedShortcut(
        id: "preset_input_source",
        name: "Switch Input",
        keyCode: 49,
        modifiers: .control,
        isEnabled: true,
        isPreset: true,
        presetKind: .inputSource
    ),
    BlockedShortcut(
        id: "preset_emoji",
        name: "Emoji & Symbols",
        keyCode: 49,
        modifiers: [.control, .command],
        isEnabled: true,
        isPreset: true,
        presetKind: .emoji
    ),
    BlockedShortcut(
        id: "preset_hide_minimize",
        name: "Hide & Minimize",
        keyCode: 4,
        modifiers: .command,
        isEnabled: true,
        isPreset: true,
        presetKind: .hideAndMinimize
    ),
    BlockedShortcut(
        id: "preset_mission_control",
        name: "Mission Control",
        keyCode: 126,
        modifiers: .control,
        isEnabled: true,
        isPreset: true,
        presetKind: .missionControl
    ),
    BlockedShortcut(
        id: "preset_fn_system",
        name: "Fn / Globe Shortcuts",
        keyCode: 63,
        modifiers: .fn,
        isEnabled: false,
        isPreset: true,
        presetKind: .fnSystem
    ),
    BlockedShortcut(
        id: "preset_screenshots",
        name: "Screenshots",
        keyCode: 21,
        modifiers: [.shift, .command],
        isEnabled: false,
        isPreset: true,
        presetKind: .screenshots
    )
]

func displayKeyName(for keyCode: UInt16) -> String {
    switch keyCode {
    case 0: return "A"
    case 1: return "S"
    case 2: return "D"
    case 3: return "F"
    case 4: return "H"
    case 5: return "G"
    case 6: return "Z"
    case 7: return "X"
    case 8: return "C"
    case 9: return "V"
    case 11: return "B"
    case 12: return "Q"
    case 13: return "W"
    case 14: return "E"
    case 15: return "R"
    case 16: return "Y"
    case 17: return "T"
    case 18: return "1"
    case 19: return "2"
    case 20: return "3"
    case 21: return "4"
    case 22: return "6"
    case 23: return "5"
    case 24: return "="
    case 25: return "9"
    case 26: return "7"
    case 27: return "-"
    case 28: return "8"
    case 29: return "0"
    case 30: return "]"
    case 31: return "O"
    case 32: return "U"
    case 33: return "["
    case 34: return "I"
    case 35: return "P"
    case 36: return "Return"
    case 37: return "L"
    case 38: return "J"
    case 39: return "'"
    case 40: return "K"
    case 41: return ";"
    case 42: return "\\"
    case 43: return ","
    case 44: return "/"
    case 45: return "N"
    case 46: return "M"
    case 47: return "."
    case 48: return "Tab"
    case 49: return "Space"
    case 50: return "`"
    case 51: return "Delete"
    case 53: return "Esc"
    case 63, 179: return "Fn"
    case 96: return "F5"
    case 97: return "F6"
    case 98: return "F7"
    case 99: return "F3"
    case 100: return "F8"
    case 101: return "F9"
    case 103: return "F11"
    case 109: return "F10"
    case 111: return "F12"
    case 115: return "Home"
    case 116: return "PgUp"
    case 117: return "FwdDel"
    case 118: return "F4"
    case 119: return "End"
    case 120: return "F2"
    case 121: return "PgDn"
    case 122: return "F1"
    case 123: return "←"
    case 124: return "→"
    case 125: return "↓"
    case 126: return "↑"
    default: return "Key \(keyCode)"
    }
}

struct GameEntry: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var name: String
    var ctlPattern: String
    var detectPattern: String?
    var icon: String

    var effectiveDetectPattern: String {
        if let dp = detectPattern, !dp.isEmpty { return dp }
        return ctlPattern
    }
}

struct AppEntry: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var name: String
    var ctlPattern: String
    var icon: String

    var isBuiltInNone: Bool {
        id == "NONE" || ctlPattern == "NONE"
    }
}

struct WatchTarget: Sendable, Hashable {
    let gameId: String
    let ctlPattern: String
    let detectPattern: String
}

struct RunningAppCandidate: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let processPattern: String
}

struct PowerInfo: Sendable, Equatable {
    let isOnAC: Bool
    let batteryPercent: Int?
}

struct BackgroundOptimizations: Codable, Equatable, Hashable, Sendable {
    var disableAwdl: Bool = true
    var freezePhotos: Bool = true
    var freezeICloud: Bool = true
    var throttleSpotlight: Bool = true
    var stopTimeMachine: Bool = true

    var enabledCount: Int {
        [disableAwdl, freezePhotos, freezeICloud, throttleSpotlight, stopTimeMachine]
            .filter { $0 }
            .count
    }

    var ctlTokens: Set<String> {
        var set = Set<String>()
        if disableAwdl { set.insert("awdl") }
        if freezePhotos { set.insert("photos") }
        if freezeICloud { set.insert("icloud") }
        if throttleSpotlight { set.insert("spotlight") }
        if stopTimeMachine { set.insert("tm") }
        return set
    }

    var ctlPattern: String {
        let ordered = ["awdl", "photos", "icloud", "spotlight", "tm"].filter { ctlTokens.contains($0) }
        return ordered.isEmpty ? "NONE" : ordered.joined(separator: ",")
    }
}

struct LiveTelemetry: Sendable, Equatable {
    var gameDetected: Bool = false
    var gameProcessCount: Int = 0
    var eCoresCount: Int = 0
    var photosFrozen: Int = 0
    var photosActive: Int = 0
    var icloudFrozen: Int = 0
    var icloudActive: Int = 0
    var backupActive: Bool = false
    var awdlDown: Bool = false
    var spotlightThrottled: Bool = false
}

let batteryCutoffPercent = 20

let gameIconChoices: [String] = [
    "scope", "gamecontroller.fill", "cube.fill", "bolt.car.fill",
    "flame.fill", "shield.fill", "crown.fill", "trophy.fill",
    "flag.checkered", "bolt.fill", "star.fill", "cpu"
]

let appIconChoices: [String] = [
    "headphones", "safari.fill", "globe", "music.note",
    "message.fill", "mic.fill", "video.fill", "terminal.fill",
    "play.rectangle.fill", "bubble.left.fill", "waveform", "app.fill"
]

let defaultGames: [GameEntry] = [
    GameEntry(id: "cs2", name: "CS2", ctlPattern: "cs2", detectPattern: #"\bcs2\b"#, icon: "scope"),
    GameEntry(id: "java", name: "Minecraft", ctlPattern: "java", detectPattern: #"java.*(minecraft|lwjgl|mojang|prismlauncher)"#, icon: "cube.fill"),
    GameEntry(id: "Cyberpunk", name: "Cyberpunk 2077", ctlPattern: "Cyberpunk", detectPattern: "Cyberpunk", icon: "bolt.car.fill"),
    GameEntry(id: "witcher3", name: "The Witcher 3", ctlPattern: "witcher3", detectPattern: "witcher3", icon: "flame.fill")
]

let defaultApps: [AppEntry] = [
    AppEntry(id: "SteamHelper", name: "Steam WebHelper", ctlPattern: "SteamHelper", icon: "macwindow"),
    AppEntry(id: "Discord", name: "Discord", ctlPattern: "Discord", icon: "headphones"),
    AppEntry(id: "Safari", name: "Safari", ctlPattern: "Safari", icon: "safari.fill"),
    AppEntry(id: "Music", name: "Apple Music", ctlPattern: "Music", icon: "music.note"),
    AppEntry(id: "Chrome", name: "Chrome", ctlPattern: "Chrome", icon: "globe")
]

func sanitizePattern(_ raw: String) -> String {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
    return String(raw.unicodeScalars.filter { allowed.contains($0) })
}

func sanitizeSecPatterns(_ raw: String) -> String {
    var seen = Set<String>()
    var cleaned: [String] = []
    for token in raw.split(separator: ",") {
        let item = sanitizePattern(String(token))
        guard !item.isEmpty, item.uppercased() != "NONE" else { continue }
        if seen.insert(item).inserted {
            cleaned.append(item)
        }
    }
    return cleaned.isEmpty ? "NONE" : cleaned.joined(separator: ",")
}

func normalizedSecSet(_ raw: String) -> Set<String> {
    let clean = sanitizeSecPatterns(raw)
    if clean == "NONE" { return [] }
    return Set(clean.split(separator: ",").map(String.init))
}

func normalizedOptSet(_ raw: String) -> Set<String> {
    let allowed: Set<String> = ["awdl", "photos", "icloud", "spotlight", "tm"]
    let clean = sanitizeSecPatterns(raw)
    if clean == "NONE" { return [] }
    return Set(clean.split(separator: ",").map { String($0).lowercased() }).intersection(allowed)
}

func formatRemaining(_ totalSeconds: Int) -> String {
    let s = max(0, totalSeconds)
    let h = s / 3600
    let m = (s % 3600) / 60
    let sec = s % 60
    if h > 0 {
        return String(format: "%dh %02dm", h, m)
    } else if m > 0 {
        return String(format: "%dm %02ds", m, sec)
    } else {
        return "\(sec)s"
    }
}
