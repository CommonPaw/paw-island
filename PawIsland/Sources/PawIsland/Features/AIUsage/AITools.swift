import Foundation
import SQLite3

/// The AI tools the panel can show. A tool that is switched off is never read.
enum AITool: String, Codable, CaseIterable {
    case claude, codex, opencode, gemini, copilot, grok

    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .opencode: return "OpenCode"
        case .gemini: return "Gemini CLI"
        case .copilot: return "Copilot CLI"
        case .grok: return "Grok"
        }
    }

    var symbol: String {
        switch self {
        case .claude: return "asterisk"
        case .codex: return "terminal"
        case .opencode: return "curlybraces"
        case .gemini: return "sparkle"
        case .copilot: return "airplane"
        case .grok: return "bolt"
        }
    }

    /// What shows the tool is on this Mac. Only its existence is checked.
    var marker: String {
        switch self {
        case .claude: return ".claude"
        case .codex: return ".codex"
        case .opencode: return ".local/share/opencode/opencode.db"
        case .gemini: return ".gemini"
        case .copilot: return ".copilot"
        case .grok: return ".grok"
        }
    }

    /// Where the numbers come from, for Settings.
    var source: String {
        switch self {
        case .claude: return "Limits from Claude Code itself; token counts from ~/.claude/projects."
        case .codex: return "Limits from ~/.codex/sessions and, while the tab is open, the Codex app server."
        case .opencode: return "Token and cost numbers from its local database, opened read-only."
        case .gemini: return "Token numbers from the chat logs in ~/.gemini/tmp. No limit data is stored."
        case .copilot: return "Token totals that ~/.copilot/session-state records when a session ends. No limit data is stored."
        case .grok: return "Token and cost numbers from the usage.json files in ~/.grok. No limit data is stored."
        }
    }

    static var home: URL {
        // Tests point this at a folder of made-up logs.
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["PAWISLAND_AI_HOME"] ?? NSHomeDirectory())
    }

    /// The tool has stored something to read, or its command is installed. A folder alone says nothing.
    /// Only names are looked at, never what is in a file.
    var detected: Bool { hasData(Self.home) || installed(Self.home) }

    var command: String { rawValue }

    func hasData(_ home: URL) -> Bool {
        let fm = FileManager.default
        func filled(_ path: String) -> Bool {
            ((try? fm.contentsOfDirectory(atPath: home.appendingPathComponent(path).path)) ?? []).contains { !$0.hasPrefix(".") }
        }
        switch self {
        case .claude: return filled(".claude/projects")
        case .codex: return filled(".codex/sessions")
        case .opencode: return ((try? fm.attributesOfItem(atPath: home.appendingPathComponent(marker).path))?[.size] as? Int ?? 0) > 0
        case .gemini:
            let projects = (try? fm.contentsOfDirectory(atPath: home.appendingPathComponent(".gemini/tmp").path)) ?? []
            return projects.contains { filled(".gemini/tmp/\($0)/chats") }
        case .copilot: return filled(".copilot/session-state")
        case .grok: return filled(".grok/sessions") || filled(".grok/agent-host/sessions")
        }
    }

    func installed(_ home: URL) -> Bool {
        let fm = FileManager.default
        // An app started from Finder has a bare PATH, so the usual places are named.
        var folders = [".local/bin", ".bun/bin", ".npm-global/bin", ".claude/local", ".opencode/bin", ".grok/bin"]
            .map { home.appendingPathComponent($0).path }
        // Tests with a made-up home see only that home.
        if home.path == NSHomeDirectory() {
            folders += ["/opt/homebrew/bin", "/usr/local/bin"]
            let node = home.appendingPathComponent(".nvm/versions/node")
            folders += ((try? fm.contentsOfDirectory(atPath: node.path)) ?? []).map { node.appendingPathComponent($0 + "/bin").path }
            if self == .codex && fm.isExecutableFile(atPath: AIUsageService.codexPath) { return true }
        }
        return folders.contains { fm.isExecutableFile(atPath: $0 + "/" + command) }
    }
}

/// Tokens and cost a tool stored for the last 5 hours and 7 days.
struct TokenUsage: Equatable {
    enum Status: Equatable { case ok, noSessions, noUsage, unreadable }
    var status = Status.ok
    var five = 0, seven = 0
    var costFive = 0.0, costSeven = 0.0
    var last: Date?

    struct Entry: Equatable {
        var date: Date
        var tokens: Int
        var cost = 0.0
        var id = ""
    }

    static func total(_ entries: [Entry], now: Date = Date()) -> TokenUsage {
        var usage = TokenUsage()
        let week = now.addingTimeInterval(-7 * 86400), hours = now.addingTimeInterval(-5 * 3600)
        // A message is written several times while streaming; the last one wins.
        var byID: [String: Entry] = [:]
        var rest: [Entry] = []
        for e in entries { if e.id.isEmpty { rest.append(e) } else { byID[e.id] = e } }
        for e in rest + byID.values {
            usage.last = max(usage.last ?? e.date, e.date)
            guard e.date > week else { continue }
            usage.seven += e.tokens
            usage.costSeven += e.cost
            if e.date > hours { usage.five += e.tokens; usage.costFive += e.cost }
        }
        return usage
    }
}

enum AIReaders {
    private static func count(_ object: [String: Any], _ key: String) -> Int {
        min(max((object[key] as? NSNumber)?.intValue ?? 0, 0), 1_000_000_000)
    }

    // MARK: OpenCode

    /// Sums number fields of the message table; the text of a conversation lives in other tables.
    static func opencode(home: URL, now: Date = Date()) -> TokenUsage {
        let path = home.appendingPathComponent(AITool.opencode.marker).path
        guard FileManager.default.fileExists(atPath: path) else { return TokenUsage(status: .noSessions) }
        var db: OpaquePointer?
        let uri = URL(fileURLWithPath: path).absoluteString + "?mode=ro"
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return TokenUsage(status: .unreadable) }
        sqlite3_busy_timeout(db, 300)
        let sql = """
        WITH m AS (SELECT time_created AS t,
          max(coalesce(json_extract(data,'$.tokens.input'),0),0) + max(coalesce(json_extract(data,'$.tokens.output'),0),0)
          + max(coalesce(json_extract(data,'$.tokens.reasoning'),0),0) + max(coalesce(json_extract(data,'$.tokens.cache.write'),0),0) AS n,
          max(coalesce(json_extract(data,'$.cost'),0),0) AS c
          FROM message WHERE time_created > ?1 AND json_valid(data))
        SELECT total(n), total(c), total(CASE WHEN t > ?2 THEN n END), total(CASE WHEN t > ?2 THEN c END),
          (SELECT max(time_created) FROM message) FROM m
        """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return TokenUsage(status: .unreadable) }
        sqlite3_bind_int64(statement, 1, Int64((now.timeIntervalSince1970 - 7 * 86400) * 1000))
        sqlite3_bind_int64(statement, 2, Int64((now.timeIntervalSince1970 - 5 * 3600) * 1000))
        guard sqlite3_step(statement) == SQLITE_ROW else { return TokenUsage(status: .unreadable) }
        func whole(_ column: Int32) -> Int { Format.int(sqlite3_column_double(statement, column)) }
        var usage = TokenUsage()
        usage.seven = whole(0)
        usage.costSeven = sqlite3_column_double(statement, 1)
        usage.five = whole(2)
        usage.costFive = sqlite3_column_double(statement, 3)
        let last = sqlite3_column_int64(statement, 4)
        if last > 0 { usage.last = Date(timeIntervalSince1970: Double(last) / 1000) } else { usage.status = .noSessions }
        return usage
    }

    // MARK: Files

    private static func files(_ root: URL, since: Date, cancelled: () -> Bool, matching: (URL) -> Bool) -> (recent: [URL], newest: Date?) {
        var recent: [URL] = []
        var newest: Date?
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
        while !cancelled(), let url = walker?.nextObject() as? URL {
            autoreleasepool {
                guard matching(url), let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return }
                newest = max(newest ?? date, date)
                if date > since { recent.append(url) }
            }
        }
        return (recent, newest)
    }

    private static func summary(_ found: (recent: [URL], newest: Date?), now: Date, cancelled: () -> Bool, read: (URL) -> [TokenUsage.Entry]) -> TokenUsage {
        guard let newest = found.newest else { return TokenUsage(status: .noSessions) }
        var entries: [TokenUsage.Entry] = []
        for url in found.recent where !cancelled() { autoreleasepool { entries += read(url) } }
        var usage = TokenUsage.total(entries, now: now)
        if usage.last == nil {
            // Recent files without a single number: say so instead of showing zero.
            if !found.recent.isEmpty { usage.status = .noUsage }
            usage.last = newest
        }
        return usage
    }

    // MARK: Gemini CLI

    /// One line of a chat log. Only the id, time and token object are cut out and decoded.
    static func geminiEntry(_ line: Data) -> TokenUsage.Entry? {
        guard let cut = UsageParsing.object(named: "tokens", in: line),
              let tokens = try? JSONSerialization.jsonObject(with: cut) as? [String: Any],
              let date = UsageParsing.date(UsageParsing.firstString(named: "timestamp", in: line)) else { return nil }
        // "input" includes what was served from cache, which is left out as for the other tools.
        let total = max(0, count(tokens, "input") - count(tokens, "cached")) + count(tokens, "output") + count(tokens, "thoughts") + count(tokens, "tool")
        return TokenUsage.Entry(date: date, tokens: total, id: UsageParsing.firstString(named: "id", in: line) ?? "")
    }

    static func gemini(home: URL, now: Date = Date(), cancelled: () -> Bool = { false }) -> TokenUsage {
        let found = files(home.appendingPathComponent(".gemini/tmp"), since: now.addingTimeInterval(-7 * 86400), cancelled: cancelled) {
            $0.pathExtension == "jsonl" && $0.pathComponents.contains("chats")
        }
        return summary(found, now: now, cancelled: cancelled) { url in
            var entries: [TokenUsage.Entry] = []
            _ = AIUsageService.forEachLine(url, containing: Data("\"tokens\":{".utf8), cancelled: cancelled) { line in
                if let e = geminiEntry(line) { entries.append(e) }
            }
            return entries
        }
    }

    // MARK: Copilot CLI

    /// The totals written when a session ends.
    static func copilotEntry(_ line: Data) -> TokenUsage.Entry? {
        guard line.range(of: Data("\"session.shutdown\"".utf8)) != nil,
              let cut = UsageParsing.object(named: "modelMetrics", in: line),
              let models = try? JSONSerialization.jsonObject(with: cut) as? [String: Any],
              let date = UsageParsing.date(UsageParsing.string(named: "timestamp", in: line)) else { return nil }
        var total = 0
        for case let model as [String: Any] in models.values {
            guard let usage = model["usage"] as? [String: Any] else { continue }
            total += max(0, count(usage, "inputTokens") - count(usage, "cacheReadTokens")) + count(usage, "outputTokens")
        }
        return TokenUsage.Entry(date: date, tokens: total)
    }

    static func copilot(home: URL, now: Date = Date(), cancelled: () -> Bool = { false }) -> TokenUsage {
        let found = files(home.appendingPathComponent(".copilot/session-state"), since: now.addingTimeInterval(-7 * 86400), cancelled: cancelled) {
            $0.lastPathComponent == "events.jsonl"
        }
        return summary(found, now: now, cancelled: cancelled) { url in
            // A resumed session ends more than once; only its latest totals are counted.
            var latest: TokenUsage.Entry?
            _ = AIUsageService.forEachLine(url, containing: Data("\"modelMetrics\":{".utf8), cancelled: cancelled) { line in
                if let e = copilotEntry(line) { latest = e }
            }
            return latest.map { [$0] } ?? []
        }
    }

    // MARK: Grok

    static func grokEntries(_ data: Data, session: String) -> [TokenUsage.Entry] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let turns = root["turns"] as? [[String: Any]] else { return [] }
        return turns.enumerated().compactMap { index, turn in
            guard let date = UsageParsing.date(turn["endedAt"]) else { return nil }
            let total = max(0, count(turn, "inputTokens") - count(turn, "cachedReadTokens")) + count(turn, "outputTokens")
            // Cost is stored in ten-billionths of a dollar.
            let ticks = (turn["costUsdTicks"] as? NSNumber)?.doubleValue ?? 0
            let id = (turn["turnId"] as? String) ?? (turn["turnId"] as? NSNumber)?.stringValue ?? "\(index)"
            return TokenUsage.Entry(date: date, tokens: total, cost: ticks.isFinite ? max(0, ticks) / 1e10 : 0, id: session + "/" + id)
        }
    }

    static func grok(home: URL, now: Date = Date(), cancelled: () -> Bool = { false }) -> TokenUsage {
        let since = now.addingTimeInterval(-7 * 86400)
        let base = home.appendingPathComponent(".grok")
        var found = files(base.appendingPathComponent("sessions"), since: since, cancelled: cancelled) { $0.lastPathComponent == "usage.json" }
        let hosted = files(base.appendingPathComponent("agent-host/sessions"), since: since, cancelled: cancelled) { $0.lastPathComponent == "usage.json" }
        found = (found.recent + hosted.recent, [found.newest, hosted.newest].compactMap { $0 }.max())
        return summary(found, now: now, cancelled: cancelled) { url in
            guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 8_000_000,
                  let data = try? Data(contentsOf: url) else { return [] }
            return grokEntries(data, session: url.deletingLastPathComponent().lastPathComponent)
        }
    }

    static func read(_ tool: AITool, home: URL = AITool.home, now: Date = Date(), cancelled: () -> Bool = { false }) -> TokenUsage? {
        switch tool {
        case .claude, .codex: return nil
        case .opencode: return opencode(home: home, now: now)
        case .gemini: return gemini(home: home, now: now, cancelled: cancelled)
        case .copilot: return copilot(home: home, now: now, cancelled: cancelled)
        case .grok: return grok(home: home, now: now, cancelled: cancelled)
        }
    }
}
