import Foundation

struct UsageWindow: Equatable {
    var label: String
    var percent: Double?
    var resets: Date?

    func resetText(now: Date = Date()) -> String {
        guard let resets else { return "" }
        let left = resets.timeIntervalSince(now)
        if left <= 0 { return "Reset since the last update" }
        if left < 86400 { return "Resets in \(Format.duration((left / 60).rounded(.up) * 60))" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = left < 6.5 * 86400 ? "EEE" : "MMM d"
        return "Resets \(f.string(from: resets))"
    }
}

struct UsageSnapshot: Equatable {
    var windows: [UsageWindow] = []
    var plan: String?
    var updated: Date?
}

struct TokenCount: Equatable, Codable {
    var date: Date
    var tokens: Int
    var id: String
}

enum UsageParsing {
    static func windowLabel(minutes: Int) -> String {
        switch minutes {
        case 300: return "5 hours"
        case 10080: return "This week"
        case 43200: return "This month"
        case 1440: return "Today"
        default:
            if minutes <= 0 { return "Limit" }
            if minutes % 1440 == 0 { return "\(minutes / 1440) days" }
            if minutes % 60 == 0 { return "\(minutes / 60) hours" }
            return "\(minutes) min"
        }
    }

    private static let whole = ISO8601DateFormatter()
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func date(_ value: Any?) -> Date? {
        if let n = value as? NSNumber { return Date(timeIntervalSince1970: n.doubleValue > 1e11 ? n.doubleValue / 1000 : n.doubleValue) }
        if let s = value as? String { return fractional.date(from: s) ?? whole.date(from: s) }
        return nil
    }

    /// The file written by the status line script: the `rate_limits` object.
    static func claudeLimits(_ data: Data, now: Date = Date()) -> [UsageWindow] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return [("five_hour", "5 hours"), ("seven_day", "This week")].compactMap { key, label in
            guard let w = object[key] as? [String: Any], let used = (w["used_percentage"] as? NSNumber)?.doubleValue else { return nil }
            return expired(UsageWindow(label: label, percent: used, resets: date(w["resets_at"])), now: now)
        }
    }

    /// A percentage from a window that has since reset is stale, so it is not shown.
    static func expired(_ window: UsageWindow, now: Date) -> UsageWindow {
        var w = window
        w.percent = w.percent.flatMap { $0.isFinite ? min(max($0, 0), 999) : nil }
        if let r = w.resets, !Bounds.date(r) { w.resets = nil }
        if let r = w.resets, r <= now { w.percent = nil }
        return w
    }

    /// Codex rate limits, from a session log (snake_case) or the app server (camelCase).
    static func codexLimits(_ limits: [String: Any], at: Date?, now: Date = Date()) -> UsageSnapshot {
        var snapshot = UsageSnapshot()
        for key in ["primary", "secondary"] {
            guard let w = limits[key] as? [String: Any],
                  let used = (w["used_percent"] ?? w["usedPercent"]) as? NSNumber else { continue }
            let minutes = ((w["window_minutes"] ?? w["windowDurationMins"]) as? NSNumber)?.intValue ?? 0
            var resets = date(w["resets_at"] ?? w["resetsAt"])
            if resets == nil, let secs = w["resets_in_seconds"] as? NSNumber, let at { resets = at.addingTimeInterval(secs.doubleValue) }
            snapshot.windows.append(expired(UsageWindow(label: windowLabel(minutes: minutes), percent: used.doubleValue, resets: resets), now: now))
        }
        if let plan = (limits["plan_type"] ?? limits["planType"]) as? String { snapshot.plan = plan.capitalized }
        snapshot.updated = at
        return snapshot
    }

    /// Cuts out the JSON object that follows `"key":` without decoding anything else on the line.
    static func object(named key: String, in line: Data) -> Data? {
        let needle = Data("\"\(key)\":".utf8)
        guard let found = line.range(of: needle, options: .backwards) else { return nil }
        var i = found.upperBound
        while i < line.endIndex && line[i] == 32 { i += 1 }
        guard i < line.endIndex, line[i] == UInt8(ascii: "{") else { return nil }
        let start = i
        var depth = 0, inString = false, escaped = false
        while i < line.endIndex {
            let c = line[i]
            if inString {
                if escaped { escaped = false }
                else if c == UInt8(ascii: "\\") { escaped = true }
                else if c == UInt8(ascii: "\"") { inString = false }
            } else if c == UInt8(ascii: "\"") { inString = true }
            else if c == UInt8(ascii: "{") { depth += 1 }
            else if c == UInt8(ascii: "}") {
                depth -= 1
                if depth == 0 { return Data(line[start...i]) }
            }
            i += 1
        }
        return nil
    }

    /// The value of a short string field such as "timestamp".
    static func string(named key: String, in line: Data) -> String? {
        guard let found = line.range(of: Data("\"\(key)\":\"".utf8), options: .backwards) else { return nil }
        let rest = line[found.upperBound...].prefix(80)
        guard let end = rest.firstIndex(of: UInt8(ascii: "\"")) else { return nil }
        return String(decoding: rest[rest.startIndex..<end], as: UTF8.self)
    }

    /// The first such field on the line, for keys that nested objects repeat.
    static func firstString(named key: String, in line: Data) -> String? {
        guard let found = line.range(of: Data("\"\(key)\":\"".utf8)) else { return nil }
        let rest = line[found.upperBound...].prefix(80)
        guard let end = rest.firstIndex(of: UInt8(ascii: "\"")) else { return nil }
        return String(decoding: rest[rest.startIndex..<end], as: UTF8.self)
    }

    /// A string member found by its name, with or without spaces around the colon. Nothing else is decoded.
    static func field(named key: String, in data: Data) -> String? {
        guard let found = data.range(of: Data("\"\(key)\"".utf8)) else { return nil }
        var i = found.upperBound
        func skip(_ byte: UInt8) -> Bool {
            while i < data.endIndex && [9, 10, 13, 32].contains(data[i]) { i += 1 }
            guard i < data.endIndex, data[i] == byte else { return false }
            i += 1
            return true
        }
        guard skip(UInt8(ascii: ":")), skip(UInt8(ascii: "\"")) else { return nil }
        let rest = data[i...].prefix(80)
        guard let end = rest.firstIndex(of: UInt8(ascii: "\"")) else { return nil }
        return String(decoding: rest[rest.startIndex..<end], as: UTF8.self)
    }

    static func codexLine(_ line: Data, now: Date = Date()) -> UsageSnapshot? {
        guard let cut = object(named: "rate_limits", in: line),
              let limits = try? JSONSerialization.jsonObject(with: cut) as? [String: Any] else { return nil }
        let snapshot = codexLimits(limits, at: date(string(named: "timestamp", in: line)), now: now)
        return snapshot.windows.isEmpty ? nil : snapshot
    }

    /// Only the usage numbers, message id and time are read from a Claude Code log line.
    static func claudeTokens(_ line: Data) -> TokenCount? {
        guard let cut = object(named: "usage", in: line),
              let usage = try? JSONSerialization.jsonObject(with: cut) as? [String: Any],
              let stamp = date(string(named: "timestamp", in: line)) else { return nil }
        let total = ["input_tokens", "output_tokens", "cache_creation_input_tokens"]
            .reduce(0) { $0 + min(max((usage[$1] as? NSNumber)?.intValue ?? 0, 0), 1_000_000_000) }
        guard total > 0 else { return nil }
        var id = ""
        if let found = line.range(of: Data("\"id\":\"msg_".utf8)) {
            let rest = line[found.upperBound...].prefix(64)
            id = String(decoding: rest.prefix { $0 != UInt8(ascii: "\"") }, as: UTF8.self)
        }
        return TokenCount(date: stamp, tokens: total, id: id)
    }

    static func tokenText(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.0fK", Double(n) / 1_000) }
        return "\(n)"
    }
}
