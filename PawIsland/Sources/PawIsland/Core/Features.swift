import Foundation

enum AppID: String, Codable, CaseIterable {
    case home, nowPlaying, lyrics, timer, battery, upNext, shelf, clipboard, notes
    case terminal, aiUsage, colorPicker, keepAwake, mirror, downloads, devices, stats

    var title: String {
        switch self {
        case .home: return "Home"
        case .nowPlaying: return "Now Playing"
        case .lyrics: return "Lyrics"
        case .timer: return "Timer"
        case .battery: return "Battery"
        case .upNext: return "Up Next"
        case .shelf: return "Shelf"
        case .clipboard: return "Clipboard"
        case .notes: return "Notes"
        case .terminal: return "Terminal"
        case .aiUsage: return "AI Usage"
        case .colorPicker: return "Color Picker"
        case .keepAwake: return "Keep Awake"
        case .mirror: return "Mirror"
        case .downloads: return "Downloads"
        case .devices: return "Devices"
        case .stats: return "Stats"
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .nowPlaying: return "music.note"
        case .lyrics: return "quote.bubble"
        case .timer: return "timer"
        case .battery: return "battery.75percent"
        case .upNext: return "calendar"
        case .shelf: return "tray.full"
        case .clipboard: return "doc.on.clipboard"
        case .notes: return "note.text"
        case .terminal: return "terminal"
        case .aiUsage: return "gauge.with.dots.needle.50percent"
        case .colorPicker: return "eyedropper"
        case .keepAwake: return "cup.and.saucer"
        case .mirror: return "web.camera"
        case .downloads: return "arrow.down.circle"
        case .devices: return "headphones"
        case .stats: return "chart.xyaxis.line"
        }
    }
}

/// Signs (momentary / steady indicators) and live activities beside the notch.
enum SignID: String, Codable, CaseIterable {
    case volume, capsLock, micCamera, connectivity, screenRecording, focus
    case music, timer, charging, download, device, meeting

    static let signs: [SignID] = [.volume, .capsLock, .micCamera, .connectivity, .screenRecording, .focus]
    static let live: [SignID] = [.music, .timer, .charging, .download, .device, .meeting]

    /// Charging and device notices come first because they are brief.
    static let defaultLiveOrder: [SignID] = [.charging, .device, .download, .meeting, .timer, .music]

    /// A complete order from a stored one: live activities only, no repeats, missing ones in their default place.
    static func liveOrder(_ stored: [SignID]) -> [SignID] {
        var seen = Set<SignID>()
        var order = stored.filter { defaultLiveOrder.contains($0) && seen.insert($0).inserted }
        for (index, sign) in defaultLiveOrder.enumerated() where !seen.contains(sign) {
            order.insert(sign, at: min(index, order.count))
        }
        return order
    }

    var title: String {
        switch self {
        case .volume: return "Volume and brightness"
        case .capsLock: return "Caps Lock"
        case .micCamera: return "Microphone and camera"
        case .connectivity: return "Connectivity"
        case .screenRecording: return "Screen recording"
        case .focus: return "Focus"
        case .music: return "Music"
        case .timer: return "Timer"
        case .charging: return "Charging"
        case .download: return "Downloads"
        case .device: return "Device connected"
        case .meeting: return "Next meeting"
        }
    }

    /// The live activity that goes with an app (used by ready-made sets).
    var relatedApp: AppID? {
        switch self {
        case .music: return .nowPlaying
        case .timer: return .timer
        case .charging: return .battery
        case .download: return .downloads
        case .device: return .devices
        case .meeting: return .upNext
        default: return nil
        }
    }
}

enum SetID: String, Codable, CaseIterable {
    case everyday, developer, designer, student, minimal

    var title: String { rawValue.capitalized }

    var apps: Set<AppID> {
        switch self {
        case .everyday: return [.home, .nowPlaying, .lyrics, .timer, .battery, .upNext, .shelf, .downloads, .devices]
        case .developer: return [.home, .nowPlaying, .timer, .shelf, .clipboard, .notes, .terminal, .aiUsage, .colorPicker, .keepAwake, .downloads, .stats]
        case .designer: return [.home, .nowPlaying, .shelf, .clipboard, .notes, .colorPicker, .mirror]
        case .student: return [.home, .nowPlaying, .timer, .battery, .upNext, .notes, .keepAwake]
        case .minimal: return [.nowPlaying, .timer, .battery]
        }
    }

    var signs: Set<SignID> {
        switch self {
        case .everyday: return [.volume, .connectivity, .capsLock, .micCamera, .focus]
        case .developer: return [.volume, .screenRecording, .micCamera, .focus]
        case .designer, .student: return [.volume, .micCamera, .focus]
        case .minimal: return [.micCamera, .volume]
        }
    }

    /// Union of the picked sets, including the live activities that belong to their apps.
    static func resolve(_ sets: Set<SetID>) -> (apps: Set<AppID>, signs: Set<SignID>) {
        var apps = Set<AppID>(), signs = Set<SignID>()
        for s in sets { apps.formUnion(s.apps); signs.formUnion(s.signs) }
        for live in SignID.live { if let app = live.relatedApp, apps.contains(app) { signs.insert(live) } }
        return (apps, signs)
    }
}

enum ShowOn: String, Codable, CaseIterable {
    case builtIn, main, all
    var title: String {
        switch self {
        case .builtIn: return "Built-in display"
        case .main: return "Main display"
        case .all: return "All displays"
        }
    }
}

/// What the live island does when the app in front needs the room for its menus.
enum MenuSpace: String, Codable, CaseIterable {
    case hide, below
    var title: String {
        switch self {
        case .hide: return "Hide live activity"
        case .below: return "Show below the notch"
        }
    }
}

struct Prefs: Codable, Equatable {
    var apps: Set<AppID> = SetID.resolve([.everyday]).apps
    var signs: Set<SignID> = SetID.resolve([.everyday]).signs
    var sets: Set<SetID> = [.everyday]
    var chosen = false
    var hoverDelay = 0.15
    var showOn = ShowOn.builtIn
    var menuBarIcon = true
    var lyricsLine = false
    var lastTab = AppID.home
    var downloadsAllowed = false
    var bluetoothAllowed = false
    var mirrored = true
    var cameraID: String?
    /// Live activities from highest to lowest priority for the place beside the notch.
    var liveOrder = SignID.defaultLiveOrder
    var aiTools: Set<AITool> = [.claude, .codex]
    var menuSpace = MenuSpace.hide
    var hideMusicDuringVideo = true
    var settingsPane = "general"

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) {
            if let v = try? c.decode(T.self, forKey: key) { value = v }
        }
        read(.apps, &apps); read(.signs, &signs); read(.sets, &sets); read(.chosen, &chosen)
        read(.hoverDelay, &hoverDelay); read(.showOn, &showOn); read(.menuBarIcon, &menuBarIcon)
        hoverDelay = hoverDelay.isFinite ? min(max(hoverDelay, 0), 5) : 0.15
        read(.lyricsLine, &lyricsLine); read(.lastTab, &lastTab); read(.downloadsAllowed, &downloadsAllowed)
        read(.bluetoothAllowed, &bluetoothAllowed); read(.mirrored, &mirrored)
        cameraID = try? c.decode(String.self, forKey: .cameraID)
        // Unknown names are skipped, so a list written by another version still loads.
        if let names = try? c.decode([String].self, forKey: .liveOrder) { liveOrder = SignID.liveOrder(names.compactMap(SignID.init(rawValue:))) }
        if let names = try? c.decode([String].self, forKey: .aiTools) { aiTools = Set(names.compactMap(AITool.init(rawValue:))) }
        read(.hideMusicDuringVideo, &hideMusicDuringVideo)
        read(.menuSpace, &menuSpace); read(.settingsPane, &settingsPane)
    }

    mutating func apply(_ picked: Set<SetID>) {
        sets = picked
        (apps, signs) = SetID.resolve(picked)
        chosen = true
    }
}
