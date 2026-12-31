import AppKit
import EventKit
import Observation

struct CalEvent: Identifiable, Equatable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var allDay = false
    var calendar: String
    var color: NSColor
    var join: URL?

    func status(now: Date = Date()) -> String {
        if allDay && start <= now && end > now { return "All day" }
        if start <= now && end > now { return "Now" }
        let minutes = Int(ceil(start.timeIntervalSince(now) / 60))
        if minutes < 60 { return "In \(max(1, minutes)) min" }
        if minutes < 24 * 60 { return "In \(Format.duration(Double(minutes * 60)))" }
        let cal = Foundation.Calendar.current
        if cal.isDateInTomorrow(start) { return "Tomorrow" }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE d"
        return f.string(from: start)
    }

    var range: String { allDay ? "All day" : "\(Format.time(start))–\(Format.time(end))" }
}

enum JoinLink {
    private static let hosts: [(String, String)] = [
        ("zoom.us", "/"), ("zoomgov.com", "/"), ("meet.google.com", "/"), ("teams.microsoft.com", "/"),
        ("teams.live.com", "/meet"), ("webex.com", "/"), ("whereby.com", "/"), ("gotomeeting.com", "/"),
        ("meet.goto.com", "/"), ("chime.aws", "/"), ("meet.jit.si", "/"), ("facetime.apple.com", "/join"),
        ("app.slack.com", "/huddle"), ("around.co", "/"), ("bluejeans.com", "/")]

    static func isCall(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased() else { return false }
        let path = url.path.isEmpty ? "/" : url.path
        return hosts.contains { entry in
            (host == entry.0 || host.hasSuffix("." + entry.0)) && path.hasPrefix(entry.1) && path.count > 1
        }
    }

    /// First call link in the event's URL, location or notes.
    static func find(url: URL?, location: String?, notes: String?) -> URL? {
        if let url, isCall(url) { return url }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        for text in [location, notes].compactMap({ $0 }) {
            let range = NSRange(text.startIndex..., in: text)
            for match in detector?.matches(in: text, range: range) ?? [] {
                if let link = match.url, isCall(link) { return link }
            }
        }
        return nil
    }
}

@Observable
final class CalendarService {
    var events: [CalEvent] = []
    var authorized = false
    var denied = false
    /// The meeting shown beside the notch (from 10 minutes before until 5 minutes after it starts).
    var imminent: CalEvent?
    var now = Date()

    @ObservationIgnored private var store: EKEventStore?
    @ObservationIgnored private var enabled = false
    @ObservationIgnored private var live = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var wake: Delayed?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let queue = DispatchQueue(label: "calendar", qos: .userInitiated)

    static var status: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }

    func setEnabled(_ on: Bool, live: Bool) {
        self.live = live
        if on {
            if !enabled {
                enabled = true
                observers.append(NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
                observers.append(NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
                observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
            }
            refresh()
        } else if enabled {
            enabled = false
            observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
            observers = []
            wake = nil
            store = nil
            events = []
            imminent = nil
        }
    }

    /// Only ever called from a button the user pressed.
    func requestAccess() {
        if Self.status == .notDetermined {
            let s = store ?? EKEventStore()
            store = s
            NSApp.activate(ignoringOtherApps: true)
            s.requestFullAccessToEvents { [weak self] _, _ in
                DispatchQueue.main.async { self?.store = nil; self?.refresh() }
            }
        } else {
            openSettingsPane("com.apple.preference.security?Privacy_Calendars")
        }
    }

    func refresh() {
        guard enabled else { return }
        let status = Self.status
        authorized = status == .fullAccess
        denied = status == .denied || status == .restricted || status == .writeOnly
        now = Date()
        guard authorized else { events = []; imminent = nil; wake = nil; return }
        let s = store ?? EKEventStore()
        store = s
        let weekStart = Self.weekStart(containing: now)
        let end = Foundation.Calendar.current.date(byAdding: .day, value: 14, to: weekStart)!
        generation += 1
        let mine = generation
        // EventKit queries can take a while with large calendars: not on the main thread.
        queue.async { [weak self] in
            let found = autoreleasepool { Self.fetch(s, from: weekStart, to: end) }
            DispatchQueue.main.async {
                guard let self, self.enabled, mine == self.generation else { return }
                if found != self.events { self.events = found }
                self.advance()
            }
        }
    }

    private static func fetch(_ s: EKEventStore, from start: Date, to end: Date) -> [CalEvent] {
        let predicate = s.predicateForEvents(withStart: start, end: end, calendars: nil)
        return s.events(matching: predicate).filter { $0.status != .canceled }.sorted { $0.startDate < $1.startDate }.prefix(200).map { e in
            CalEvent(id: "\(e.eventIdentifier ?? UUID().uuidString)-\(e.startDate.timeIntervalSince1970)",
                     title: e.title ?? "Untitled", start: e.startDate, end: e.endDate, allDay: e.isAllDay,
                     calendar: e.calendar.title, color: e.calendar.color ?? .systemBlue,
                     join: JoinLink.find(url: e.url, location: e.location, notes: e.notes))
        }
    }

    var next: CalEvent? {
        events.first { !$0.allDay && $0.end > now && $0.start.timeIntervalSince(now) < 7 * 86400 }
    }

    /// Re-evaluates the live meeting and sleeps until the next moment that changes something visible.
    func advance() {
        now = Date()
        wake = nil
        let meeting = live ? events.first { !$0.allDay && $0.start.timeIntervalSince(now) <= 600 && now.timeIntervalSince($0.start) < 300 && $0.end > now } : nil
        if imminent != meeting { imminent = meeting }
        var delay: TimeInterval
        if meeting != nil {
            delay = 60 - now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
        } else {
            let upcoming = events.filter { !$0.allDay }.flatMap { [$0.start.addingTimeInterval(-600), $0.start, $0.end] }
                .filter { $0 > now }.min()
            delay = upcoming.map { $0.timeIntervalSince(now) } ?? 3600
            delay = min(delay, 3600)
        }
        guard live else { return }
        wake = Delayed(delay + 0.5) { [weak self] in
            guard let self else { return }
            // Past the window that was fetched: reload, otherwise just re-evaluate.
            if Date().timeIntervalSince(self.now) > 1800 { self.refresh() } else { self.advance() }
        }
    }

    static func weekStart(containing date: Date) -> Date {
        var cal = Foundation.Calendar(identifier: .gregorian)
        cal.firstWeekday = 2
        return cal.dateInterval(of: .weekOfYear, for: date)!.start
    }
}
