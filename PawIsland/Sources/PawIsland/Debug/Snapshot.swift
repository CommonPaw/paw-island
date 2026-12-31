import AppKit
import SwiftUI

/// Renders every panel and collapsed state with demo data. Starts no service and asks for nothing.
enum Snapshot {
    static func run(_ dir: URL) -> Int32 {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = AppModel.shared
        model.isDemo = true
        var prefs = Prefs()
        prefs.apps = Set(AppID.allCases)
        prefs.signs = Set(SignID.allCases)
        prefs.chosen = true
        prefs.lyricsLine = false
        model.prefs = prefs
        fill(model)

        var failures = 0
        func save(_ name: String, _ state: IslandState, canvas: CGSize) {
            let view = ZStack(alignment: .top) {
                LinearGradient(colors: [Color(hex: 0x1B2257), Color(hex: 0x4A4A92)], startPoint: .top, endPoint: .bottom)
                IslandView(model: model, state: state, actions: IslandActions())
            }
            .frame(width: canvas.width, height: canvas.height)
            if !render(view, size: canvas, to: dir.appendingPathComponent(name + ".png")) { failures += 1 }
        }

        for tab in AppID.allCases {
            let state = IslandState()
            state.isOpen = true
            state.tab = tab
            state.size = IslandMetrics.openSize(tab)
            state.flare = IslandMetrics.openFlare
            state.radius = IslandMetrics.openRadius
            save("panel-" + tab.rawValue, state, canvas: CGSize(width: 820, height: state.size.height + 14))
        }

        model.prefs.aiTools = Set(AITool.allCases)
        do {
            let state = IslandState()
            state.isOpen = true
            state.tab = .aiUsage
            state.size = IslandMetrics.openSize(.aiUsage)
            state.flare = IslandMetrics.openFlare
            state.radius = IslandMetrics.openRadius
            save("panel-aiUsage-all", state, canvas: CGSize(width: 820, height: state.size.height + 14))
        }
        model.prefs.aiTools = [.claude, .codex]

        let single = (track: model.media.track, art: model.media.artwork, icon: model.media.appIcon)
        model.media.demo([("Afterglow Avenue", "Neon Harbor", "Music", true), ("Field Notes, Episode 12", "The Long Walk", "Podcasts", true),
                          ("Harbour Lights", "Low Tide Club", "Safari", false), ("Paper Planes at Dawn", "Mira Vale", "Spotify", false)].enumerated().map { i, p in
            var item = PlayerItem(id: i + 1, track: Track(title: p.0, artist: p.1, duration: 214, elapsed: 67, timestamp: Date(), rate: p.3 ? 1 : 0, playing: p.3))
            item.pid = Int32(i + 1)
            item.appName = p.2
            item.appIcon = single.icon
            item.artwork = i < 3 ? single.art : nil
            return item
        }, currentPID: 1)
        do {
            let state = IslandState()
            state.isOpen = true
            state.tab = .nowPlaying
            state.size = IslandMetrics.openSize(.nowPlaying)
            state.flare = IslandMetrics.openFlare
            state.radius = IslandMetrics.openRadius
            save("panel-nowPlaying-list", state, canvas: CGSize(width: 820, height: state.size.height + 14))
        }
        model.media.demo([], currentPID: 0)
        model.media.track = single.track
        model.media.artwork = single.art
        model.media.appIcon = single.icon
        model.media.appName = "Music"

        func closed(_ name: String, _ live: LiveContent) {
            let state = IslandState()
            state.live = live
            let flare: CGFloat = live.isEmpty ? 0 : 7
            var width = state.notch.width + live.wing * 2 + flare * 2
            var height = state.notch.height
            if live.below != nil { width = max(width, 360); height += 22 }
            state.size = CGSize(width: width, height: height)
            state.flare = flare
            state.radius = live.below == nil ? 10 : 14
            save("closed-" + name, state, canvas: CGSize(width: 440, height: 70))
        }

        func composed(_ name: String, _ setup: () -> Void) {
            model.signs.momentary = nil
            model.signs.micOn = false; model.signs.cameraOn = false; model.signs.recording = false
            model.timers.items = []; model.timers.finished = nil
            model.downloads.active = []
            model.calendar.imminent = nil
            model.media.isLive = false
            model.lyrics.underNotchLine = nil
            model.timers.now = Date()
            setup()
            closed(name, LiveContent.compose(model))
        }
        composed("idle") {}
        composed("volume") { model.signs.momentary = .level("speaker.wave.2.fill", 0.45) }
        composed("brightness") { model.signs.momentary = .level("sun.max.fill", 0.7) }
        composed("capslock-on") { model.signs.momentary = .toggle("capslock.fill", true) }
        composed("capslock-off") { model.signs.momentary = .toggle("capslock.fill", false) }
        composed("mic-camera") { model.signs.micOn = true; model.signs.cameraOn = true }
        composed("offline") { model.signs.momentary = .offline() }
        composed("wifi") { model.signs.momentary = .online(wifi: true) }
        composed("recording") { model.signs.recording = true }
        composed("focus") { model.signs.momentary = .toggle("moon.fill", true, tint: Color(hex: 0x8B7CF6)) }
        composed("music") { model.media.isLive = true }
        composed("music-mic") { model.media.isLive = true; model.signs.micOn = true }
        composed("timer") { model.timers.items = [TimerItem(seconds: 300, now: model.timers.now.addingTimeInterval(-36))] }
        composed("timer-done") { model.timers.finished = TimerItem(seconds: 300) }
        composed("download") { model.downloads.demo() }
        composed("meeting") { model.calendar.imminent = model.calendar.events.first { $0.title == "Design review" } }
        composed("charging") { model.signs.momentary = Sign(left: [.icon("bolt.fill", .islandGreen)], right: [.text("82%", .islandGreen)]) }
        composed("device") { model.signs.momentary = Sign(left: [.icon("airpodspro", .white)], right: [.text("79%", .white)]) }
        composed("lyrics-line") { model.media.isLive = true; model.lyrics.underNotchLine = "Where the evening never really ends" }

        // The settings and first-run windows are captured from the real windows instead (--debug-settings).

        print(failures == 0 ? "snapshots written to \(dir.path)" : "\(failures) snapshots failed")
        return failures == 0 ? 0 : 1
    }

    private static func render(_ view: some View, size: CGSize, to url: URL) -> Bool {
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let hosting = NSHostingView(rootView: view)
        hosting.safeAreaRegions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return false }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }

    private static func gradient(_ size: CGSize, _ colors: [UInt32], circles: Bool = false) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            let ns = colors.map { NSColor(srgbRed: CGFloat(($0 >> 16) & 255) / 255, green: CGFloat(($0 >> 8) & 255) / 255, blue: CGFloat($0 & 255) / 255, alpha: 1) }
            NSGradient(colors: ns)?.draw(in: rect, angle: -60)
            if circles {
                NSColor(white: 1, alpha: 0.18).setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.width * 0.35, y: rect.height * 0.45, width: rect.width * 0.8, height: rect.height * 0.8)).fill()
                NSBezierPath(ovalIn: NSRect(x: -rect.width * 0.35, y: -rect.height * 0.4, width: rect.width, height: rect.height)).fill()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.width * 0.24, y: rect.height * 0.43, width: rect.width * 0.11, height: rect.width * 0.11)).fill()
            }
            return true
        }
    }

    private static func page(_ badge: Bool) -> NSImage {
        NSImage(size: CGSize(width: 36, height: 48), flipped: true) { rect in
            NSColor(white: 0.97, alpha: 1).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            NSColor(white: 0.7, alpha: 1).setFill()
            for i in 0..<6 { NSRect(x: 6, y: 8 + CGFloat(i) * 5, width: 24, height: 1.5).fill() }
            if badge {
                NSColor.systemRed.setFill()
                NSBezierPath(roundedRect: NSRect(x: 4, y: 34, width: 22, height: 10), xRadius: 2, yRadius: 2).fill()
                ("PDF" as NSString).draw(at: NSPoint(x: 7, y: 34), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 8), .foregroundColor: NSColor.white])
            }
            return true
        }
    }

    private static func fill(_ model: AppModel) {
        let now = Date()
        model.media.track = Track(title: "Afterglow Avenue", artist: "Neon Harbor", album: "Demo", duration: 214, elapsed: 67, timestamp: now, rate: 1, playing: true)
        model.media.artwork = gradient(CGSize(width: 128, height: 128), [0xF07B52, 0xD14A6E, 0xB02E80], circles: true)
        model.media.tint = NSColor(srgbRed: 0.85, green: 0.3, blue: 0.43, alpha: 1)
        model.media.appIcon = NSImage(size: CGSize(width: 36, height: 36), flipped: false) { rect in
            NSColor.systemRed.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
            ("♫" as NSString).draw(at: NSPoint(x: 8, y: 4), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 23), .foregroundColor: NSColor.white])
            return true
        }
        model.media.appName = "Music"
        model.lyrics.demo(lines: ["Down the afterglow avenue", "Where the evening never really ends", "Hold the wheel and leave the map behind",
                                  "We’ll be home before the morning bends", ""].enumerated().map { LyricLine(time: Double($0.offset) * 40, text: $0.element) }, current: 1)

        model.battery.state = BatteryState(present: true, percent: 82, charging: true, pluggedIn: true, minutesToFull: 25, adapterWatts: 35)

        model.calendar.authorized = true
        model.calendar.now = now
        let colors: [NSColor] = [NSColor.systemBlue, .systemPurple, .systemOrange, .systemTeal, .systemPink]
        var events = [CalEvent(id: "review", title: "Design review", start: now.addingTimeInterval(7 * 60), end: now.addingTimeInterval(37 * 60),
                               calendar: "Work", color: .systemBlue, join: URL(string: "https://meet.google.com/abc-defg-hij"))]
        let week = CalendarService.weekStart(containing: now)
        for day in 0..<7 {
            let base = week.addingTimeInterval(Double(day) * 86400 + 3600 * 9)
            for n in 0...(day % 3 == 0 ? 1 : day < 4 ? 1 : 0) {
                let start = base.addingTimeInterval(Double(n) * 3600)
                events.append(CalEvent(id: "\(day)-\(n)", title: ["Standup", "Lunch", "Planning", "Gym"][(day + n) % 4], start: start,
                                       end: start.addingTimeInterval(1800), calendar: "Home", color: colors[(day + n * 2) % colors.count]))
            }
        }
        model.calendar.events = events.sorted { $0.start < $1.start }

        let files: [(String, Int64, NSImage)] = [
            ("Meadow.heic", 96_000, gradient(CGSize(width: 48, height: 48), [0xAEDBFA, 0x7FBF6A])),
            ("Sunset.png", 120_000, gradient(CGSize(width: 48, height: 48), [0x4B3A78, 0xD5617A, 0xF2B36B, 0x241C33])),
            ("Lagoon.jpg", 88_000, gradient(CGSize(width: 48, height: 48), [0x9ADCF0, 0x3E8FB0, 0x2C6784])),
            ("Itinerary.pdf", 54_000, page(true)), ("Notes.txt", 4_000, page(false)),
            ("Project", 14_000, NSWorkspace.shared.icon(for: .folder))]
        model.shelf.demo(files.map { (ShelfItem(id: UUID(), url: URL(fileURLWithPath: "/Demo/\($0.0)"), size: $0.1), $0.2) })

        func clip(_ kind: ClipItem.Kind, _ text: String, _ app: String, _ age: Double, _ pinned: Bool = false) -> ClipItem {
            ClipItem(kind: kind, text: text, app: app, date: now.addingTimeInterval(-age), pinned: pinned)
        }
        model.clipboard.demo([clip(.text, "hello@example.com", "Mail", 500, true),
                              clip(.text, "Thanks so much! I’ll get back to you by tonight.", "Messages", 900, true),
                              clip(.text, "Let’s ship the island on Friday. The notch looks great.", "Notes", 10),
                              clip(.link, "https://example.com/island", "Safari", 240),
                              clip(.text, "npm run build", "Terminal", 720), clip(.text, "#0A6FE8", "Color Picker", 3700),
                              clip(.text, "1", "Notes", 4000), clip(.text, "2", "Notes", 4100), clip(.text, "3", "Notes", 4200), clip(.text, "4", "Notes", 4300)])

        model.notes.demo([Note(text: "Island ideas\nA glance when something is copied\nNotes in the notch\nLyrics under the artwork", pinned: true, modified: now),
                          Note(text: "Launch checklist\nRecord the 15-second clip", modified: now.addingTimeInterval(-60)),
                          Note(text: "Groceries\nOat milk, lemons, coffee", modified: now.addingTimeInterval(-120))])
        model.ai.demo()
        model.colors.demo([RGB(r: 10, g: 111, b: 232), RGB(r: 232, g: 89, b: 70), RGB(r: 100, g: 205, b: 100), RGB(r: 245, g: 214, b: 66), RGB(r: 175, g: 92, b: 232)])
        model.awake.demo()
        model.mirror.demo()
        model.devices.demo()
        model.stats.demo()
        model.downloads.demo()
        model.timers.items = [TimerItem(seconds: 300, now: now.addingTimeInterval(-8))]
        model.timers.now = now
    }
}
