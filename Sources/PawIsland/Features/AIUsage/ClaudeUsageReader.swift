import Foundation
import Observation

/// Asks the installed Claude Code for the plan's limits, the way its own `/usage` does: no terminal, no message
/// sent, nothing spent. Claude Code uses its own sign-in; we never see it. One short process, only for the open tab.
@Observable
final class ClaudeUsageReader {
    enum State: Equatable { case unknown, missing, signedOut, signingIn, failed, ok }
    private(set) var state = State.unknown
    @ObservationIgnored private(set) var snapshot: UsageSnapshot?
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var timeout: Delayed?
    @ObservationIgnored private var login: Process?
    @ObservationIgnored private var loginTimeout: Delayed?
    @ObservationIgnored private var lastRead = Date.distantPast

    // MARK: Pure parts

    /// The reply to `get_usage`: a snapshot, or why there is none.
    static func parse(_ line: Data, now: Date = Date()) -> (State, UsageSnapshot?)? {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              message["type"] as? String == "control_response",
              let outer = message["response"] as? [String: Any], outer["request_id"] as? String == "usage" else { return nil }
        guard outer["subtype"] as? String == "success", let reply = outer["response"] as? [String: Any] else { return (.failed, nil) }
        let plan = reply["subscription_type"] as? String
        guard let limits = reply["rate_limits"] as? [String: Any] else { return (plan == nil ? .signedOut : .failed, nil) }
        var snapshot = UsageSnapshot(plan: plan?.capitalized, updated: now)
        for (key, label) in [("five_hour", "5 hours"), ("seven_day", "This week")] {
            guard let w = limits[key] as? [String: Any], let used = (w["utilization"] as? NSNumber)?.doubleValue else { continue }
            snapshot.windows.append(UsageParsing.expired(UsageWindow(label: label, percent: used, resets: UsageParsing.date(w["resets_at"])), now: now))
        }
        return snapshot.windows.isEmpty ? (.failed, nil) : (.ok, snapshot)
    }

    static func newest(_ found: [(version: String, path: String)]) -> String? {
        found.max { $0.version.compare($1.version, options: .numeric) == .orderedAscending }?.path
    }

    // MARK: Claude Code

    /// The newest Claude Code here: the one inside the Claude app's data, or the user's own.
    static func program() -> String? {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["PAWISLAND_CLAUDE_BIN"] { return path.isEmpty ? nil : path }
        if environment["PAWISLAND_NO_CODEX_SERVER"] != nil { return nil }
        let fm = FileManager.default, home = NSHomeDirectory()
        var found: [(version: String, path: String)] = []
        let root = home + "/Library/Application Support/Claude/claude-code"
        for version in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where version.first?.isNumber == true {
            let folder = root + "/" + version
            for inner in [""] + ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).map({ "/" + $0 }) {
                let path = folder + inner + "/claude.app/Contents/MacOS/claude"
                if fm.isExecutableFile(atPath: path) { found.append((version, path)) }
            }
        }
        for path in [home + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"] where fm.isExecutableFile(atPath: path) {
            let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().lastPathComponent
            found.append((real.first?.isNumber == true ? real : "0", path))
        }
        return newest(found)
    }

    private static func command(_ path: String, _ arguments: [String]) -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        // An empty folder of our own: no project is looked at.
        let folder = Paths.dataDir.appendingPathComponent("run", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        p.currentDirectoryURL = folder
        p.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC") }
        p.standardError = FileHandle.nullDevice
        return p
    }

    /// At most every two minutes unless forced.
    func read(force: Bool = false) {
        guard process == nil, login == nil, force || Date().timeIntervalSince(lastRead) > 120 else { return }
        lastRead = Date()
        guard let path = Self.program() else { state = .missing; return }
        // No settings, hooks, tools or servers of the user's take part, and no session is saved.
        let p = Self.command(path, ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                                    "--no-session-persistence", "--strict-mcp-config", "--setting-sources", "", "--tools", ""])
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        var buffer = Data()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                DispatchQueue.main.async { self?.finish(p, (.failed, nil)) }
                return
            }
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 10) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                if let result = Self.parse(line) { DispatchQueue.main.async { self?.finish(p, result) } }
            }
            if buffer.count > 4_000_000 { buffer = Data() }
        }
        do { try p.run() } catch { state = .failed; return }
        process = p
        let requests = [#"{"type":"control_request","request_id":"start","request":{"subtype":"initialize"}}"#,
                        #"{"type":"control_request","request_id":"usage","request":{"subtype":"get_usage","skip_behaviors":true}}"#]
        try? input.fileHandleForWriting.write(contentsOf: Data((requests.joined(separator: "\n") + "\n").utf8))
        timeout = Delayed(20) { [weak self] in self?.finish(p, (.failed, nil)) }
    }

    private func finish(_ p: Process, _ result: (State, UsageSnapshot?)) {
        guard p === process else { return }
        end()
        state = result.0
        // After a failure the last numbers stay, with their age.
        if result.0 != .failed { snapshot = result.1 }
        onChange?()
    }

    /// Ends a reading under way.
    func end() {
        timeout = nil
        guard let p = process else { return }
        process = nil
        Self.stop(p)
    }

    private static func stop(_ p: Process) {
        (p.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        try? (p.standardInput as? Pipe)?.fileHandleForWriting.close()
        if p.isRunning { p.terminate() }
    }

    // MARK: Sign-in

    /// Claude Code's own sign-in: it opens the browser and keeps the result itself. Only from the button.
    func signIn() {
        guard login == nil, let path = Self.program() else { return }
        end()
        let p = Self.command(path, ["auth", "login", "--claudeai"])
        p.standardInput = Pipe()
        p.standardOutput = FileHandle.nullDevice
        p.terminationHandler = { [weak self] done in DispatchQueue.main.async { self?.signInEnded(done) } }
        do { try p.run() } catch { state = .failed; return }
        login = p
        state = .signingIn
        loginTimeout = Delayed(600) { [weak self] in self?.cancelSignIn() }
    }

    func cancelSignIn() {
        guard let p = login else { return }
        login = nil
        loginTimeout = nil
        Self.stop(p)
        state = .signedOut
    }

    private func signInEnded(_ p: Process) {
        guard p === login else { return }
        login = nil
        loginTimeout = nil
        state = .unknown
        read(force: true)
    }

    func clear() {
        end()
        cancelSignIn()
        snapshot = nil
        state = .unknown
        lastRead = .distantPast
    }
}
