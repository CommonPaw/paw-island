import AppKit
import Observation

/// Owns every service and turns them on and off to match the preferences.
@Observable
final class AppModel {
    static let shared = AppModel()

    var prefs: Prefs {
        didSet {
            guard prefs != oldValue else { return }
            if !isDemo { prefsStore.save(prefs) }
            // Remembering the last tab or settings pane changes no feature.
            var before = oldValue
            before.lastTab = prefs.lastTab
            before.settingsPane = prefs.settingsPane
            if running && before != prefs { applyFeatures() }
            onPrefsChange?(oldValue)
        }
    }

    @ObservationIgnored private let prefsStore = JSONStore<Prefs>("settings")
    @ObservationIgnored var onPrefsChange: ((Prefs) -> Void)?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private var displayAsleep = false
    /// Demo mode (snapshots): nothing is started and nothing is written.
    @ObservationIgnored var isDemo = false

    let media = MediaService()
    let lyrics = LyricsService()
    let timers = TimerService()
    let battery = BatteryService()
    let calendar = CalendarService()
    let shelf = ShelfService()
    let clipboard = ClipboardService()
    let notes = NotesService()
    let terminal = TerminalService()
    let ai = AIUsageService()
    let colors = ColorService()
    let awake = KeepAwakeService()
    let mirror = MirrorService()
    let downloads = DownloadsService()
    let devices = DevicesService()
    let stats = StatsService()
    let signs = SignCenter()
    let menus = MenuWatcher()
    /// The tab on screen in an open island, or nil when every island is closed.
    var visibleTab: AppID? {
        didSet { if visibleTab != oldValue { visibleTabChanged(from: oldValue) } }
    }

    private init() {
        prefs = JSONStore<Prefs>("settings").load() ?? Prefs()
    }

    func has(_ app: AppID) -> Bool { prefs.apps.contains(app) }
    func on(_ sign: SignID) -> Bool { prefs.signs.contains(sign) }

    func start() {
        running = true
        try? FileManager.default.createDirectory(at: Paths.dataDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        lyrics.bind(media: media)
        applyFeatures()
        watcher = DirectoryWatcher(url: Paths.dataDir) { [weak self] in self?.reloadStores() }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.setDisplayAsleep(true) }
        center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.setDisplayAsleep(false) }
    }

    func applyFeatures() {
        let wantsMedia = has(.home) || has(.nowPlaying) || has(.lyrics) || on(.music)
        media.detectsVideo = prefs.hideMusicDuringVideo && (on(.music) || (has(.lyrics) && prefs.lyricsLine))
        media.setRunning(wantsMedia)
        lyrics.setEnabled(has(.lyrics), underNotch: has(.lyrics) && prefs.lyricsLine)
        timers.setEnabled(has(.timer))
        battery.setEnabled(has(.battery) || has(.home) || on(.charging))
        calendar.setEnabled(has(.upNext) || has(.home) || on(.meeting), live: on(.meeting))
        shelf.setEnabled(has(.shelf))
        clipboard.setEnabled(has(.clipboard))
        notes.setEnabled(has(.notes))
        terminal.setEnabled(has(.terminal))
        colors.setEnabled(has(.colorPicker))
        awake.setEnabled(has(.keepAwake))
        downloads.setEnabled((has(.downloads) || on(.download)) && prefs.downloadsAllowed)
        devices.setEnabled((has(.devices) || on(.device)) && (prefs.bluetoothAllowed || DevicesService.alreadyAuthorized))
        signs.apply(prefs.signs)
        menus.setEnabled(Self.needsMenus(prefs))
        if !has(.aiUsage) { ai.clear() }
        visibleTabChanged(from: visibleTab)
    }

    /// Anything that can widen the closed island needs the menus: the signs, and the lyric line.
    static func needsMenus(_ prefs: Prefs) -> Bool {
        !prefs.signs.isEmpty || (prefs.apps.contains(.lyrics) && prefs.lyricsLine)
    }

    private func visibleTabChanged(from old: AppID?) {
        guard !isDemo else { return }
        let tab = visibleTab
        lyrics.setTabVisible(tab == .lyrics)
        stats.setVisible(tab == .stats)
        if tab == .aiUsage { ai.refresh(prefs.aiTools) } else if old == .aiUsage { ai.close() }
        if tab == .upNext || tab == .home { calendar.refresh() }
        if tab == .devices { devices.refresh() }
        if tab == .shelf && old != .shelf { shelf.refresh() }
        if tab == .battery { battery.refresh() }
    }

    private func setDisplayAsleep(_ asleep: Bool) {
        displayAsleep = asleep
        timers.setPaused(asleep)
        clipboard.setPaused(asleep)
        signs.setDisplayAsleep(asleep)
        stats.setVisible(!asleep && visibleTab == .stats)
        downloads.setDisplayAsleep(asleep)
    }

    private func reloadStores() {
        shelf.reload(); clipboard.reload(); notes.reload(); timers.reload(); colors.reload(); awake.reload()
    }

    func shutdown() {
        notes.flush()
        media.setRunning(false)
        terminal.terminate()
        awake.release()
        ai.stopServer()
        ai.claudeReader.clear()
        mirror.stop()
    }
}
