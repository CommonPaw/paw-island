import AppKit
import Network

/// Built-in display brightness notifications (DisplayServices).
final class BrightnessMonitor {
    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias RegisterFn = @convention(c) (CGDirectDisplayID, UnsafeRawPointer, CFNotificationCallback) -> Int32
    private typealias UnregisterFn = @convention(c) (CGDirectDisplayID, UnsafeRawPointer) -> Int32

    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let handle, let s = dlsym(handle, name) else { return nil }
        return unsafeBitCast(s, to: T.self)
    }

    private static weak var current: BrightnessMonitor?
    private var display: CGDirectDisplayID = 0
    private var last: Float = 0
    private let onChange: (Double) -> Void

    init?(onChange: @escaping (Double) -> Void) {
        self.onChange = onChange
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(8, &ids, &count)
        guard let builtIn = ids.prefix(Int(count)).first(where: { CGDisplayIsBuiltin($0) != 0 }),
              let register = Self.symbol("DisplayServicesRegisterForBrightnessChangeNotifications", RegisterFn.self),
              let get = Self.symbol("DisplayServicesGetBrightness", GetFn.self) else { return nil }
        display = builtIn
        _ = get(display, &last)
        Self.current = self
        _ = register(display, Unmanaged.passUnretained(self).toOpaque(), { _, _, _, _, _ in
            DispatchQueue.main.async { BrightnessMonitor.current?.changed() }
        })
    }

    private func changed() {
        guard let get = Self.symbol("DisplayServicesGetBrightness", GetFn.self) else { return }
        var value: Float = 0
        _ = get(display, &value)
        let step = abs(value - last)
        last = value
        // Key presses move 1/16; the light sensor creeps in much smaller steps.
        if step > 0.03 { onChange(Double(value)) }
    }

    deinit {
        _ = Self.symbol("DisplayServicesUnregisterForBrightnessChangeNotifications", UnregisterFn.self)?(display, Unmanaged.passUnretained(self).toOpaque())
    }
}

/// There is no permission-free event for Caps Lock, so the flag is read at 2 Hz.
final class CapsLockMonitor {
    private var ticker: Ticker?
    private var on: Bool
    private let onChange: (Bool) -> Void

    static var isOn: Bool { CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift) }

    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        on = Self.isOn
        start()
    }

    private func start() {
        ticker = Ticker(every: 0.5, leeway: 0.2) { [weak self] in
            guard let self else { return }
            let now = Self.isOn
            if now != self.on { self.on = now; self.onChange(now) }
        }
    }

    func setPaused(_ paused: Bool) {
        if paused { ticker = nil } else if ticker == nil { on = Self.isOn; start() }
    }
}

final class ConnectivityMonitor {
    private let monitor = NWPathMonitor()
    private var online: Bool?
    private var pending: Delayed?

    init(onChange: @escaping (Bool, Bool) -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            let now = path.status == .satisfied
            let wifi = path.usesInterfaceType(.wifi)
            guard let self else { return }
            guard let before = self.online else { self.online = now; return }
            // Ignore brief flaps while networks switch.
            self.pending = Delayed(1.2) { [weak self] in
                guard let self, now != before else { return }
                self.online = now
                onChange(now, wifi)
            }
        }
        monitor.start(queue: .main)
    }

    deinit { monitor.cancel() }
}

/// A recorder being open, including macOS's own screenshot toolbar.
final class RecorderMonitor {
    static let recorders: Set<String> = [
        "com.apple.screencaptureui", "com.obsproject.obs-studio", "com.loom.desktop", "com.timpler.screenstudio",
        "net.telestream.screenflow10", "net.telestream.screenflow9", "com.wulkano.kap", "pl.maketheweb.cleanshotx",
        "com.techsmith.camtasia2023", "com.techsmith.camtasia2024", "com.screenium.screenium3", "com.cleanshot.CleanShot-X"]

    private var observation: NSKeyValueObservation?
    private var pending: Delayed?
    private var value = false
    private let onChange: (Bool) -> Void

    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        observation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { self?.check() }
        }
        check()
    }

    private func check() {
        let ids = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)).intersection(Self.recorders)
        let now = !ids.isEmpty
        if now == value { pending = nil; return }
        // The system UI also appears briefly for a plain screenshot.
        if now && ids == ["com.apple.screencaptureui"] {
            if pending == nil { pending = Delayed(6) { [weak self] in self?.pending = nil; self?.commit(true) } }
        } else {
            pending = nil
            commit(now)
        }
    }

    private func commit(_ now: Bool) {
        if now && !NSWorkspace.shared.runningApplications.contains(where: { Self.recorders.contains($0.bundleIdentifier ?? "") }) { return }
        value = now
        onChange(now)
    }
}

/// macOS only exposes Focus to apps with Full Disk Access; without it this stays off.
final class FocusMonitor {
    static var folder: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/DoNotDisturb/DB") }
    static var readable: Bool {
        guard let handle = FileHandle(forReadingAtPath: folder.appendingPathComponent("Assertions.json").path) else { return false }
        try? handle.close()
        return true
    }

    private var watcher: DirectoryWatcher?
    private var mode: String?
    private let onChange: (String, Bool) -> Void

    init(onChange: @escaping (String, Bool) -> Void) {
        self.onChange = onChange
        mode = Self.activeMode()
        watcher = DirectoryWatcher(url: Self.folder) { [weak self] in self?.check() }
    }

    private static func json(_ name: String) -> [[String: Any]] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return root["data"] as? [[String: Any]] ?? []
    }

    static func activeMode() -> String? {
        let records = json("Assertions.json").first?["storeAssertionRecords"] as? [[String: Any]]
        return (records?.first?["assertionDetails"] as? [String: Any])?["assertionDetailsModeIdentifier"] as? String
    }

    private static func symbol(for mode: String) -> String {
        let configurations = json("ModeConfigurations.json").first?["modeConfigurations"] as? [String: Any]
        let info = (configurations?[mode] as? [String: Any])?["mode"] as? [String: Any]
        return info?["symbolImageName"] as? String ?? "moon.fill"
    }

    private func check() {
        let now = Self.activeMode()
        guard now != mode else { return }
        let shown = now ?? mode ?? ""
        mode = now
        onChange(Self.symbol(for: shown), now != nil)
    }
}
