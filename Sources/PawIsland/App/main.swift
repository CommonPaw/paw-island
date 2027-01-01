import AppKit

let arguments = CommandLine.arguments

// Info.plist sets it for this app alone: its memory is already set up, and programs it starts do not get it.
unsetenv("MallocSpaceEfficient")

// Writing to a helper that just died must not kill the app. A handler (not SIG_IGN) is reset on exec,
// so the Terminal's shell keeps the normal behaviour.
signal(SIGPIPE) { _ in }

if arguments.contains("--selftest") {
    exit(SelfTest.run())
}

// Prints what the AI panel would count, as of an optional Unix time: --ai-report [now]
if let i = arguments.firstIndex(of: "--ai-report") {
    let now = arguments.count > i + 1 ? Double(arguments[i + 1]).map { Date(timeIntervalSince1970: $0) } ?? Date() : Date()
    for tool in AITool.allCases {
        guard let u = AIReaders.read(tool, now: now) else { continue }
        print("\(tool.rawValue) status=\(u.status) 5h=\(u.five) 7d=\(u.seven) cost5h=\(u.costFive) cost7d=\(u.costSeven) last=\(u.last.map { Int($0.timeIntervalSince1970) } ?? 0) detected=\(tool.detected)")
    }
    print("detected claude=\(AITool.claude.detected) codex=\(AITool.codex.detected) claudePlan=\(AIUsageService.claudePlan() ?? "none")")
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

if let i = arguments.firstIndex(of: "--snapshot") {
    let dir = arguments.count > i + 1 ? arguments[i + 1] : "snapshots"
    exit(Snapshot.run(URL(fileURLWithPath: dir, isDirectory: true)))
}

// One island per user session (test runs with their own data folder are allowed alongside).
if ProcessInfo.processInfo.environment["PAWISLAND_DATA_DIR"] == nil, let id = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0 != .current }) {
    exit(0)
}

let delegate = AppDelegate()
app.delegate = delegate
app.run()
