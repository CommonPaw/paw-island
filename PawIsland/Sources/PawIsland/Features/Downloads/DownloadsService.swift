import AppKit
import CoreServices
import Observation

struct DownloadItem: Identifiable, Equatable {
    var id: String
    var name: String
    var completed: Int64
    var total: Int64?
    var speed: Double = 0
    var cancellable = false
    var finished = false
    /// The partial file (or the published URL) on disk.
    var path = ""
    /// The published `Progress` that belongs to it.
    var progressKey: String?

    var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(completed) / Double(total))
    }

    var detail: String {
        if finished { return "Done · \(Format.bytes(total ?? completed))" }
        var parts: [String] = []
        if let total, total > 0 { parts.append("\(Format.bytes(completed)) of \(Format.bytes(total))") }
        else { parts.append(Format.bytes(completed)) }
        if speed > 0 {
            parts.append(Format.bytes(Int64(speed)) + "/s")
            if let eta = Self.eta(completed: completed, total: total, speed: speed) { parts.append("\(Format.duration(eta)) left") }
        }
        return parts.joined(separator: " · ")
    }

    static func eta(completed: Int64, total: Int64?, speed: Double) -> Double? {
        guard let total, total > completed, speed > 0 else { return nil }
        let seconds = Double(total - completed) / speed
        // Longer than a day is noise from a nearly stalled transfer.
        return seconds <= 86400 ? seconds : nil
    }

    /// Exponential average of the transfer rate.
    static func smoothedSpeed(previous: Double, delta: Int64, seconds: Double) -> Double {
        guard seconds > 0 else { return previous }
        let current = Double(max(0, delta)) / seconds
        return previous == 0 ? current : previous * 0.6 + current * 0.4
    }

    /// The speed to show: nothing once the transfer has stopped moving or is under 1 KB/s.
    static func speed(previous: Double, delta: Int64, seconds: Double, idle: Double) -> Double {
        if idle >= 5 { return 0 }
        let value = smoothedSpeed(previous: previous, delta: delta, seconds: seconds)
        return value >= 1000 ? value : 0
    }

    static let partialExtensions: Set<String> = ["crdownload", "download", "part"]

    /// The name the finished file will have, as far as a partial file's name tells.
    static func displayName(_ file: String) -> String {
        let url = URL(fileURLWithPath: "/" + file)
        let ext = url.pathExtension.lowercased()
        guard partialExtensions.contains(ext) else { return file }
        let stem = url.deletingPathExtension().lastPathComponent
        // Chrome, before it knows (or reveals) the name.
        if stem.hasPrefix("Unconfirmed ") { return "Download" }
        // Firefox: name.Ab12Cd34.zip.part
        if ext == "part", let match = stem.wholeMatch(of: #/(.+)\.([A-Za-z0-9_+\-]{8})(\.[A-Za-z0-9]{1,8})?/#),
           match.2.contains(where: { $0.isNumber || $0.isUppercase }) {
            return String(match.1) + String(match.3 ?? "")
        }
        return stem
    }
}

/// Published `Progress` objects plus FSEvents on ~/Downloads. Ticks at 1 Hz only while something downloads.
@Observable
final class DownloadsService: @unchecked Sendable {
    var active: [DownloadItem] = []
    var recent: [DownloadItem] = []

    @ObservationIgnored private var enabled = false
    @ObservationIgnored private var asleep = false
    @ObservationIgnored private var subscriber: Any?
    @ObservationIgnored private var stream: FSEventStreamRef?
    @ObservationIgnored private var progresses: [String: Progress] = [:]
    @ObservationIgnored private var samples: [String: (bytes: Int64, time: Date, moved: Date, started: Date)] = [:]
    @ObservationIgnored private var ticker: Ticker?
    /// Test runs can watch another folder.
    @ObservationIgnored var folder = ProcessInfo.processInfo.environment["PAWISLAND_DOWNLOADS_DIR"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    @ObservationIgnored var onFinish: ((DownloadItem) -> Void)?

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on { startWatching(); scan() } else { stopWatching() }
    }

    func setDisplayAsleep(_ value: Bool) {
        asleep = value
        if value { ticker = nil } else if enabled { scan() }
    }

    private func startWatching() {
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<DownloadsService>.fromOpaque(info).takeUnretainedValue().scan()
        }
        stream = FSEventStreamCreate(nil, callback, &context, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                     0.7, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
        subscriber = Progress.addSubscriber(forFileURL: folder) { [weak self] progress in
            // The subscriber's proxy leaves `fileURL` empty; the value is in userInfo.
            let key = Self.key(progress.userInfo[.fileURLKey] as? URL)
            DispatchQueue.main.async { if let key { self?.progresses[key] = progress; self?.scan() } }
            return { DispatchQueue.main.async { if let key { self?.progressEnded(key) } } }
        }
    }

    private func stopWatching() {
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
        stream = nil
        if let subscriber { Progress.removeSubscriber(subscriber) }
        subscriber = nil
        ticker = nil
        progresses = [:]
        samples = [:]
        active = []
        recent = []
    }

    /// The final file path a partial file or progress refers to.
    private static func key(_ url: URL?) -> String? {
        guard let url else { return nil }
        let u = url.standardizedFileURL
        return DownloadItem.partialExtensions.contains(u.pathExtension.lowercased()) ? u.deletingPathExtension().path : u.path
    }

    private func progressEnded(_ key: String) {
        guard let progress = progresses.removeValue(forKey: key), enabled else { return }
        // A download with a partial file is settled by `scan`, which sees where the file went.
        if progress.fractionCompleted >= 0.999, let i = active.firstIndex(where: { $0.progressKey == key && $0.id.hasPrefix("p:") }) {
            var item = active.remove(at: i)
            item.completed = item.total ?? item.completed
            finish(item)
        }
        scan()
    }

    /// Identifies a file across renames.
    private static func fileID(_ path: String) -> String? {
        var info = stat()
        return lstat(path, &info) == 0 ? "f\(info.st_dev):\(info.st_ino)" : nil
    }

    private func finish(_ item: DownloadItem) {
        var done = item
        done.finished = true
        done.speed = 0
        samples[item.id] = nil
        recent.removeAll { $0.id == done.id }
        recent.insert(done, at: 0)
        if recent.count > 5 { recent.removeLast() }
        onFinish?(done)
    }

    func scan() {
        guard enabled else { return }
        let now = Date()
        var found: [String: DownloadItem] = [:]
        /// Finished files by identity, to see what a vanished partial file turned into.
        var complete: [String: URL] = [:]
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]
        let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        for url in entries {
            guard DownloadItem.partialExtensions.contains(url.pathExtension.lowercased()) else {
                if let id = Self.fileID(url.path) { complete[id] = url }
                continue
            }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            var bytes = Int64(values.fileSize ?? 0)
            var total: Int64?
            var modified = values.contentModificationDate ?? .distantPast
            var data = url
            if values.isDirectory == true {
                // Safari's .download bundle.
                if let info = NSDictionary(contentsOf: url.appendingPathComponent("Info.plist")) {
                    total = (info["DownloadEntryProgressTotalToLoad"] as? NSNumber)?.int64Value
                }
                for inner in (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys)) ?? [] where inner.lastPathComponent != "Info.plist" {
                    let v = try? inner.resourceValues(forKeys: Set(keys))
                    bytes = Int64(v?.fileSize ?? 0)
                    modified = max(modified, v?.contentModificationDate ?? .distantPast)
                    data = inner
                }
            }
            guard let id = Self.fileID(data.path) else { continue }
            // Abandoned partial files are not downloads.
            let moved = samples[id].map { bytes != $0.bytes ? now : $0.moved }
            let published = progresses[Self.key(url) ?? ""] != nil
            if now.timeIntervalSince(modified) > 60 && now.timeIntervalSince(moved ?? .distantPast) > 60 && !published { continue }
            found[id] = DownloadItem(id: id, name: DownloadItem.displayName(url.lastPathComponent), completed: bytes,
                                     total: total.flatMap { $0 > 0 ? $0 : nil }, path: url.path)
        }
        for (key, progress) in progresses {
            if progress.isFinished || progress.isCancelled { continue }
            let match = found.first { _, item in
                Self.key(URL(fileURLWithPath: item.path)) == key || folder.appendingPathComponent(item.name).standardizedFileURL.path == key
            }?.key
            var item = match.flatMap { found[$0] }
                ?? DownloadItem(id: "p:" + key, name: DownloadItem.displayName((key as NSString).lastPathComponent), completed: 0, path: key)
            if progress.totalUnitCount > 0 {
                item.total = progress.totalUnitCount
                item.completed = progress.completedUnitCount
            }
            item.cancellable = progress.isCancellable
            item.progressKey = key
            found[item.id] = item
        }

        for (id, var item) in found {
            let old = active.first { $0.id == id }
            if let previous = samples[id] {
                let seconds = now.timeIntervalSince(previous.time)
                if seconds >= 0.8 {
                    let moved = item.completed != previous.bytes ? now : previous.moved
                    item.speed = DownloadItem.speed(previous: old?.speed ?? 0, delta: item.completed - previous.bytes,
                                                    seconds: seconds, idle: now.timeIntervalSince(moved))
                    samples[id] = (item.completed, now, moved, previous.started)
                } else {
                    item.speed = old?.speed ?? 0
                }
            } else {
                samples[id] = (item.completed, now, now, now)
            }
            found[id] = item
        }

        // Anything that disappeared and left a file behind is finished.
        for old in active where found[old.id] == nil {
            let started = samples.removeValue(forKey: old.id)?.started ?? now
            // The same download under another identity (a published one that now has a file).
            if let key = old.progressKey, found.values.contains(where: { $0.progressKey == key }) { continue }
            var file = complete[old.id]
            if file == nil {
                let guess = folder.appendingPathComponent(old.name)
                let modified = (try? guess.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, modified > started.addingTimeInterval(-2), complete.values.contains(where: { $0.lastPathComponent == old.name }) { file = guess }
            }
            guard let file, let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber, size.int64Value > 0 else { continue }
            var item = old
            item.name = file.lastPathComponent
            item.path = file.path
            item.completed = size.int64Value
            item.total = size.int64Value
            finish(item)
        }
        let next = found.values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        if next != active { active = next }
        if active.isEmpty || asleep { ticker = nil }
        else if ticker == nil { ticker = Ticker(every: 1) { [weak self] in self?.scan() } }
    }

    func cancel(_ item: DownloadItem) {
        if let key = item.progressKey {
            progresses[key]?.cancel()
            progresses[key] = nil
        }
        active.removeAll { $0.id == item.id }
        samples[item.id] = nil
    }

    func clearRecent() { recent = [] }

    func demo() {
        active = [DownloadItem(id: "a", name: "Quarterly report.pdf", completed: 2_300_000, total: 12_600_000, speed: 1_100_000, cancellable: true),
                  DownloadItem(id: "b", name: "Island Dock.dmg", completed: 18_400_000, total: 25_900_000, speed: 6_200_000, cancellable: true)]
    }
}
