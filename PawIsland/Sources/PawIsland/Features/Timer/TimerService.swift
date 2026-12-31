import AppKit
import Observation

struct TimerItem: Codable, Equatable, Identifiable {
    var id = UUID()
    var total: Double
    /// Set while running.
    var end: Date?
    /// Set while paused.
    var left: Double?

    init(seconds: Double, now: Date = Date()) {
        total = seconds
        end = now.addingTimeInterval(seconds)
    }

    var paused: Bool { end == nil }
    func remaining(at now: Date = Date()) -> Double { max(0, end.map { $0.timeIntervalSince(now) } ?? left ?? 0) }
    func progress(at now: Date = Date()) -> Double { total > 0 ? remaining(at: now) / total : 0 }

    mutating func pause(now: Date = Date()) {
        guard let end else { return }
        left = max(0, end.timeIntervalSince(now))
        self.end = nil
    }

    mutating func resume(now: Date = Date()) {
        guard end == nil else { return }
        end = now.addingTimeInterval(left ?? 0)
        left = nil
    }

    mutating func add(_ seconds: Double) {
        total += seconds
        if let e = end { end = e.addingTimeInterval(seconds) } else { left = (left ?? 0) + seconds }
    }

    var name: String {
        let s = Format.int(total)
        if s % 60 != 0 { return Format.clock(total) + " timer" }
        return "\(s / 60) min timer"
    }

    /// "90" (minutes), "1:30" (min:sec), "1:00:00", "1h 20m", "45s".
    static func parseDuration(_ input: String) -> Double? {
        let text = input.lowercased().trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return nil }
        var seconds = 0.0
        if text.contains(":") {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { Double($0) }
            guard parts.count <= 3, parts.allSatisfy({ $0 != nil }) else { return nil }
            for p in parts { seconds = seconds * 60 + p! }
        } else if let minutes = Double(text) {
            seconds = minutes * 60
        } else {
            var number = ""
            var chars = Substring(text)
            while let c = chars.first {
                chars.removeFirst()
                if c.isNumber || c == "." { number.append(c); continue }
                if c == " " { continue }
                guard let value = Double(number), "hms".contains(c) else { return nil }
                seconds += value * (c == "h" ? 3600 : c == "m" ? 60 : 1)
                number = ""
                // skip the rest of the unit word ("min", "sec", "hr")
                chars = chars.drop(while: { $0.isLetter && !"hms".contains($0) || $0 == "s" && c == "s" })
                if c == "m" { chars = chars.drop(while: { "in".contains($0) }) }
            }
            if !number.isEmpty { return nil }
        }
        return seconds >= 1 && seconds <= 24 * 3600 ? seconds : nil
    }
}

extension TimerItem: Sanitizable {
    func sanitized() -> TimerItem? {
        guard total.isFinite, total >= 1, total <= Bounds.span else { return nil }
        var item = self
        if let end {
            guard Bounds.date(end), end.timeIntervalSinceNow <= Bounds.span else { return nil }
            item.left = nil
        } else {
            guard let left, left.isFinite else { return nil }
            item.left = min(max(0, left), Bounds.span)
        }
        return item
    }
}

@Observable
final class TimerService {
    var items: [TimerItem] = []
    /// Updated once a second while something is counting down.
    var now = Date()
    /// The timer that just ended, shown for a few seconds.
    var finished: TimerItem?

    @ObservationIgnored private let store: JSONStore<[TimerItem]>
    @ObservationIgnored private var enabled = false
    @ObservationIgnored private var asleep = false
    @ObservationIgnored private var ticker: Ticker?
    @ObservationIgnored private var deadline: Foundation.Timer?
    @ObservationIgnored private var clearFinished: Delayed?
    @ObservationIgnored var chime: () -> Void = { NSSound(named: "Glass")?.play() }

    init(dir: URL = Paths.dataDir) {
        store = JSONStore("timers", dir: dir)
    }

    /// The timer that ends first; drives the sign beside the notch.
    var soonest: TimerItem? {
        items.filter { !$0.paused }.min { $0.end! < $1.end! } ?? items.first
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on { items = store.load() ?? []; schedule() }
        else { ticker = nil; deadline?.invalidate(); deadline = nil; items = []; finished = nil }
    }

    func reload() {
        guard enabled, let loaded = store.load(), loaded != items else { return }
        items = loaded
        schedule()
    }

    func setPaused(_ displayAsleep: Bool) {
        asleep = displayAsleep
        schedule()
    }

    func add(seconds: Double) {
        now = Date()
        items.append(TimerItem(seconds: seconds, now: now))
        commit()
    }

    func update(_ id: UUID, _ change: (inout TimerItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        now = Date()
        change(&items[i])
        commit()
    }

    func cancel(_ id: UUID) {
        items.removeAll { $0.id == id }
        commit()
    }

    private func commit() {
        store.save(items)
        schedule()
    }

    /// A single deadline for the next end; the 1 Hz ticker runs only for display.
    func schedule() {
        deadline?.invalidate()
        deadline = nil
        now = Date()
        let running = items.filter { !$0.paused }
        if running.isEmpty || asleep || !enabled { ticker = nil }
        else if ticker == nil {
            ticker = Ticker(every: 1, leeway: 0.1) { [weak self] in self?.now = Date() }
        }
        guard enabled, let next = running.compactMap(\.end).min() else { return }
        let timer = Foundation.Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in self?.expire() }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        deadline = timer
    }

    func expire(at date: Date = Date()) {
        now = date
        let done = items.filter { !$0.paused && $0.remaining(at: date) <= 0.25 }
        if !done.isEmpty {
            items.removeAll { item in done.contains { $0.id == item.id } }
            store.save(items)
            finished = done.last
            chime()
            clearFinished = Delayed(6) { [weak self] in self?.finished = nil }
        }
        schedule()
    }
}
