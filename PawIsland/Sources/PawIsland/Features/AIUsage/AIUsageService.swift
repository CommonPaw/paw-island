import Foundation
import Observation

/// Reads usage numbers only while the tab is open (and once from Settings).
@Observable
final class AIUsageService {
    var claude = UsageSnapshot()
    var claudeConnected = false
    let claudeReader = ClaudeUsageReader()
    /// The status line delivered percentages that still hold. Only Claude Code in a terminal runs it: the desktop app
    /// and editors never do, so being connected does not mean that numbers will come.
    var claudeHasLimits: Bool { claude.windows.contains { $0.percent != nil } }
    var claudeTokens5h: Int?
    var claudeTokens7d: Int?
    var codex = UsageSnapshot()
    var loading = false
    /// Tools that only store token counts.
    var others: [AITool: TokenUsage] = [:]

    @ObservationIgnored private var server: Process?
    @ObservationIgnored private var serverTimeout: Delayed?
    @ObservationIgnored private var lastServerRead = Date.distantPast
    @ObservationIgnored private var serverSnapshot: UsageSnapshot?
    @ObservationIgnored private var watcher: DirectoryWatcher?
    /// Parsed token counts per log file, keyed by size and date so unchanged files are not read again.
    @ObservationIgnored private var fileCache: [String: CachedLog] = [:]
    @ObservationIgnored private let queue = DispatchQueue(label: "ai-usage", qos: .utility)
    @ObservationIgnored private var generation = 0
    /// One for each tool being read; cancelled when it is switched off, so a scan under way stops.
    @ObservationIgnored private var switches: [AITool: CancelFlag] = [:]

    /// Reads the switched-on tools, and nothing of the others.
    func refresh(_ tools: Set<AITool>) {
        generation += 1
        let mine = generation
        others = others.filter { tools.contains($0.key) }
        for (tool, flag) in switches where !tools.contains(tool) { flag.cancel(); switches[tool] = nil }
        for tool in tools where switches[tool] == nil { switches[tool] = CancelFlag() }
        let flags = switches
        if tools.contains(.claude) {
            claudeReader.onChange = { [weak self] in self?.readClaudeLimits() }
            readClaudeLimits()
            claudeReader.read()
            watcher = DirectoryWatcher(url: Paths.dataDir) { [weak self] in self?.readClaudeLimits() }
        } else {
            watcher = nil
            claudeReader.clear()
            claude = UsageSnapshot(); claudeTokens5h = nil; claudeTokens7d = nil; claudeConnected = false; forgetLogs()
        }
        if !tools.contains(.codex) { stopServer(); codex = UsageSnapshot(); serverSnapshot = nil }
        loading = (tools.contains(.claude) && claude.windows.isEmpty && claudeTokens7d == nil) || (tools.contains(.codex) && codex.windows.isEmpty)
        let limited = claudeHasLimits
        queue.async { [weak self] in
            guard let self else { return }
            // Switched off while this waited in the queue: not read at all.
            let on = tools.filter { flags[$0]?.cancelled == false }
            let tokens = on.contains(.claude) && !limited ? flags[.claude].flatMap(self.scanClaudeLogs) : nil
            let plan = on.contains(.claude) ? Self.claudePlan() : nil
            let logged = on.contains(.codex) ? Self.newestCodexLog() : nil
            var counted: [AITool: TokenUsage] = [:]
            for tool in on {
                guard let flag = flags[tool], !flag.cancelled else { continue }
                if let usage = autoreleasepool(invoking: { AIReaders.read(tool, cancelled: { flag.cancelled }) }), !flag.cancelled { counted[tool] = usage }
            }
            DispatchQueue.main.async {
                guard mine == self.generation else { return }
                self.loading = false
                if tools.contains(.claude) {
                    self.claude.plan = self.claudeReader.snapshot?.plan ?? plan
                    self.claudeTokens5h = tokens?.0
                    self.claudeTokens7d = tokens?.1
                    if tokens != nil { self.claude.updated = Date() }
                }
                if tools.contains(.codex) { self.codex = self.newer(logged, self.serverSnapshot) ?? UsageSnapshot() }
                self.others = counted
            }
        }
        if tools.contains(.codex) { readCodexServer() }
    }

    /// The tab closed: nothing stays watching or running.
    func close() {
        watcher = nil
        claudeReader.end()
        stopServer()
    }

    func clear() {
        generation += 1
        close()
        switches.values.forEach { $0.cancel() }
        switches = [:]
        forgetLogs()
        claudeReader.clear()
        claude = UsageSnapshot()
        codex = UsageSnapshot()
        claudeTokens5h = nil
        claudeTokens7d = nil
        others = [:]
    }

    /// The cache belongs to the scanning queue.
    private func forgetLogs() {
        queue.async { [weak self] in self?.fileCache = [:] }
    }

    private func newer(_ a: UsageSnapshot?, _ b: UsageSnapshot?) -> UsageSnapshot? {
        guard let a else { return b }
        guard let b else { return a }
        var best = (a.updated ?? .distantPast) > (b.updated ?? .distantPast) ? a : b
        best.plan = best.plan ?? a.plan ?? b.plan
        return best
    }

    private func readClaudeLimits() {
        let connector = ClaudeConnector.standard
        claudeConnected = connector.isConnected
        let url = connector.limits
        if claudeConnected, let data = try? Data(contentsOf: url) {
            claude.windows = UsageParsing.claudeLimits(data)
            claude.updated = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        } else {
            claude.windows = []
        }
        // Claude Code's direct answer, unless the status line brought something newer.
        if let direct = claudeReader.snapshot, !claudeHasLimits || (direct.updated ?? .distantPast) >= (claude.updated ?? .distantPast) {
            claude.windows = direct.windows.map { UsageParsing.expired($0, now: Date()) }
            claude.updated = direct.updated
            claude.plan = direct.plan ?? claude.plan
        }
    }

    /// Plan name from the two non-secret tier fields of ~/.claude.json. The file also holds account data,
    /// so it is never decoded: only those two values are cut out of it.
    static func claudePlan(_ data: Data) -> String? {
        let tier = (UsageParsing.field(named: "organizationRateLimitTier", in: data) ?? "") + " "
            + (UsageParsing.field(named: "organizationType", in: data) ?? "")
        if tier.contains("max_20x") { return "Max 20x" }
        if tier.contains("max_5x") { return "Max 5x" }
        if tier.contains("max") { return "Max" }
        if tier.contains("team") { return "Team" }
        if tier.contains("enterprise") { return "Enterprise" }
        if tier.contains("pro") { return "Pro" }
        return nil
    }

    static func claudePlan() -> String? {
        let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude.json")
        return autoreleasepool { (try? Data(contentsOf: url, options: .alwaysMapped)).flatMap(claudePlan) }
    }

    private func recentLogs(_ folder: String, since: Date) -> [(URL, Int, Date)] {
        let root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(folder)
        var found: [(URL, Int, Date)] = []
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys)
        while let url = walker?.nextObject() as? URL {
            autoreleasepool {
                if url.pathExtension == "jsonl", let v = try? url.resourceValues(forKeys: Set(keys)),
                   let date = v.contentModificationDate, date > since {
                    found.append((url, v.fileSize ?? 0, date))
                }
            }
        }
        return found
    }

    /// Hands over the complete lines after `offset` that contain `marker` (which must end in "{"),
    /// and returns the offset after the last complete line. The file is mapped, not loaded.
    static func forEachLine(_ url: URL, containing marker: Data, from offset: Int = 0, cancelled: () -> Bool = { false }, _ body: (Data) -> Void) -> Int {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), offset < data.count else { return offset }
        return data.withUnsafeBytes { bytes -> Int in
            marker.withUnsafeBytes { needle -> Int in
                guard let base = bytes.baseAddress, let want = needle.baseAddress, needle.count > 0 else { return offset }
                var end = bytes.count
                while end > offset && bytes[end - 1] != 10 { end -= 1 }
                var at = offset
                // memchr for the rare "{" then compare backwards: far faster than memmem on macOS.
                while at < end, !cancelled(), let hit = memchr(base + at, Int32(UInt8(ascii: "{")), end - at) {
                    let i = base.distance(to: UnsafeRawPointer(hit))
                    at = i + 1
                    let start = i - (needle.count - 1)
                    guard start >= offset, memcmp(base + start, want, needle.count) == 0 else { continue }
                    var from = start
                    while from > offset && bytes[from - 1] != 10 { from -= 1 }
                    guard let newline = memchr(base + i, 10, end - i) else { break }
                    let to = base.distance(to: UnsafeRawPointer(newline))
                    autoreleasepool { body(Data(bytes: base + from, count: to - from)) }
                    at = to + 1
                }
                return end
            }
        }
    }

    struct CachedLog: Codable, Equatable {
        var size: Int
        var date: Date
        var offset: Int
        var counts: [TokenCount]
    }

    /// Token counts of one log. Logs only grow, so a cached file is read from where it ended.
    static func readLog(_ url: URL, size: Int, date: Date, since: Date, cached: CachedLog?, cancelled: () -> Bool = { false }) -> CachedLog {
        if let cached, cached.size == size, abs(cached.date.timeIntervalSince(date)) < 0.001 { return cached }
        let resume = cached.flatMap { $0.size <= size ? $0 : nil }
        // A message is written several times while streaming; the last line wins.
        var byID: [String: TokenCount] = [:]
        var anonymous: [TokenCount] = []
        func take(_ count: TokenCount) {
            guard count.date > since else { return }
            if count.id.isEmpty { anonymous.append(count) } else { byID[count.id] = count }
        }
        resume?.counts.forEach(take)
        let offset = forEachLine(url, containing: Data("\"usage\":{".utf8), from: resume?.offset ?? 0, cancelled: cancelled) { line in
            if let count = UsageParsing.claudeTokens(line) { take(count) }
        }
        return CachedLog(size: size, date: date, offset: offset, counts: Array(byID.values) + anonymous)
    }

    private func scanClaudeLogs(_ flag: CancelFlag) -> (Int, Int)? {
        let now = Date()
        let week = now.addingTimeInterval(-7 * 86400), hours = now.addingTimeInterval(-5 * 3600)
        let files = recentLogs(".claude/projects", since: week)
        guard !files.isEmpty else { return nil }
        // Kept on disk (numbers and ids only) so that only new lines are read next time.
        let store = JSONStore<[String: CachedLog]>("claude-usage-cache")
        if fileCache.isEmpty { fileCache = store.load() ?? [:] }
        var seen = Set<String>()
        var five = 0, seven = 0
        var keep: [String: CachedLog] = [:]
        for (url, size, date) in files {
            if flag.cancelled { return nil }
            let started = DispatchTime.now().uptimeNanoseconds
            let cached = fileCache[url.path]
            let log = Self.readLog(url, size: size, date: date, since: week, cached: cached, cancelled: { flag.cancelled })
            keep[url.path] = log
            for c in log.counts where c.date > week {
                if !c.id.isEmpty && !seen.insert(c.id).inserted { continue }
                seven += c.tokens
                if c.date > hours { five += c.tokens }
            }
            // Spread the first pass out: rest as long as the file took.
            if log != cached { usleep(useconds_t(min(200_000, (DispatchTime.now().uptimeNanoseconds - started) / 1000))) }
        }
        // A file cut short by cancelling must not be remembered as read.
        if flag.cancelled { return nil }
        if keep != fileCache { store.save(keep) }
        fileCache = keep
        return (five, seven)
    }

    private static func newestCodexLog() -> UsageSnapshot? {
        let root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex/sessions")
        var files: [(URL, Date)] = []
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
        while let url = walker?.nextObject() as? URL {
            autoreleasepool {
                if url.pathExtension == "jsonl", let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                    files.append((url, date))
                }
            }
        }
        // Newest files first; only the tail of each is read.
        for (url, _) in files.sorted(by: { $0.1 > $1.1 }).prefix(8) {
            let found: UsageSnapshot? = autoreleasepool {
                guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
                defer { try? handle.close() }
                let end = (try? handle.seekToEnd()) ?? 0
                try? handle.seek(toOffset: end > 524_288 ? end - 524_288 : 0)
                guard let data = try? handle.readToEnd() else { return nil }
                for line in data.split(separator: 10).reversed() where line.range(of: Data("\"rate_limits\":{".utf8)) != nil {
                    if let snapshot = UsageParsing.codexLine(Data(line)) { return snapshot }
                }
                return nil
            }
            if let found { return found }
        }
        return nil
    }

    static let codexPath = "/Applications/ChatGPT.app/Contents/Resources/codex"

    /// Asks the Codex app server, at most every five minutes, and exits it right after.
    private func readCodexServer() {
        guard server == nil, Date().timeIntervalSince(lastServerRead) > 300,
              ProcessInfo.processInfo.environment["PAWISLAND_NO_CODEX_SERVER"] == nil,
              FileManager.default.isExecutableFile(atPath: Self.codexPath) else { return }
        lastServerRead = Date()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.codexPath)
        p.arguments = ["app-server"]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        var buffer = Data()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 10) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      (message["id"] as? NSNumber)?.intValue == 1 else { continue }
                let limits = (message["result"] as? [String: Any])?["rateLimits"] as? [String: Any]
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let limits {
                        let snapshot = UsageParsing.codexLimits(limits, at: Date())
                        if !snapshot.windows.isEmpty { self.serverSnapshot = snapshot; self.codex = snapshot }
                    }
                    self.stopServer()
                }
            }
            if buffer.count > 1_000_000 { buffer = Data() }
        }
        do { try p.run() } catch { return }
        server = p
        let messages = [
            #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"clientInfo":{"name":"pawisland","title":"Paw Island","version":"1.0"}}}"#,
            #"{"jsonrpc":"2.0","method":"initialized"}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"account/rateLimits/read"}"#]
        try? input.fileHandleForWriting.write(contentsOf: Data((messages.joined(separator: "\n") + "\n").utf8))
        serverTimeout = Delayed(12) { [weak self] in self?.stopServer() }
    }

    func stopServer() {
        serverTimeout = nil
        guard let p = server else { return }
        server = nil
        (p.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        try? (p.standardInput as? Pipe)?.fileHandleForWriting.close()
        if p.isRunning { p.terminate() }
    }

    func demo() {
        let now = Date()
        claude = UsageSnapshot(windows: [UsageWindow(label: "5 hours", percent: 86, resets: now.addingTimeInterval(79 * 60)),
                                         UsageWindow(label: "This week", percent: 41, resets: now.addingTimeInterval(1.2 * 86400))],
                               plan: "Max 5x", updated: now.addingTimeInterval(-130))
        claudeConnected = true
        codex = UsageSnapshot(windows: [UsageWindow(label: "5 hours", percent: 23, resets: now.addingTimeInterval(189 * 60)),
                                        UsageWindow(label: "This week", percent: 64, resets: now.addingTimeInterval(2.2 * 86400))],
                              plan: "Plus", updated: now.addingTimeInterval(-1500))
        others = [.opencode: TokenUsage(five: 182_000, seven: 2_400_000, costFive: 0.84, costSeven: 11.2, last: now),
                  .copilot: TokenUsage(status: .noSessions)]
    }
}

/// Set on the main thread, looked at by the scanning queue.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func cancel() { lock.lock(); value = true; lock.unlock() }
}
