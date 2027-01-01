import AppKit
import PawKit
import SwiftUI

struct NotchGeometry: Equatable {
    var notch: CGSize
    var centerX: CGFloat
    var top: CGFloat
    var hasNotch: Bool

    /// Test runs can hang their island lower, out of the way of one already on screen.
    private static let drop = CGFloat(Double(ProcessInfo.processInfo.environment["PAWISLAND_TEST_DROP"] ?? "") ?? 0)

    static func of(_ screen: NSScreen) -> NotchGeometry {
        var geometry = measure(screen)
        geometry.top -= drop
        return geometry
    }

    private static func measure(_ screen: NSScreen) -> NotchGeometry {
        let frame = screen.frame
        if screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let width = frame.width - left.width - right.width
            return NotchGeometry(notch: CGSize(width: width, height: screen.safeAreaInsets.top),
                                 centerX: frame.minX + left.width + width / 2, top: frame.maxY, hasNotch: true)
        }
        // No notch: a small pill at the top centre.
        return NotchGeometry(notch: CGSize(width: 130, height: 24), centerX: frame.midX, top: frame.maxY, hasNotch: false)
    }
}

/// One island on one screen: window, hover, open and close.
final class IslandController: @unchecked Sendable {
    let screen: NSScreen
    let panel = IslandPanel()
    let state = IslandState()
    private let model: AppModel
    private weak var manager: IslandManager?
    private let content = IslandContentView(frame: .zero)
    private var host: NSView?
    private var geometry: NotchGeometry
    private var openDelay: Delayed?
    private var closeDelay: Delayed?
    private var settle: Delayed?
    /// The last change of front app this island has dealt with.
    private var seenActivations = 0
    /// The closing animation is running.
    private var closing = false
    /// The live activity that had no room beside the notch, and the app whose menus were in its way.
    private var crowded: (kind: String, front: pid_t?)?
    private var monitors: [Any] = []
    private var escape: HotKey?
    private var openedByPointer = false
    private var pointerWasInside = false
    /// Set by an explicit close under the pointer: hover must not reopen until it has left.
    private var awaitingExit = false
    private var observing = false
    private var liveWidth: CGFloat = 0

    var isOpen: Bool { state.isOpen }

    /// A pinned terminal only holds the island while the Terminal tab is showing.
    private var reasonsToStay: Set<IslandHolds.Reason> {
        var reasons = IslandHolds.shared.active
        if state.tab != .terminal { reasons.remove(.terminalPin) }
        return reasons
    }

    init(screen: NSScreen, model: AppModel, manager: IslandManager) {
        self.screen = screen
        self.model = model
        self.manager = manager
        geometry = NotchGeometry.of(screen)
        state.notch = geometry.notch
        state.hasNotch = geometry.hasNotch

        var actions = IslandActions()
        actions.select = { [weak self] in self?.select($0) }
        actions.tap = { [weak self] in if !DebugFlags.ignorePointer { self?.open(byPointer: true) } }
        actions.settings = { [weak manager] in manager?.showSettings() }
        actions.close = { [weak self] in self?.close(explicit: true) }

        let hosting = FirstMouseHostingView(rootView: IslandView(model: model, state: state, actions: actions))
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        hosting.autoresizingMask = []
        content.addSubview(hosting)
        host = hosting
        panel.contentView = content

        content.onEnter = { [weak self] in self?.pointerEntered() }
        content.onExit = { [weak self] in self?.pointerExited() }
        content.onDragEnter = { [weak self] in self?.dragEntered() ?? false }
        content.onDragExit = { [weak self] in IslandHolds.shared.end(.dragIn); self?.scheduleClose() }
        content.onDrop = { [weak self] urls in
            guard let self, self.model.has(.shelf), !urls.isEmpty else { return false }
            let added = self.model.shelf.add(urls)
            DebugFlags.note("drop \(urls.count) added \(added)")
            return true
        }
        panel.onKeyChange = { [weak self] key in DebugFlags.note("panel key=\(key)"); self?.keyboardChanged(key) }

        observing = true
        relayout(animated: false)
        setHidden(StillSpace.screenLocked)
        StillSpace.shared.add(panel)
        observe()
    }

    func tearDown() {
        observing = false
        if isOpen { close() }
        openDelay = nil; closeDelay = nil; settle = nil
        panel.onKeyChange = nil
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    /// The island must never show on the lock screen.
    func setHidden(_ hidden: Bool) {
        if hidden {
            if isOpen { close() }
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardless()
            StillSpace.shared.add(panel)
        }
    }

    // MARK: layout

    /// Re-runs when anything that changes the closed island's shape changes.
    private func observe() {
        guard observing else { return }
        withObservationTracking {
            _ = LiveContent.compose(model)
            _ = model.menus.obstacles
            _ = model.menus.waiting
            _ = model.prefs.menuSpace
            _ = model.prefs.apps
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.observing else { return }
                self.relayout(animated: true)
                self.observe()
            }
        }
    }

    private func target() -> (size: CGSize, flare: CGFloat, radius: CGFloat, live: LiveContent) {
        if state.isOpen {
            return (IslandMetrics.openSize(state.tab), IslandMetrics.openFlare, IslandMetrics.openRadius, state.live)
        }
        var live = LiveContent.compose(model)
        if live.isEmpty { return (geometry.notch, 0, 10, live) }
        let flare: CGFloat = 7
        let wings = geometry.notch.width + live.wing * 2 + flare * 2
        var width = wings
        if let line = live.below {
            let text = (line as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .semibold)]).width
            width = max(wings, min(520, ceil(text) + 36) + flare * 2)
        }
        func stacked() -> (size: CGSize, flare: CGFloat, radius: CGFloat, live: LiveContent) {
            live.below = nil
            live.stacked = true
            return (CGSize(width: geometry.notch.width, height: geometry.notch.height + ClosedContent.stackedRow), 0, 12, live)
        }
        // Until the front app's menus are known, the notch's width is all that is certain not to cover one.
        guard let obstacles = model.menus.obstacles(on: screen, main: NSScreen.screens.first) else {
            return MenuFit.stacksWhileUnknown(below: model.prefs.menuSpace == .below, waiting: model.menus.waiting, stacked: state.live.stacked)
                ? stacked() : (geometry.notch, 0, 10, LiveContent())
        }
        let was = live.kind != nil && crowded?.kind == live.kind && crowded?.front == model.menus.front
        let spare = was ? MenuFit.spare : 0
        func fits(_ w: CGFloat) -> Bool { MenuFit.fits(width: w + spare, center: geometry.centerX, obstacles: obstacles) }
        if !fits(width) {
            if live.below != nil && fits(wings) {
                live.below = nil
                width = wings
            } else if model.prefs.menuSpace == .below {
                return stacked()
            } else {
                return (geometry.notch, 0, 10, LiveContent())
            }
        }
        let height = geometry.notch.height + (live.below == nil ? 0 : 22)
        return (CGSize(width: width, height: height), flare, live.below == nil ? 10 : 14, live)
    }

    private func frame(for size: CGSize) -> NSRect {
        let width = ceil(size.width), height = ceil(size.height)
        return NSRect(x: (geometry.centerX - width / 2).rounded(), y: geometry.top - height, width: width, height: height)
    }

    /// Resizes the window while the drawing stays put on screen. The hosting view keeps one size, centred on
    /// the notch: if it followed the window, SwiftUI would animate that shift too and the island would
    /// grow from the left instead of from its centre.
    private func place(_ frame: NSRect) {
        let canvas = CGSize(width: IslandMetrics.openWidth, height: IslandMetrics.openSize(.terminal).height)
        panel.setFrame(frame, display: false)
        host?.frame = NSRect(x: geometry.centerX - canvas.width / 2 - frame.minX, y: frame.height - canvas.height,
                             width: canvas.width, height: canvas.height)
        panel.displayIfNeeded()
    }

    func relayout(animated: Bool) {
        let activated = model.menus.activations != seenActivations
        seenActivations = model.menus.activations
        // A new live width must be checked against menus and status items that are still current.
        if !state.isOpen {
            let wanted = LiveContent.compose(model)
            let width = wanted.wing + (wanted.below == nil ? 0 : 1)
            if width != liveWidth {
                liveWidth = width
                if width > 0 { model.menus.refreshIfStale() }
            }
        }
        let goal = target()
        if !state.isOpen, let kind = goal.live.kind {
            crowded = goal.live.stacked && model.menus.obstacles != nil ? (kind, model.menus.front) : nil
        }
        if goal.live != state.live && !state.isOpen { DebugFlags.note("live \(goal.live.left) | \(goal.live.right)") }
        // `settle` pending means the window is still covering an animation that already heads for this goal.
        if goal.size == state.size && goal.flare == state.flare && (settle != nil || panel.frame == frame(for: goal.size)) {
            if state.live != goal.live { state.live = goal.live }
            return
        }
        let drawn = settle == nil ? state.size : panel.frame.size
        settle = nil
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let apply = { [state] in
            state.live = goal.live
            state.size = goal.size
            state.flare = goal.flare
            state.radius = goal.radius
        }
        // An app coming forward must not have its menus covered while the island shrinks.
        let covering = MenuFit.shrinksAtOnce(activated: activated, isOpen: state.isOpen, closing: closing,
                                             from: state.size.width, to: goal.size.width)
        if !animated || reduce || covering {
            apply()
            place(frame(for: goal.size))
            return
        }
        // The window covers both shapes while the spring runs, then shrinks to what is drawn.
        let cover = CGSize(width: max(goal.size.width, drawn.width), height: max(goal.size.height, drawn.height))
        place(frame(for: cover))
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { apply() }
        settle = Delayed(0.5) { [weak self] in
            guard let self else { return }
            self.settle = nil
            self.closing = false
            self.place(self.frame(for: self.target().size))
            if self.isOpen && self.openedByPointer && !self.pointerInside() { self.scheduleClose() }
        }
    }

    // MARK: pointer

    func pointerInside(margin: CGFloat = 3) -> Bool { contains(frame(for: state.size), margin: margin) }

    /// Edges count as inside: at the top of the screen the pointer sits exactly on `maxY`.
    private func contains(_ frame: NSRect, margin: CGFloat) -> Bool {
        let p = NSEvent.mouseLocation
        return p.x >= frame.minX - margin && p.x <= frame.maxX + margin && p.y >= frame.minY - margin && p.y <= frame.maxY + margin
    }

    private func pointerEntered() {
        if DebugFlags.ignorePointer { return }
        closeDelay = nil
        pointerWasInside = true
        guard !isOpen, !awaitingExit else { return }
        openDelay = Delayed(model.prefs.hoverDelay) { [weak self] in
            guard let self, self.pointerInside() else { return }
            self.open(byPointer: true)
        }
    }

    private func pointerExited() {
        openDelay = nil
        // Resizing the window makes AppKit report an exit and an enter with the pointer still inside,
        // so only a pointer that really left the closed island counts (the screen's top edge is inside).
        let shape = frame(for: target().size), p = NSEvent.mouseLocation
        if !(p.x > shape.minX && p.x < shape.maxX && p.y > shape.minY && p.y <= shape.maxY) { awaitingExit = false }
        scheduleClose()
    }

    func scheduleClose() {
        guard isOpen, pointerWasInside else { return }
        closeDelay = Delayed(0.35) { [weak self] in
            guard let self, self.isOpen, self.reasonsToStay.isEmpty else { return }
            // No second exit event will come if this one was reported on the edge, so look again.
            if self.pointerInside(margin: 0) { self.scheduleClose() } else { self.close() }
        }
    }

    private func dragEntered() -> Bool {
        guard model.has(.shelf) else { return false }
        IslandHolds.shared.begin(.dragIn)
        closeDelay = nil
        pointerWasInside = true
        if !isOpen { open(tab: .shelf, byPointer: true) } else { select(.shelf) }
        return true
    }

    // MARK: open and close

    private func firstEnabled(preferred: AppID) -> AppID {
        model.has(preferred) ? preferred : AppID.allCases.first(where: model.has) ?? .home
    }

    func open(tab: AppID? = nil, byPointer: Bool) {
        openDelay = nil
        closeDelay = nil
        let next = firstEnabled(preferred: tab ?? model.prefs.lastTab)
        if isOpen { select(next); return }
        manager?.closeOthers(than: self)
        openedByPointer = byPointer
        pointerWasInside = byPointer
        DebugFlags.note("open \(next.rawValue)")
        state.tab = next
        state.live = LiveContent()
        state.isOpen = true
        closing = false
        model.visibleTab = next
        if model.prefs.lastTab != next && model.has(next) { model.prefs.lastTab = next }
        relayout(animated: true)
        installMonitors()
    }

    func select(_ tab: AppID) {
        guard isOpen, tab != state.tab else { return }
        panel.releaseKeyboard()
        let order = AppID.allCases
        state.direction = (order.firstIndex(of: tab) ?? 0) > (order.firstIndex(of: state.tab) ?? 0) ? 1 : -1
        withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : PawMotion.move) { state.tab = tab }
        model.visibleTab = tab
        model.prefs.lastTab = tab
        relayout(animated: true)
        updateEscape()
    }

    /// `explicit` is a close the user asked for (Esc, the shortcut), not the pointer leaving.
    func close(explicit: Bool = false) {
        guard isOpen else { return }
        DebugFlags.note("close")
        closeDelay = nil
        openDelay = nil
        removeMonitors()
        panel.releaseKeyboard()
        model.notes.flush()
        state.isOpen = false
        model.visibleTab = nil
        closing = true
        relayout(animated: true)
        if settle == nil { closing = false }
        if explicit && contains(frame(for: target().size), margin: 3) { awaitingExit = true }
    }

    private func installMonitors() {
        removeMonitors()
        if DebugFlags.ignorePointer { return }
        let mouse: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Clicks in other apps; only installed while open, and never for mouse moves.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mouse, handler: { [weak self] _ in
            guard let self, !self.pointerInside() else { return }
            if self.reasonsToStay == [.terminalPin] { self.panel.releaseKeyboard() }
            else if self.reasonsToStay.isEmpty { self.close() }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown], handler: { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 && event.window === self.panel && !(self.panel.firstResponder is IslandTerminalView) {
                    self.close(explicit: true)
                    return nil
                }
            } else if let window = event.window, window !== self.panel, window.level <= .floating, self.reasonsToStay.isEmpty {
                self.close()
            }
            return event
        }) { monitors.append(local) }
        updateEscape()
    }

    /// Esc is a system-wide shortcut while registered, so hold it only when it is really ours: not while we
    /// have the keyboard (it arrives as a key, and the shell needs it), not under an open menu, and not
    /// when a pinned Terminal is just sitting there while the user works elsewhere.
    func updateEscape() {
        let reasons = reasonsToStay
        let wanted = isOpen && !DebugFlags.ignorePointer && !panel.isKeyWindow && !reasons.contains(.menu) && reasons != [.terminalPin]
        if !wanted {
            if escape != nil { DebugFlags.note("esc released") }
            escape = nil
        } else if escape == nil {
            DebugFlags.note("esc held")
            escape = HotKey(keyCode: 53, modifiers: 0) { [weak self] in self?.close(explicit: true) }
        }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        escape = nil
    }

    private func keyboardChanged(_ key: Bool) {
        model.terminal.hasKeyboard = key && panel.firstResponder is IslandTerminalView
        if key { DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.model.terminal.hasKeyboard = self.panel.isKeyWindow && self.panel.firstResponder is IslandTerminalView } }
        updateEscape()
    }

    /// The global shortcut: open on the Terminal with the keyboard in the shell.
    func focusTerminal() {
        open(tab: .terminal, byPointer: false)
        openedByPointer = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.isOpen, self.state.tab == .terminal else { return }
            self.model.terminal.focus()
            self.model.terminal.hasKeyboard = self.panel.isKeyWindow
        }
    }
}
