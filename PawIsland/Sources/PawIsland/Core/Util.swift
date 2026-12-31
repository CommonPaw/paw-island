import AppKit
import SwiftUI

/// Main-queue timer with tolerance; cancels itself when released.
final class Ticker {
    private var source: DispatchSourceTimer?

    init(every interval: TimeInterval, leeway: TimeInterval? = nil, _ handler: @escaping () -> Void) {
        let s = DispatchSource.makeTimerSource(queue: .main)
        let lee = leeway ?? interval * 0.2
        s.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(Int(lee * 1000)))
        s.setEventHandler(handler: handler)
        s.resume()
        source = s
    }

    func cancel() { source?.cancel(); source = nil }
    deinit { cancel() }
}

/// One-shot main-queue work that is cancelled when released or replaced.
final class Delayed {
    private var item: DispatchWorkItem?

    init(_ delay: TimeInterval, _ handler: @escaping () -> Void) {
        let i = DispatchWorkItem(block: handler)
        item = i
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay), execute: i)
    }

    func cancel() { item?.cancel(); item = nil }
    deinit { item?.cancel() }
}

enum Format {
    /// `Int(_:)` traps on NaN, infinity and huge values, which files and other apps can hand us.
    static func int(_ value: Double) -> Int { value.isFinite ? Int(min(max(value, -1e12), 1e12)) : 0 }

    static func clock(_ seconds: Double) -> String {
        let s = max(0, int(seconds.rounded()))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "h:mm"
        return f
    }()

    static func time(_ date: Date) -> String { Bounds.date(date) ? timeFormatter.string(from: date) : "--:--" }

    static func bytes(_ n: Int64) -> String {
        if n < 1000 { return "\(n) B" }
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(n) / 1000, i = 0
        while value >= 1000 && i < units.count - 1 { value /= 1000; i += 1 }
        return value >= 100 || i == 0 ? String(format: "%.0f %@", value, units[i]) : String(format: "%.1f %@", value, units[i])
    }

    static func duration(_ seconds: Double) -> String {
        let s = max(0, int(seconds.rounded()))
        if s < 60 { return "\(s) s" }
        let m = s / 60
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) hr" : "\(m / 60) hr \(m % 60) min"
    }

    static func ago(_ date: Date, now: Date = Date()) -> String {
        let s = now.timeIntervalSince(date)
        if !s.isFinite || s < 60 { return "now" }
        if s < 3600 { return "\(int(s / 60)) min ago" }
        if s < 86400 { return "\(int(s / 3600)) hr ago" }
        return "\(int(s / 86400)) d ago"
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
    static let islandBlue = Color(hex: 0x2F6BE0)
    static let islandGreen = Color(hex: 0x66D36E)
    static let islandOrange = Color(hex: 0xF0A23C)
    static let islandYellow = Color(hex: 0xF5C560)
    static let islandRed = Color(hex: 0xE5645C)
    static let card = Color.white.opacity(0.075)
    static let dim = Color.white.opacity(0.5)
}

/// Runs a tool and returns its standard output (call off the main thread).
func runTool(_ path: String, _ args: [String], cwd: URL? = nil) -> (status: Int32, output: Data) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.currentDirectoryURL = cwd
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, Data()) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, data)
}

func openSettingsPane(_ pane: String) {
    if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
}

/// "report.pdf" -> "report 2.pdf" until the name is free.
func freeURL(_ url: URL) -> URL {
    let fm = FileManager.default
    if !fm.fileExists(atPath: url.path) { return url }
    let ext = url.pathExtension
    let base = url.deletingPathExtension().lastPathComponent
    let dir = url.deletingLastPathComponent()
    var n = 2
    while true {
        var candidate = dir.appendingPathComponent("\(base) \(n)")
        if !ext.isEmpty { candidate.appendPathExtension(ext) }
        if !fm.fileExists(atPath: candidate.path) { return candidate }
        n += 1
    }
}
