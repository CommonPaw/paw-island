import Foundation
import Observation

struct LyricLine: Equatable {
    let time: Double
    let text: String
}

enum LRC {
    /// Parses "[mm:ss.xx] text" lines, including several time tags on one line.
    static func parse(_ source: String) -> [LyricLine] {
        var lines: [LyricLine] = []
        var offset = 0.0
        for raw in source.split(whereSeparator: \.isNewline) {
            var rest = Substring(raw).drop(while: { $0 == " " })
            var times: [Double] = []
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                rest = rest[rest.index(after: close)...]
                if tag.hasPrefix("offset:") {
                    offset = (Double(tag.dropFirst(7).trimmingCharacters(in: .whitespaces)) ?? 0) / 1000
                    continue
                }
                let parts = tag.split(separator: ":")
                if parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1].replacingOccurrences(of: ",", with: ".")) {
                    times.append(m * 60 + s)
                }
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            for t in times { lines.append(LyricLine(time: max(0, t - offset), text: text)) }
        }
        return lines.sorted { $0.time < $1.time }
    }

    /// Index of the line being sung at `time`, or nil before the first one.
    static func index(in lines: [LyricLine], at time: Double) -> Int? {
        var low = 0, high = lines.count - 1, found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= time + 0.05 { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        return found
    }
}

enum Lyrics: Equatable {
    case loading
    case synced([LyricLine])
    case plain([String])
    case none
    case failed
}

/// LRCLIB lookups (title, artist, duration only), cached in memory.
@Observable
final class LyricsService {
    var lyrics: Lyrics?
    var currentIndex: Int?
    var underNotchLine: String?

    @ObservationIgnored private weak var media: MediaService?
    @ObservationIgnored private var enabled = false
    @ObservationIgnored private var underNotch = false
    @ObservationIgnored private var tabVisible = false
    @ObservationIgnored private var cache: [String: Lyrics] = [:]
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var currentKey = ""
    @ObservationIgnored private var task: URLSessionDataTask?
    @ObservationIgnored private var nextLine: Delayed?
    @ObservationIgnored private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.urlCache = nil
        config.httpAdditionalHeaders = ["User-Agent": "lyrics-client/1.0"]
        return URLSession(configuration: config)
    }()

    private var active: Bool { enabled && (tabVisible || underNotch) }

    func bind(media: MediaService) {
        self.media = media
        media.onTrackChange = { [weak self] in self?.update() }
    }

    func setEnabled(_ on: Bool, underNotch: Bool) {
        enabled = on
        self.underNotch = underNotch
        if !on { cache.removeAll(); order.removeAll() }
        update()
    }

    func setTabVisible(_ visible: Bool) {
        guard visible != tabVisible else { return }
        tabVisible = visible
        update()
    }

    /// Called on track change, play state change and seek.
    func update() {
        guard active, let track = media?.track, !track.title.isEmpty, !track.untitled else {
            task?.cancel(); task = nil
            nextLine = nil
            currentKey = ""
            if lyrics != nil { lyrics = nil }
            if currentIndex != nil { currentIndex = nil }
            if underNotchLine != nil { underNotchLine = nil }
            return
        }
        let key = "\(track.title)\u{1}\(track.artist)\u{1}\(Format.int(track.duration.rounded()))"
        if key != currentKey {
            currentKey = key
            task?.cancel(); task = nil
            if let cached = cache[key] { lyrics = cached } else { lyrics = .loading; fetch(track, key: key) }
        }
        tick()
    }

    private func tick() {
        nextLine = nil
        var index: Int?
        var line: String?
        if case .synced(let lines) = lyrics, let track = media?.track {
            let position = track.position()
            index = LRC.index(in: lines, at: position)
            if underNotch, track.playing, let i = index, !lines[i].text.isEmpty { line = lines[i].text }
            let upcoming = (index ?? -1) + 1
            if track.playing, upcoming < lines.count {
                let wait = (lines[upcoming].time - position) / max(0.1, track.rate > 0 ? track.rate : 1)
                nextLine = Delayed(wait + 0.02) { [weak self] in self?.tick() }
            }
        }
        if currentIndex != index { currentIndex = index }
        if underNotchLine != line { underNotchLine = line }
    }

    private func store(_ value: Lyrics, key: String) {
        if cache[key] == nil { order.append(key) }
        cache[key] = value
        while order.count > 20 { cache.removeValue(forKey: order.removeFirst()) }
    }

    private func fetch(_ track: Track, key: String) {
        var get = URLComponents(string: "https://lrclib.net/api/get")!
        get.queryItems = [URLQueryItem(name: "track_name", value: track.title),
                          URLQueryItem(name: "artist_name", value: track.artist),
                          URLQueryItem(name: "duration", value: String(Format.int(track.duration.rounded())))]
        var search = URLComponents(string: "https://lrclib.net/api/search")!
        search.queryItems = [URLQueryItem(name: "track_name", value: track.title),
                             URLQueryItem(name: "artist_name", value: track.artist)]
        request(get.url!, key: key) { [weak self] object in
            if let entry = object as? [String: Any], let found = Self.lyrics(from: entry) {
                self?.finish(found, key: key)
                return
            }
            self?.request(search.url!, key: key) { object in
                let entries = object as? [[String: Any]] ?? []
                let close = entries.filter { abs((($0["duration"] as? NSNumber)?.doubleValue ?? 0) - track.duration) < 3 }
                let pool = close.isEmpty && track.duration == 0 ? entries : close
                let best = pool.first { $0["syncedLyrics"] is String } ?? pool.first
                self?.finish(best.flatMap(Self.lyrics(from:)) ?? .none, key: key)
            }
        }
    }

    private func request(_ url: URL, key: String, _ done: @escaping (Any?) -> Void) {
        task = session.dataTask(with: url) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self, self.currentKey == key else { return }
                if error != nil || (response as? HTTPURLResponse).map({ $0.statusCode >= 500 }) == true {
                    self.lyrics = .failed
                    self.currentKey = ""
                    return
                }
                done(data.flatMap { try? JSONSerialization.jsonObject(with: $0) })
            }
        }
        task?.resume()
    }

    static func lyrics(from entry: [String: Any]) -> Lyrics? {
        if let synced = entry["syncedLyrics"] as? String {
            let lines = LRC.parse(synced)
            if !lines.isEmpty { return .synced(lines) }
        }
        if let plain = entry["plainLyrics"] as? String, !plain.isEmpty {
            return .plain(plain.components(separatedBy: "\n"))
        }
        return nil
    }

    private func finish(_ value: Lyrics, key: String) {
        store(value, key: key)
        guard currentKey == key else { return }
        lyrics = value
        tick()
    }

    func demo(lines: [LyricLine], current: Int) {
        lyrics = .synced(lines)
        currentIndex = current
    }
}
