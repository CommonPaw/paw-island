import AppKit
import Carbon.HIToolbox

/// Creates the islands for the chosen displays and owns app-wide island behaviour.
final class IslandManager {
    private let model: AppModel
    private(set) var controllers: [IslandController] = []
    private var terminalKey: HotKey?
    private var observers: [NSObjectProtocol] = []
    var showSettings: () -> Void = {}

    init(model: AppModel) {
        self.model = model
        rebuild()
        updateHotKey()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.rebuild() })
        observers.append(center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { _ in IslandHolds.shared.begin(.menu) })
        observers.append(center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.async { IslandHolds.shared.end(.menu) }
        })
        // Out of the way at the first sign of the lock screen, and back only if it is not there.
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter
        func watch(_ center: NotificationCenter, _ name: Notification.Name, hidden: @escaping () -> Bool) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                let hide = hidden()
                self?.controllers.forEach { $0.setHidden(hide) }
            })
        }
        watch(distributed, Notification.Name("com.apple.screenIsLocked")) { true }
        watch(distributed, Notification.Name("com.apple.screenIsUnlocked")) { false }
        watch(distributed, Notification.Name("com.apple.screensaver.didstart")) { true }
        watch(distributed, Notification.Name("com.apple.screensaver.didstop")) { StillSpace.screenLocked }
        watch(workspace, NSWorkspace.screensDidSleepNotification) { true }
        watch(workspace, NSWorkspace.screensDidWakeNotification) { StillSpace.screenLocked }
        watch(workspace, NSWorkspace.sessionDidResignActiveNotification) { true }
        watch(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { StillSpace.screenLocked }
        IslandHolds.shared.onChange = { [weak self] in self?.controllers.forEach { $0.updateEscape() } }
        IslandHolds.shared.onRelease = { [weak self] in self?.controllers.forEach { $0.scheduleClose() } }
    }

    private func screens() -> [NSScreen] {
        let all = NSScreen.screens
        switch model.prefs.showOn {
        case .all: return all
        case .main: return all.first.map { [$0] } ?? []
        case .builtIn:
            let builtIn = all.first { screen in
                let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
                return CGDisplayIsBuiltin(id) != 0
            }
            // Lid closed: fall back to the main display.
            return (builtIn ?? all.first).map { [$0] } ?? []
        }
    }

    func rebuild() {
        controllers.forEach { $0.tearDown() }
        controllers = screens().map { IslandController(screen: $0, model: model, manager: self) }
    }

    func prefsChanged(from old: Prefs) {
        if old.showOn != model.prefs.showOn { rebuild() }
        if old.apps != model.prefs.apps {
            updateHotKey()
            for c in controllers where c.isOpen && !model.has(c.state.tab) {
                if let first = AppID.allCases.first(where: model.has) { c.select(first) }
            }
        }
    }

    private func updateHotKey() {
        if !model.has(.terminal) { terminalKey = nil }
        else if terminalKey == nil {
            terminalKey = HotKey(keyCode: kVK_ANSI_Grave, modifiers: controlKey) { [weak self] in self?.terminalShortcut() }
        }
    }

    private var preferred: IslandController? {
        let pointer = NSEvent.mouseLocation
        return controllers.first { $0.screen.frame.contains(pointer) } ?? controllers.first
    }

    private func terminalShortcut() {
        guard let c = preferred else { return }
        if c.isOpen && c.state.tab == .terminal && c.panel.isKeyWindow { c.close(explicit: true) } else { c.focusTerminal() }
    }

    func open(_ tab: AppID) { preferred?.open(tab: tab, byPointer: false) }
    func closeAll() { controllers.forEach { $0.close() } }
    func closeOthers(than one: IslandController) { controllers.filter { $0 !== one }.forEach { $0.close() } }
}
