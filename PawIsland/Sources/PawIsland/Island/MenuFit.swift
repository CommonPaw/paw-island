import AppKit
import Observation

/// Whether the closed island fits between the front app's menus and the status items. Pure.
enum MenuFit {
    static let gap: CGFloat = 8

    /// The free span around `center`: from the right end of what is on its left to the left end of what is on its right.
    static func room(_ obstacles: [CGRect], center: CGFloat) -> (left: CGFloat, right: CGFloat) {
        var left = -CGFloat.infinity, right = CGFloat.infinity
        for r in obstacles where r.width > 0 {
            if r.midX < center { left = max(left, r.maxX) } else { right = min(right, r.minX) }
        }
        return (left, right)
    }

    /// An island `width` wide centred on `center` keeps the gap on both sides.
    static func fits(width: CGFloat, center: CGFloat, obstacles: [CGRect]) -> Bool {
        let room = room(obstacles, center: center)
        return center - width / 2 >= room.left + gap && center + width / 2 <= room.right - gap
    }

    /// A live activity that went below for lack of room comes back up only with this much to spare:
    /// its text grows and shrinks as it counts, and it must not hop between the two places.
    static let spare: CGFloat = 32

    /// A live island shrinks at once when an app comes forward; one that is closing always animates.
    static func shrinksAtOnce(activated: Bool, isOpen: Bool, closing: Bool, from: CGFloat, to: CGFloat) -> Bool {
        activated && !isOpen && !closing && to < from
    }

    /// While the menus are unknown only the notch's own width is safe, which the row under it keeps to.
    /// During the first moment stay as before, so that a quick answer does not make the row flash.
    static func stacksWhileUnknown(below: Bool, waiting: Bool, stacked: Bool) -> Bool { below && (!waiting || stacked) }
}

/// The last menus seen for each app, so that going back to one needs no waiting. Pure.
struct MenuMemory {
    static let limit = 16
    private var cache: [pid_t: [CGRect]] = [:]
    private var order: [pid_t] = []

    var count: Int { cache.count }
    func menus(of pid: pid_t) -> [CGRect]? { cache[pid] }

    mutating func store(_ menus: [CGRect], for pid: pid_t) {
        guard !menus.isEmpty else { return }
        order.removeAll { $0 == pid }
        order.append(pid)
        cache[pid] = menus
        while order.count > Self.limit { cache.removeValue(forKey: order.removeFirst()) }
    }

    mutating func forget(_ pid: pid_t) {
        order.removeAll { $0 == pid }
        cache.removeValue(forKey: pid)
    }

    mutating func clear() { cache = [:]; order = [] }

    /// Frames of an app that has not laid its menu bar out yet are all empty: that is "not known", not "no menus".
    static func usable(_ frames: [CGRect]) -> [CGRect]? {
        let real = frames.filter { $0.width > 0 && $0.height > 0 }
        return real.isEmpty && !frames.isEmpty ? nil : real
    }

    /// What is in the way, or nil while the menus are not known. Without Accessibility they can never be,
    /// so only the status items count then.
    static func obstacles(menus: [CGRect]?, status: [CGRect], trusted: Bool) -> [CGRect]? {
        guard trusted else { return status }
        return menus.map { status + $0 }
    }
}

/// Where the front app's menus and the status items are. Measured when an app comes forward
/// (and twice more, as menus load late), never on a timer.
@Observable
final class MenuWatcher {
    /// Frames in Core Graphics coordinates (origin at the top left of the main display);
    /// nil while the front app's menus are not known, when the island keeps to the notch.
    private(set) var obstacles: [CGRect]? = []

    /// An app just came forward and has not been asked yet. Usually over within some 40 ms.
    private(set) var waiting = false

    /// The last change came with an app coming forward: the island gets out of the way without animating.
    /// Counts such changes, so that each island acts on every one of them once.
    @ObservationIgnored private(set) var activations = 0
    /// Test runs can act as if this app were in front, without activating anything.
    @ObservationIgnored var debugFront: pid_t? { didSet { if debugFront != nil { changed() } } }

    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var later: [Delayed] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var memory = MenuMemory()
    @ObservationIgnored private(set) var front: pid_t?
    @ObservationIgnored private var measuredAt = Date.distantPast
    @ObservationIgnored private let queue = DispatchQueue(label: "menus", qos: .userInitiated)

    static var trusted: Bool { AXIsProcessTrusted() }

    /// Asks macOS to show its Accessibility prompt; only ever from a button.
    static func requestAccess() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Test runs can name the free span as "left,right" x positions instead of measuring.
    private static let injected: [CGRect]? = ProcessInfo.processInfo.environment["PAWISLAND_MENU_EDGES"].flatMap { value in
        let parts = value.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 2 else { return nil }
        return [CGRect(x: 0, y: 0, width: parts[0], height: 24), CGRect(x: parts[1], y: 0, width: 40, height: 24)]
    }

    func setEnabled(_ on: Bool) {
        if on, observers.isEmpty {
            func watch(_ center: NotificationCenter, _ name: Notification.Name, _ body: @escaping (MenuWatcher, Notification) -> Void) {
                observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    if let self { body(self, note) }
                }))
            }
            let workspace = NSWorkspace.shared.notificationCenter
            watch(workspace, NSWorkspace.didActivateApplicationNotification) { me, _ in me.changed() }
            watch(workspace, NSWorkspace.activeSpaceDidChangeNotification) { me, _ in me.changed() }
            watch(workspace, NSWorkspace.didTerminateApplicationNotification) { me, note in
                if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { me.memory.forget(app.processIdentifier) }
            }
            watch(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) { me, _ in me.memory.clear(); me.changed() }
            // Sent when Accessibility permissions change.
            watch(DistributedNotificationCenter.default(), Notification.Name("com.apple.accessibility.api")) { me, _ in me.memory.clear(); me.changed() }
            changed()
        } else if !on, !observers.isEmpty {
            observers.forEach { $0.0.removeObserver($0.1) }
            observers = []
            later = []
            generation += 1
            memory.clear()
            front = nil
            obstacles = []
        }
    }

    /// The app whose menus are on screen. An accessory app (ours too) leaves the previous app's menu bar there.
    private func menuOwner() -> pid_t? {
        if let debugFront { return debugFront }
        let workspace = NSWorkspace.shared
        var app = workspace.frontmostApplication
        if app == nil || app?.activationPolicy != .regular { app = workspace.menuBarOwningApplication ?? app }
        guard let app else { return nil }
        return app == .current ? front : app.processIdentifier
    }

    private func publish(_ found: [CGRect]?, activation: Bool) {
        guard obstacles != found else { return }
        if activation { activations += 1 }
        obstacles = found
        DebugFlags.note("menus " + (found.map { $0.sorted { $0.minX < $1.minX }.map { "\(Int($0.minX))-\(Int($0.maxX))" }.joined(separator: " ") } ?? "unknown"))
    }

    /// What is known right now, without asking the app: the status items and the remembered menus.
    private func publishKnown(activation: Bool) {
        let trusted = Self.trusted
        publish(MenuMemory.obstacles(menus: front.flatMap(memory.menus), status: Self.statusItems(), trusted: trusted), activation: activation)
    }

    private func changed() {
        if Self.injected == nil {
            front = menuOwner()
            waiting = true
            publishKnown(activation: true)
        }
        measure(final: false)
        later = [Delayed(0.5) { [weak self] in self?.measure(final: false) }, Delayed(2) { [weak self] in self?.measure() }]
        // Heavy apps can take much longer to answer. Nothing announces that, so ask a few more times, and only while unknown.
        later += [5.0, 10, 20, 40].map { delay in
            Delayed(delay) { [weak self] in if let self, self.obstacles == nil { self.measure() } }
        }
    }

    /// Looks again if the last look is old: status items come and go without any app being activated.
    func refreshIfStale() {
        guard !observers.isEmpty, Self.injected == nil, Date().timeIntervalSince(measuredAt) > 3 else { return }
        publishKnown(activation: false)
        measure()
    }

    /// Reads off the main thread; a hung app cannot stall us beyond about a second.
    /// An app that has only just come forward may not have its menus yet; until the last look at it,
    /// an empty answer counts as none.
    func measure(final: Bool = true) {
        guard !observers.isEmpty else { return }
        if let injected = Self.injected {
            publish(injected, activation: false)
            return
        }
        generation += 1
        let mine = generation
        measuredAt = Date()
        front = menuOwner()
        let pid = front
        queue.async { [weak self] in
            let menus = pid.flatMap(Self.menus)
            let status = Self.statusItems()
            DispatchQueue.main.async {
                guard let self, mine == self.generation else { return }
                var current = menus
                if !final && current?.isEmpty == true { current = nil }
                if let current, let pid { self.memory.store(current, for: pid) }
                if current == nil { current = pid.flatMap(self.memory.menus) }
                self.publish(MenuMemory.obstacles(menus: current, status: status, trusted: Self.trusted), activation: false)
                if self.waiting { self.waiting = false }
            }
        }
    }

    /// Frames of the menu titles. Empty means the app has none; nil means it did not say (hung or not ready).
    private static func menus(of pid: pid_t) -> [CGRect]? {
        guard trusted else { return [] }
        // Every message is limited, and so is the whole look.
        let each: Float = 0.25, deadline = Date().addingTimeInterval(1 - Double(each))
        var failure = AXError.success
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            guard Date() < deadline else { failure = .cannotComplete; return nil }
            AXUIElementSetMessagingTimeout(element, each)
            var value: CFTypeRef?
            failure = AXUIElementCopyAttributeValue(element, name as CFString, &value)
            return failure == .success ? value : nil
        }
        guard let bar = attribute(AXUIElementCreateApplication(pid), "AXMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID() else {
            return failure == .noValue || failure == .attributeUnsupported ? [] : nil
        }
        guard let items = attribute(bar as! AXUIElement, "AXChildren") as? [AXUIElement] else { return nil }
        var frames: [CGRect] = []
        for item in items.prefix(40) {
            guard let value = attribute(item, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else {
                // One odd item must not leave the whole app unknown; an app that stopped answering does.
                if failure == .cannotComplete { return nil }
                continue
            }
            var rect = CGRect.zero
            if AXValueGetValue(value as! AXValue, .cgRect, &rect) { frames.append(rect) }
        }
        return frames.isEmpty && !items.isEmpty ? nil : MenuMemory.usable(frames)
    }

    /// Status item windows: their frames need no permission.
    private static func statusItems() -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let level = Int(CGWindowLevelForKey(.statusWindow))
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == level,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.height <= 40, rect.width < 600 else { return nil }
            return rect
        }
    }

    /// Obstacles in the menu bar of one screen, in that screen's x coordinates (AppKit's); nil while not known.
    func obstacles(on screen: NSScreen, main: NSScreen?) -> [CGRect]? {
        guard let obstacles else { return nil }
        let top = (main?.frame.maxY ?? screen.frame.maxY) - screen.frame.maxY
        let frame = screen.frame
        return obstacles.filter { $0.minY >= top - 2 && $0.minY < top + 40 && $0.midX >= frame.minX && $0.midX < frame.maxX }
    }
}
