import AppKit
import Observation
import SwiftTerm

final class IslandTerminalView: LocalProcessTerminalView {
    override var needsPanelToBecomeKey: Bool { true }
    override func mouseDown(with event: NSEvent) {
        claimKeyboard()
        super.mouseDown(with: event)
    }
}

/// The shell starts on first use and keeps running while the island is closed.
@Observable
final class TerminalService: NSObject, LocalProcessTerminalViewDelegate {
    var pinned = false {
        didSet { if pinned { IslandHolds.shared.begin(.terminalPin) } else { IslandHolds.shared.end(.terminalPin) } }
    }
    var hasKeyboard = false
    var title = ""

    @ObservationIgnored private(set) var view: IslandTerminalView?
    @ObservationIgnored private var recentExits: [Date] = []

    var shellPID: pid_t? {
        guard let p = view?.process, p.running else { return nil }
        return p.shellPid
    }

    func setEnabled(_ on: Bool) {
        if !on { terminate() }
    }

    /// The running terminal, creating view and shell when needed.
    func ensure() -> IslandTerminalView {
        if let view, view.process.running { return view }
        let terminal = view ?? makeView()
        view = terminal
        startShell(in: terminal)
        return terminal
    }

    private func makeView() -> IslandTerminalView {
        let terminal = IslandTerminalView(frame: NSRect(x: 0, y: 0, width: 680, height: 230))
        terminal.processDelegate = self
        terminal.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        terminal.nativeBackgroundColor = NSColor(white: 0.085, alpha: 1)
        terminal.nativeForegroundColor = NSColor(white: 0.9, alpha: 1)
        terminal.caretColor = NSColor(white: 0.8, alpha: 1)
        terminal.setAccessibilityLabel("Terminal")
        terminal.getTerminal().changeScrollback(2000)
        return terminal
    }

    private func startShell(in terminal: IslandTerminalView) {
        var shell = "/bin/zsh"
        if let entry = getpwuid(getuid()), let path = entry.pointee.pw_shell { shell = String(cString: path) }
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["LANG"] = environment["LANG"] ?? "en_US.UTF-8"
        environment["TERM_PROGRAM"] = "PawIsland"
        environment.removeValue(forKey: "PAWISLAND_DATA_DIR")
        let name = (shell as NSString).lastPathComponent
        terminal.startProcess(executable: shell, args: [], environment: environment.map { "\($0.key)=\($0.value)" },
                              execName: "-" + name, currentDirectory: NSHomeDirectory())
    }

    func terminate() {
        pinned = false
        guard let terminal = view else { return }
        view = nil
        terminal.processDelegate = nil
        let pid = terminal.process.running ? terminal.process.shellPid : 0
        terminal.terminate()
        if pid > 0 {
            // A login shell may ignore SIGTERM; hang it up as closing a window would.
            kill(pid, SIGHUP)
            var status: Int32 = 0
            for _ in 0..<20 where waitpid(pid, &status, WNOHANG) == 0 { usleep(10_000) }
            if kill(pid, 0) == 0 { kill(pid, SIGKILL); waitpid(pid, &status, WNOHANG) }
        }
        terminal.removeFromSuperview()
    }

    func focus() {
        guard let view, view.window != nil else { return }
        view.claimKeyboard()
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) { self.title = title }
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}

    func processTerminated(source: SwiftTerm.TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let terminal = self.view, terminal === source else { return }
            // Restart, unless the shell keeps dying right away.
            self.recentExits = self.recentExits.filter { Date().timeIntervalSince($0) < 10 } + [Date()]
            guard self.recentExits.count <= 3 else { return }
            terminal.feed(text: "\r\n[shell exited, starting a new one]\r\n")
            self.startShell(in: terminal)
        }
    }
}
