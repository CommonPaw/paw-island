import Foundation

/// Adds (and removes) a status line script to Claude Code's settings, only on the user's click.
struct ClaudeConnector {
    var settings: URL
    var support: URL

    static var standard: ClaudeConnector {
        let override = ProcessInfo.processInfo.environment["PAWISLAND_CLAUDE_SETTINGS"]
        let settings = override.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/settings.json")
        return ClaudeConnector(settings: settings, support: Paths.dataDir)
    }

    var script: URL { support.appendingPathComponent("claude-statusline.sh") }
    var previousCommand: URL { support.appendingPathComponent("claude-statusline-previous.sh") }
    var previousValue: URL { support.appendingPathComponent("claude-statusline-previous.json") }
    var limits: URL { support.appendingPathComponent("claude-limits.json") }

    private static func quoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private var command: String { "/bin/sh " + Self.quoted(script.path) }

    /// The real file behind `settings`, which dotfile setups make a symlink.
    private var target: URL { settings.resolvingSymlinksInPath() }

    /// The current text of the settings, with its members located. Refuses anything it cannot edit safely.
    private func readSettings() throws -> (data: Data, members: JSONMembers) {
        var data = Data("{}\n".utf8)
        if FileManager.default.fileExists(atPath: target.path) {
            let read = try Data(contentsOf: target)
            if !read.allSatisfy({ $0 == 32 || $0 == 10 }) { data = read }
        }
        guard let members = JSONMembers(data), members.indices("statusLine").count <= 1 else {
            throw ConnectorError("settings.json is not plain JSON this app can edit safely, so it was left untouched.")
        }
        return (data, members)
    }

    private func writeSettings(_ data: Data) throws {
        guard JSONMembers(data) != nil else { throw ConnectorError("The edited settings.json would be invalid, so nothing was written.") }
        let mode = ((try? FileManager.default.attributesOfItem(atPath: target.path))?[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o600
        try secureWrite(data, to: target, mode: mode_t(mode))
    }

    private static func statusLine(in data: Data, _ members: JSONMembers) -> Data? {
        guard let i = members.indices("statusLine").first else { return nil }
        let range = members.members[i].value
        return data.subdata(in: data.startIndex + range.lowerBound..<data.startIndex + range.upperBound)
    }

    private func isOurs(_ value: Data?) -> Bool {
        guard let value, let line = try? JSONSerialization.jsonObject(with: value, options: .fragmentsAllowed) as? [String: Any] else { return false }
        return line["command"] as? String == command
    }

    var isConnected: Bool {
        guard let current = try? readSettings() else { return false }
        return isOurs(Self.statusLine(in: current.data, current.members))
    }

    private static let backupPrefix = "settings.json.pawisland-backup-"

    /// The newest backup that predates our status line.
    private func backupBeforeConnect() -> (data: Data, members: JSONMembers)? {
        let folder = settings.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names.filter({ $0.hasPrefix(Self.backupPrefix) }).sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }) {
            if let data = try? Data(contentsOf: folder.appendingPathComponent(name)), let members = JSONMembers(data),
               !isOurs(Self.statusLine(in: data, members)) {
                return (data, members)
            }
        }
        return nil
    }

    func connect() throws {
        if isConnected { return }
        let current = try readSettings()
        let fm = FileManager.default
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        if fm.fileExists(atPath: target.path) {
            // A real copy (not of the symlink), with the same permissions.
            let backup = freeURL(settings.deletingLastPathComponent()
                .appendingPathComponent("\(Self.backupPrefix)\(Int(Date().timeIntervalSince1970))"))
            try fm.copyItem(at: target, to: backup)
        }
        try? fm.removeItem(at: previousCommand)
        let old = Self.statusLine(in: current.data, current.members)
        // An empty file records "there was no status line", which differs from having lost the record.
        try secureWrite(old ?? Data(), to: previousValue)
        var line: [String: Any] = [:]
        if let old, let object = try? JSONSerialization.jsonObject(with: old, options: .fragmentsAllowed) as? [String: Any] {
            line = object
            if let previous = object["command"] as? String, !previous.isEmpty {
                try secureWrite(Data((previous + "\n").utf8), to: previousCommand)
            }
        }
        let body = """
        #!/bin/sh
        # Installed by Paw Island. Keeps only the rate limit numbers, then runs your previous status line.
        input=$(cat)
        printf '%s' "$input" | (umask 077; /usr/bin/perl -MJSON::PP -e '
          my $j = eval { decode_json(do { local $/; <STDIN> }) };
          exit 0 unless ref $j eq "HASH" && ref $j->{rate_limits} eq "HASH";
          my $tmp = "$ARGV[0].$$";
          open(my $f, ">", $tmp) or exit 0;
          print $f encode_json($j->{rate_limits});
          close $f;
          rename $tmp, $ARGV[0];
        ' \(Self.quoted(limits.path))) 2>/dev/null
        previous=\(Self.quoted(previousCommand.path))
        if [ -s "$previous" ]; then printf '%s' "$input" | /bin/sh "$previous"; fi

        """
        try secureWrite(Data(body.utf8), to: script, mode: 0o700)
        line["type"] = "command"
        line["command"] = command
        let value = try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes])
        try writeSettings(current.members.setting("statusLine", to: value, in: current.data))
    }

    func disconnect() throws {
        let current = try readSettings()
        let fm = FileManager.default
        if isOurs(Self.statusLine(in: current.data, current.members)) {
            let old: Data?
            if let saved = try? Data(contentsOf: previousValue) {
                old = saved.isEmpty ? nil : saved
            } else if let backup = backupBeforeConnect() {
                old = Self.statusLine(in: backup.data, backup.members)
            } else {
                throw ConnectorError("The record of your previous status line is gone and there is no backup, so settings.json was left untouched. Edit \"statusLine\" by hand.")
            }
            try writeSettings(old.map { current.members.setting("statusLine", to: $0, in: current.data) }
                              ?? current.members.removing("statusLine", from: current.data))
        }
        for url in [script, previousCommand, previousValue, limits] { try? fm.removeItem(at: url) }
    }
}

struct ConnectorError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
