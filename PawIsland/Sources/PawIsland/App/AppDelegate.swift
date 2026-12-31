import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = AppModel.shared
    private var islands: IslandManager!
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var setsWindow: NSWindow?
    private var signals: [DispatchSourceSignal] = []
    private var cameraRelease: Delayed?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        wire()
        model.start()
        islands = IslandManager(model: model)
        islands.showSettings = { [weak self] in self?.showSettings() }
        model.onPrefsChange = { [weak self] old in
            self?.islands.prefsChanged(from: old)
            self?.updateStatusItem()
        }
        updateStatusItem()
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signals.append(source)
        }
        if !model.prefs.chosen { showFirstRun() }
        DebugFlags.apply(arguments, model: model, islands: islands)
    }

    func applicationWillTerminate(_ notification: Notification) {
        islands?.closeAll()
        model.shutdown()
        StillSpace.shared.destroy()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    /// Events from services that show up beside the notch.
    private func wire() {
        model.battery.onEvent = { [weak model] event in
            guard let model else { return }
            let state = model.battery.state
            let percent = "\(state.percent)%"
            switch event {
            case .pluggedIn where model.on(.charging):
                model.signs.flash(Sign(left: [.icon("bolt.fill", .islandGreen)], right: [.text(percent, .islandGreen)], activity: .charging), seconds: 2.5)
            case .unplugged where model.on(.charging):
                model.signs.flash(Sign(left: [.icon("powerplug", .white)], right: [.text(percent, .white)], activity: .charging), seconds: 2.5)
            case .low(let mark) where model.on(.charging) || model.has(.battery):
                model.signs.flash(Sign(left: [.icon("battery.25percent", mark <= 10 ? .islandRed : .islandYellow)],
                                       right: [.text(percent, mark <= 10 ? .islandRed : .islandYellow)]), seconds: 4)
            default: break
            }
        }
        model.devices.onConnect = { [weak model] device in
            guard let model, model.on(.device) else { return }
            let battery = device.batteries.map(\.percent).min().map { "\($0)%" }
            let name = device.name.count > 18 ? String(device.name.prefix(17)) + "…" : device.name
            model.signs.enqueue(Sign(left: [.icon(device.symbol, .white)], right: [.text(battery ?? name, .white)], activity: .device), seconds: 3)
        }
        model.downloads.onFinish = { [weak model] _ in
            guard let model, model.on(.download) else { return }
            model.signs.flash(Sign(left: [.icon("arrow.down.circle.fill", .islandBlue)], right: [.text("Done", .white)]))
        }
        model.mirror.onRunningChange = { [weak self] in
            guard let self else { return }
            if self.model.mirror.running {
                self.cameraRelease = nil
                self.model.signs.ignoreCamera = true
            } else {
                // The device reports "running" for a moment after our session stops.
                self.cameraRelease = Delayed(2) { [weak self] in self?.model.signs.ignoreCamera = false }
            }
        }
    }

    private func installMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        appMenu.addItem(withTitle: "Quit Paw Island", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    private func updateStatusItem() {
        if model.prefs.menuBarIcon, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "Paw Island")
            let menu = NSMenu()
            menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Paw Island", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            statusItem = item
        } else if !model.prefs.menuBarIcon, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func window(title: String, view: some View) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = title
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }

    @objc func showSettings() {
        islands?.closeAll()
        if settingsWindow == nil { settingsWindow = makeSettingsWindow() }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Like System Settings: the pane title sits in the toolbar; only the height can change.
    private func makeSettingsWindow() -> NSWindow {
        let host = NSHostingController(rootView: SettingsView(model: model))
        host.sceneBridgingOptions = [.title, .toolbars]
        host.sizingOptions = []
        let window = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 715, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.contentViewController = host
        // With a toolbar present the pane title sits at the leading edge of the detail, as in System Settings.
        window.toolbar = NSToolbar(identifier: "settings")
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 715, height: 600))
        window.contentMinSize = NSSize(width: 715, height: 460)
        window.contentMaxSize = NSSize(width: 715, height: 2000)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        // Whatever installed content or a remembered frame left behind.
        window.setFrame(window.frame, display: false)
        return window
    }

    /// Test runs can have the Settings window without taking the focus from anyone.
    func showSettingsQuietly() {
        if settingsWindow == nil { settingsWindow = makeSettingsWindow() }
        settingsWindow?.orderBack(nil)
    }

    /// Test runs capture these windows.
    var debugWindows: (settings: NSWindow?, firstRun: NSWindow?) { (settingsWindow, setsWindow) }

    func showFirstRun() {
        let view = FirstRunView(model: model) { [weak self] in self?.setsWindow?.close() }
        setsWindow = window(title: "Welcome to Paw Island", view: view)
        NSApp.activate(ignoringOtherApps: true)
        setsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? SettingsWindow else { return }
        let wanted = SettingsWindow.clamp(window.frame)
        if wanted != window.frame { DispatchQueue.main.async { window.setFrame(wanted, display: true) } }
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        sender is SettingsWindow ? NSSize(width: SettingsWindow.width, height: max(frameSize.height, SettingsWindow.minHeight)) : frameSize
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        closing.contentViewController = nil
        if closing === settingsWindow { settingsWindow = nil }
        if closing === setsWindow {
            setsWindow = nil
            if !model.prefs.chosen { model.prefs.chosen = true }
        }
    }
}

/// `contentMinSize` only limits dragging the edges; accessibility tools and restored frames go past it,
/// so the limit is applied to every frame.
final class SettingsWindow: NSWindow {
    static let width: CGFloat = 715, minHeight: CGFloat = 460

    static func clamp(_ frame: NSRect) -> NSRect {
        let height = max(frame.height, minHeight)
        // The top left corner stays where it was asked to be.
        return NSRect(x: frame.minX, y: frame.maxY - height, width: width, height: height)
    }

    override func setFrame(_ frame: NSRect, display: Bool) {
        super.setFrame(Self.clamp(frame), display: display)
    }

    override func setFrame(_ frame: NSRect, display: Bool, animate: Bool) {
        super.setFrame(Self.clamp(frame), display: display, animate: animate)
    }

    override func setContentSize(_ size: NSSize) {
        super.setContentSize(NSSize(width: Self.width, height: max(size.height, Self.minHeight)))
    }
}
