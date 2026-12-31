import AppKit
import Observation

struct Track: Equatable {
    var title = ""
    var artist = ""
    var album = ""
    var duration = 0.0
    var elapsed = 0.0
    var timestamp = Date()
    var rate = 0.0
    var playing = false
    /// The player gave no title; its app's name stands in, which is nothing to look lyrics up with.
    var untitled = false

    func position(at date: Date = Date()) -> Double {
        let moved = playing ? date.timeIntervalSince(timestamp) * (rate > 0 ? rate : 1) : 0
        let value = max(0, elapsed + moved)
        return duration > 0 ? min(value, duration) : value
    }
}

/// One player with something playing or paused.
struct PlayerItem: Identifiable {
    let id: Int
    var track: Track
    var pid: Int32 = 0
    var bundle = ""
    var appName = ""
    var appIcon: NSImage?
    var artwork: NSImage?
    var tint = NSColor(white: 0.5, alpha: 1)
    var artworkKey = ""
}

/// Which player is shown where. Pure, so it can be tested.
enum PlayerSelection {
    struct Entry: Equatable {
        let id: Int
        let playing: Bool
        let pid: Int32
        let updated: Date
    }

    /// Playing first, then most recent.
    static func order(_ entries: [Entry]) -> [Entry] {
        entries.sorted {
            if $0.playing != $1.playing { return $0.playing }
            if $0.updated != $1.updated { return $0.updated > $1.updated }
            return $0.id < $1.id
        }
    }

    /// The player the panel is about: the picked one, else the system's current one, else the first.
    static func main(_ ordered: [Entry], picked: Int?, currentPID: Int32) -> Int? {
        if let picked, ordered.contains(where: { $0.id == picked }) { return picked }
        return (ordered.first { $0.pid == currentPID } ?? ordered.first)?.id
    }

    /// The player beside the notch: the picked one if playing, else any playing one (the main one first).
    static func notch(_ ordered: [Entry], picked: Int?, main: Int?) -> Int? {
        if let picked, ordered.contains(where: { $0.id == picked && $0.playing }) { return picked }
        if let main, ordered.contains(where: { $0.id == main && $0.playing }) { return main }
        return ordered.first { $0.playing }?.id ?? main
    }
}

/// Talks to the MediaRemote helper (perl + our dylib). Event driven, no polling.
@Observable
final class MediaService {
    /// Every player, playing first, then most recent.
    private(set) var players: [PlayerItem] = []
    private(set) var mainID: Int?
    private(set) var notchID: Int?
    // The main player, mirrored here for everything that acts on "the" track.
    var track: Track?
    var artwork: NSImage?
    var tint = NSColor(white: 0.5, alpha: 1)
    var appIcon: NSImage?
    var appName = ""
    /// Playing, or paused only a moment ago. A stale paused item is never "live".
    var isLive = false
    /// What plays is a video on screen. Stays while it is paused, until something else plays.
    private(set) var watching = false
    @ObservationIgnored var detectsVideo = false { didSet { if detectsVideo != oldValue { updateWatching() } } }
    @ObservationIgnored private var playingSince: Date?
    @ObservationIgnored private var videoLooks: [Delayed] = []
    @ObservationIgnored private var videoTicker: Ticker?

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: Pipe?
    @ObservationIgnored private var buffer = Data()
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var backoff = 1.0
    @ObservationIgnored private var restart: Delayed?
    @ObservationIgnored private var liveGrace: Delayed?
    @ObservationIgnored private var pickedID: Int?
    @ObservationIgnored private var currentPID: Int32 = 0
    @ObservationIgnored var onTrackChange: (() -> Void)?

    private var beside: PlayerItem? { players.first { $0.id == notchID } }
    var notchArtwork: NSImage? { if let beside { return beside.artwork }; return artwork }
    var notchTint: NSColor { beside?.tint ?? tint }
    var notchPlaying: Bool { (beside?.track ?? track)?.playing == true }

    var helperPID: Int32? { process?.isRunning == true ? process?.processIdentifier : nil }

    func setRunning(_ run: Bool) {
        guard run != wanted else { return }
        wanted = run
        if run { launch() } else { stop() }
    }

    private static func helperFiles() -> (script: String, library: String)? {
        guard let res = Bundle.main.resourcePath else { return nil }
        let script = res + "/mrhelper.pl", library = res + "/mrhelper.dylib"
        let fm = FileManager.default
        return fm.fileExists(atPath: script) && fm.fileExists(atPath: library) ? (script, library) : nil
    }

    /// Exists while the helper has the system's now-playing override.
    private static var marker: URL { Paths.dataDir.appendingPathComponent("run/override") }

    private static func helper(_ files: (script: String, library: String), repair: Bool = false) -> Process {
        try? FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        var environment = ProcessInfo.processInfo.environment
        environment["PAWISLAND_MR_MARKER"] = marker.path
        if repair { environment["PAWISLAND_MR_REPAIR"] = "1" }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [files.script, files.library]
        p.environment = environment
        return p
    }

    private func launch() {
        guard wanted, process == nil, let files = Self.helperFiles() else { return }
        let p = Self.helper(files)
        let stdin = Pipe(), stdout = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = FileHandle.nullDevice
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.receive(data) }
        }
        p.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async { self?.helperExited(finished) }
        }
        do { try p.run() } catch { scheduleRestart(); return }
        process = p
        input = stdin
    }

    private func helperExited(_ finished: Process) {
        guard finished === process else { return }
        process = nil
        input = nil
        buffer.removeAll()
        clear()
        scheduleRestart()
    }

    private func scheduleRestart() {
        guard wanted else { return }
        restart = Delayed(backoff) { [weak self] in self?.launch() }
        backoff = min(backoff * 2, 60)
    }

    private func stop() {
        restart = nil
        liveGrace = nil
        if let p = process {
            process = nil
            // Closing its input lets it finish a running command and drop the override before it exits.
            try? input?.fileHandleForWriting.close()
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) { if p.isRunning { p.terminate() } }
        } else if FileManager.default.fileExists(atPath: Self.marker.path), let files = Self.helperFiles() {
            // The helper died holding the override and is not coming back.
            try? Self.helper(files, repair: true).run()
        }
        input = nil
        buffer.removeAll()
        clear()
    }

    private func clear() {
        liveGrace = nil
        players = []
        pickedID = nil
        currentPID = 0
        isLive = false
        rebuild()
    }

    private func receive(_ data: Data) {
        guard process != nil else { return }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 10) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            autoreleasepool { parse(Data(line)) }
        }
        if buffer.count > 4_000_000 { buffer.removeAll() }
    }

    func parse(_ line: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let list = json["players"] as? [[String: Any]] else { return }
        backoff = 1
        currentPID = Int32(truncatingIfNeeded: (json["currentPID"] as? NSNumber)?.intValue ?? 0)
        let old = Dictionary(players.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        players = list.prefix(8).compactMap { entry in
            guard let id = (entry["id"] as? NSNumber)?.intValue, let title = entry["title"] as? String else { return nil }
            /// Out of range (live streams report infinity) means unknown.
            func number(_ key: String) -> Double {
                let value = (entry[key] as? NSNumber)?.doubleValue ?? 0
                return value.isFinite && abs(value) < 1e10 ? value : 0
            }
            var track = Track()
            track.title = title
            track.untitled = title.isEmpty
            track.artist = entry["artist"] as? String ?? ""
            track.album = entry["album"] as? String ?? ""
            track.duration = number("duration")
            track.elapsed = number("elapsed")
            track.timestamp = Date(timeIntervalSince1970: number("timestamp"))
            track.rate = number("rate")
            track.playing = (entry["playing"] as? Bool) ?? (track.rate > 0)

            var item = old[id] ?? PlayerItem(id: id, track: track)
            let pid = Int32(number("pid")), bundle = entry["bundle"] as? String ?? ""
            if old[id] == nil || item.pid != pid {
                item.pid = pid
                item.bundle = bundle
                // Helper processes (Safari's GPU process) are shown as the app they belong to.
                let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first ?? Self.owningApp(pid)
                item.appIcon = app?.icon.map { $0.resized(to: 36) }
                item.appName = app?.localizedName ?? bundle.components(separatedBy: ".").last ?? ""
            }
            let key = entry["artworkKey"] as? String ?? ""
            if let encoded = entry["artwork"] as? String, let raw = Data(base64Encoded: encoded), let image = NSImage(data: raw) {
                item.artwork = image
                item.tint = image.averageColor
                item.artworkKey = key
            } else if key != item.artworkKey, title != item.track.title {
                item.artwork = nil
                item.tint = NSColor(white: 0.5, alpha: 1)
                item.artworkKey = ""
            }
            if track.untitled { track.title = item.appName.isEmpty ? "Unknown app" : item.appName }
            item.track = track
            return item
        }
        // Starting playback can move an app (Music does) from its default player to another one: the pick follows.
        if let picked = pickedID, !players.contains(where: { $0.id == picked }) {
            pickedID = old[picked].flatMap { gone in players.first { $0.pid == gone.pid }?.id }
        }
        rebuild()
    }

    private var entries: [PlayerSelection.Entry] {
        players.map { .init(id: $0.id, playing: $0.track.playing, pid: $0.pid, updated: $0.track.timestamp) }
    }

    /// Re-sorts, picks the main and notch players and mirrors the main one.
    private func rebuild() {
        let ordered = PlayerSelection.order(entries)
        let byID = Dictionary(players.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        players = ordered.compactMap { byID[$0.id] }
        mainID = PlayerSelection.main(ordered, picked: pickedID, currentPID: currentPID)
        notchID = PlayerSelection.notch(ordered, picked: pickedID, main: mainID)
        let main = players.first { $0.id == mainID }
        if track != main?.track { track = main?.track }
        if artwork !== main?.artwork { artwork = main?.artwork; tint = main?.tint ?? NSColor(white: 0.5, alpha: 1) }
        if appIcon !== main?.appIcon { appIcon = main?.appIcon }
        if appName != main?.appName ?? "" { appName = main?.appName ?? "" }
        if players.isEmpty { liveGrace = nil; isLive = false } else { updateLive(playing: players.contains { $0.track.playing }) }
        updateWatching()
        onTrackChange?()
    }

    /// Nothing announces that a video comes on screen or leaves it, so look now and then, only while something plays.
    private func updateWatching() {
        let playing = detectsVideo && players.contains { $0.track.playing }
        guard playing else {
            playingSince = nil
            videoLooks = []
            videoTicker = nil
            if watching && (!detectsVideo || players.isEmpty) { watching = false }
            return
        }
        if playingSince == nil {
            playingSince = Date()
            videoLooks = [0.3, 1, 2.2].map { Delayed($0) { [weak self] in self?.lookForVideo() } }
            videoTicker = Ticker(every: 3, leeway: 1) { [weak self] in self?.lookForVideo() }
        }
        lookForVideo()
    }

    private func lookForVideo() {
        guard let playingSince else { return }
        let playing = players.filter { $0.track.playing }.map { (bundle: $0.bundle, pid: $0.pid) }
        let video = VideoWatch.isVideo(playing: playing, holders: VideoWatch.holders())
        // A video that resumes takes a moment to be known as one again.
        guard video != watching, video || Date().timeIntervalSince(playingSince) >= 2 else { return }
        watching = video
        DebugFlags.note("video \(video)")
    }

    /// The user picked a row: the big player, its scrubber and Lyrics act on it from now on.
    func pick(_ id: Int) {
        guard players.contains(where: { $0.id == id }) else { return }
        pickedID = id
        rebuild()
    }

    /// Paused media stays "live" for a short grace only, whoever paused it.
    private func updateLive(playing: Bool) {
        if playing {
            liveGrace = nil
            isLive = true
        } else if isLive && liveGrace == nil {
            liveGrace = Delayed(8) { [weak self] in
                self?.liveGrace = nil
                self?.isLive = false
            }
        }
    }

    /// The now-playing pid may belong to a helper process (browsers); walk up to the app.
    private static func owningApp(_ pid: Int32) -> NSRunningApplication? {
        var current = pid
        for _ in 0..<5 where current > 1 {
            if let app = NSRunningApplication(processIdentifier: current), app.activationPolicy != .prohibited { return app }
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.size
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, current]
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { break }
            current = info.kp_eproc.e_ppid
        }
        return NSRunningApplication(processIdentifier: pid)
    }

    private func send(_ command: String) {
        guard let data = (command + "\n").data(using: .utf8) else { return }
        try? input?.fileHandleForWriting.write(contentsOf: data)
    }

    /// Play or pause one player (the main one by default), showing it at once.
    func togglePlay(_ id: Int? = nil) {
        guard let id = id ?? mainID, let index = players.firstIndex(where: { $0.id == id }) else { return }
        send("toggle \(id)")
        var t = players[index].track
        t.elapsed = t.position()
        t.timestamp = Date()
        t.playing.toggle()
        players[index].track = t
        rebuild()
    }

    func next() { if let mainID { send("next \(mainID)") } }
    func previous() { if let mainID { send("previous \(mainID)") } }

    func seek(to seconds: Double) {
        guard let id = mainID, let index = players.firstIndex(where: { $0.id == id }) else { return }
        send(String(format: "seek %d %.2f", id, seconds))
        players[index].track.elapsed = seconds
        players[index].track.timestamp = Date()
        rebuild()
    }

    /// Demo data for snapshots and self-tests.
    func demo(_ items: [PlayerItem], currentPID: Int32) {
        players = items
        self.currentPID = currentPID
        rebuild()
    }
}

extension NSImage {
    var averageColor: NSColor {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return NSColor(white: 0.5, alpha: 1) }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
    }

    /// A bitmap copy no larger than `side` points (2x pixels), so big originals are released.
    func resized(to side: CGFloat) -> NSImage {
        let source = size
        guard source.width > 0, source.height > 0 else { return self }
        let scale = min(1, side / max(source.width, source.height))
        let target = NSSize(width: max(1, source.width * scale), height: max(1, source.height * scale))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(target.width * 2), pixelsHigh: Int(target.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return self }
        rep.size = target
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(in: NSRect(origin: .zero, size: target), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let result = NSImage(size: target)
        result.addRepresentation(rep)
        return result
    }
}
