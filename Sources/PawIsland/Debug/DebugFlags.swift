import AppKit

/// Hidden flags used to verify and measure the running app.
enum DebugFlags {
    private static var cycleTicker: Ticker?
    private static var gapTicker: Ticker?
    /// Measurement runs: the real pointer must not open or close the island.
    static let ignorePointer = CommandLine.arguments.contains("--debug-no-pointer")
    private static let logging = CommandLine.arguments.contains { $0.hasPrefix("--debug") }

    /// Steps run in order, 0.6 s apart: open:<tab>, click:<x>:<y> (from the island's top left),
    /// type:<text>, state, close, wait. Events are delivered to our own panel only.
    private static func run(_ steps: [String], model: AppModel, islands: IslandManager) {
        for (index, step) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5 + Double(index) * 0.6) {
                let parts = step.split(separator: ":").map(String.init)
                guard let controller = islands.controllers.first else { return }
                let panel = controller.panel
                func mouse(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: panel.windowNumber, context: nil, eventNumber: index, clickCount: 1, pressure: 1)!
                }
                switch parts[0] {
                case "open": AppID(rawValue: parts[1]).map { islands.open($0) }
                case "close": islands.closeAll()
                case "click":
                    let point = NSPoint(x: Double(parts[1]) ?? 0, y: panel.frame.height - (Double(parts[2]) ?? 0))
                    NSApp.postEvent(mouse(.leftMouseUp, point), atStart: false)
                    panel.sendEvent(mouse(.leftMouseDown, point))
                case "type":
                    for character in parts[1] {
                        if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: panel.windowNumber, context: nil, characters: String(character),
                                                      charactersIgnoringModifiers: String(character), isARepeat: false, keyCode: character == "\r" ? 36 : 0) {
                            panel.sendEvent(key)
                        }
                    }
                case "enter":
                    if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: panel.windowNumber, context: nil, characters: "\r",
                                                  charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) { panel.sendEvent(key) }
                case "settings":
                    let window = (NSApp.delegate as? AppDelegate)?.debugWindows.settings
                    note("settings visible=\(window?.isVisible == true)")
                    if let window, parts.count > 1 { capture(window, to: URL(fileURLWithPath: parts[1])) }
                case "state":
                    note("state open=\(controller.isOpen) tab=\(controller.state.tab.rawValue) key=\(panel.isKeyWindow) "
                         + "responder=\(panel.firstResponder.map { String(describing: type(of: $0)) } ?? "nil") "
                         + "active=\(NSApp.isActive) front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") "
                         + "shell=\(model.terminal.shellPID ?? 0) timers=\(model.timers.items.count) awake=\(model.awake.state.active)")
                default: break
                }
            }
        }
    }

    /// Our own windows can be captured without the screen recording permission.
    private static func capture(_ window: NSWindow, to url: URL) {
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
              let image = unsafeBitCast(symbol, to: Fn.self)(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue() else {
            note("capture failed \(url.lastPathComponent)")
            return
        }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func captureWindows(to dir: URL, look name: String, delegate: AppDelegate, model: AppModel) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var steps: [() -> Void] = []
        let look: NSAppearance.Name = name == "dark" ? .darkAqua : .aqua
        do {
            for pane in SettingsPane.allCases {
                steps.append {
                    model.prefs.settingsPane = pane.rawValue
                    delegate.showSettings()
                    delegate.debugWindows.settings?.appearance = NSAppearance(named: look)
                    // Tall enough to see whole panes.
                    delegate.debugWindows.settings?.setContentSize(NSSize(width: 715, height: 880))
                }
                steps.append { delegate.debugWindows.settings.map { capture($0, to: dir.appendingPathComponent("\(name)-\(pane.rawValue).png")) } }
            }
            steps.append {
                delegate.debugWindows.settings?.close()
                delegate.showFirstRun()
                delegate.debugWindows.firstRun?.appearance = NSAppearance(named: look)
            }
            steps.append {
                delegate.debugWindows.firstRun.map { capture($0, to: dir.appendingPathComponent("\(name)-firstrun.png")) }
                delegate.debugWindows.firstRun?.close()
            }
        }
        steps.append { NSApp.terminate(nil) }
        for (index, step) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1 + Double(index) * 1.1, execute: step)
        }
    }

    static func note(_ text: String) {
        if logging { FileHandle.standardError.write(Data((text + "\n").utf8)) }
    }

    static func apply(_ arguments: [String], model: AppModel, islands: IslandManager) {
        func value(_ flag: String, _ offset: Int = 1) -> String? {
            guard let i = arguments.firstIndex(of: flag), arguments.count > i + offset else { return nil }
            return arguments[i + offset]
        }
        func log(_ text: String) {
            FileHandle.standardError.write(Data((text + "\n").utf8))
        }
        if let tab = value("--debug-open").flatMap(AppID.init(rawValue:)) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { islands.open(tab) }
        }
        if let count = value("--debug-cycle").flatMap(Int.init) {
            var step = 0
            let tabs = AppID.allCases.filter { model.has($0) && $0 != .mirror }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                cycleTicker = Ticker(every: 0.7, leeway: 0.02) {
                    if step >= count * 2 {
                        cycleTicker = nil
                        log("cycles done: \(count)")
                    } else if step % 2 == 0, !tabs.isEmpty {
                        islands.open(tabs[(step / 2) % tabs.count])
                    } else {
                        islands.closeAll()
                    }
                    step += 1
                }
            }
        }
        // Reports every time the main thread, which draws the island, was held up.
        if arguments.contains("--debug-gaps") {
            let began = Date()
            var last = began
            var camera = false
            gapTicker = Ticker(every: 0.005, leeway: 0) {
                let now = Date()
                if now.timeIntervalSince(last) > 0.03 {
                    log(String(format: "gap %.0f ms ending at %.2f s", now.timeIntervalSince(last) * 1000, now.timeIntervalSince(began)))
                }
                last = now
                if camera != (model.mirror.preview != nil) {
                    camera.toggle()
                    log(String(format: "camera picture %@ at %.2f s", camera ? "on" : "off", now.timeIntervalSince(began)))
                }
            }
        }
        if let script = value("--debug-script") {
            run(script.split(separator: ",").map(String.init), model: model, islands: islands)
        }
        // Drives only the player whose title starts with the given text: never the user's own players.
        if let delay = value("--debug-media").flatMap(Double.init), let prefix = value("--debug-media", 2) {
            func target() -> Int? { model.media.players.first { $0.track.title.hasPrefix(prefix) }?.id }
            func act(_ step: (Int) -> Void) {
                guard let id = target() else { log("debug-media: no player titled \(prefix)"); return }
                model.media.pick(id)
                if model.media.mainID == id { step(id) }
            }
            let steps: [() -> Void] = [{ act { model.media.togglePlay($0) } }, { act { model.media.togglePlay($0) } }, { act { _ in model.media.next() } },
                                       { act { _ in model.media.previous() } }, { act { _ in model.media.seek(to: 42) } }]
            for (i, step) in steps.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay + Double(i) * 1.2, execute: step)
            }
        }
        if arguments.contains("--debug-players") {
            for delay in [3.0, 6.0, 9.0, 12.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    log("players: " + model.media.players.map { "[\($0.id) \($0.appName) '\($0.track.title)' \($0.track.playing ? "playing" : "paused")\($0.artwork == nil ? "" : " art")\($0.id == model.media.mainID ? " MAIN" : "")\($0.id == model.media.notchID ? " NOTCH" : "")]" }.joined(separator: " "))
                }
            }
        }
        if let pane = value("--debug-pane"), let delegate = NSApp.delegate as? AppDelegate {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                model.prefs.settingsPane = pane
                delegate.showSettings()
                delegate.debugWindows.settings?.setContentSize(NSSize(width: 715, height: 880))
                if let f = delegate.debugWindows.settings?.frame { log("settings \(f)") }
            }
        }
        // Acts as if each of these apps came forward in turn, one every 3 s, without activating anything.
        if let list = value("--debug-front") {
            for (i, pid) in list.split(separator: ",").compactMap({ pid_t($0) }).enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3 + Double(i) * 3) {
                    log(String(format: "front pid %d at %.3f", pid, Date().timeIntervalSince1970))
                    model.menus.debugFront = pid
                }
            }
        }
        // The Settings window behind everything, without activating; then tries to shrink it the ways code can.
        if arguments.contains("--debug-quiet-settings"), let delegate = NSApp.delegate as? AppDelegate {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                model.prefs.settingsPane = "notch"
                delegate.showSettingsQuietly()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                guard let window = delegate.debugWindows.settings else { return }
                log("before \(window.frame)")
                window.setFrame(NSRect(x: 100, y: 100, width: 500, height: 200), display: true)
                log("after setFrame 500x200 \(window.frame)")
                window.setContentSize(NSSize(width: 300, height: 100))
                log("after setContentSize 300x100 \(window.frame)")
                window.setFrame(from: "10 10 500 200 0 0 1470 923 ")
                log("after restoring a remembered 500x200 \(window.frame)")
                if arguments.contains("--debug-close-settings") { window.close() }
            }
        }
        // Captures our own settings and first-run windows in light or dark, pane by pane: --debug-settings <dir> <light|dark>
        if let dir = value("--debug-settings"), let delegate = NSApp.delegate as? AppDelegate {
            captureWindows(to: URL(fileURLWithPath: dir, isDirectory: true), look: value("--debug-settings", 2) ?? "light", delegate: delegate, model: model)
        }
        // Once a second for this many seconds: where the island is and who is in front.
        if let seconds = value("--debug-watch").flatMap(Int.init) {
            for second in 1...max(1, seconds) {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(second)) {
                    guard let c = islands.controllers.first else { return }
                    let f = c.panel.frame
                    log("t=\(second) front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") x=\(Int(f.minX))-\(Int(f.maxX)) h=\(Int(f.height)) stacked=\(c.state.live.stacked) empty=\(c.state.live.isEmpty) trusted=\(MenuWatcher.trusted)")
                }
            }
        }
        if let path = value("--debug-dump"), let delay = value("--debug-dump", 2).flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                for (i, controller) in islands.controllers.enumerated() {
                    let panel = controller.panel
                    log("island \(i): frame=\(panel.frame) screen=\(controller.screen.frame) notch=\(controller.state.notch) open=\(controller.isOpen) visible=\(panel.isVisible) key=\(panel.isKeyWindow) level=\(panel.level.rawValue) live=\(controller.state.live) size=\(controller.state.size) trusted=\(MenuWatcher.trusted) menus=\(model.menus.obstacles.map { "\($0.count)" } ?? "unknown") stillSpace=\(StillSpace.shared.available)")
                    if let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: i == 0 ? path : "\(path).\(i).png"))
                    }
                }
                log("helper pid: \(model.media.helperPID ?? 0) app active=\(NSApp.isActive)")
            }
        }
    }
}
