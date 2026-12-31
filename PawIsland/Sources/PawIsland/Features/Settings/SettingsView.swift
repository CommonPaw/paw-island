import AVFoundation
import CoreBluetooth
import EventKit
import ServiceManagement
import SwiftUI

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, media, apps, notch, sets, ai, permissions, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .media: return "Now Playing & Lyrics"
        case .apps: return "Apps"
        case .notch: return "Beside the Notch"
        case .sets: return "Sets"
        case .ai: return "AI Usage"
        case .permissions: return "Permissions"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .media: return "music.note"
        case .apps: return "square.grid.2x2.fill"
        case .notch: return "rectangle.topthird.inset.filled"
        case .sets: return "square.stack.fill"
        case .ai: return "gauge.with.dots.needle.50percent"
        case .permissions: return "hand.raised.fill"
        case .about: return "info"
        }
    }

    var color: Color {
        switch self {
        case .general: return .gray
        case .media: return .pink
        case .apps: return .blue
        case .notch: return .indigo
        case .sets: return .orange
        case .ai: return .purple
        case .permissions: return .blue
        case .about: return .gray
        }
    }
}

/// A System Settings style row icon: white symbol on a coloured rounded square.
struct SettingsIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(color.gradient))
            .accessibilityHidden(true)
    }
}

/// A title with a secondary line under it, as in System Settings.
struct RowTitle: View {
    let title: String
    var detail = ""

    init(_ title: String, _ detail: String = "") {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if !detail.isEmpty {
                Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private func footer(_ text: String) -> some View {
    Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
}

private func contains<T: Hashable>(_ value: T, _ get: @escaping () -> Set<T>, _ put: @escaping (Set<T>) -> Void) -> Binding<Bool> {
    Binding(get: { get().contains(value) }, set: { on in
        var next = get()
        if on { next.insert(value) } else { next.remove(value) }
        put(next)
    })
}

private extension View {
    /// Small switches, right-aligned in grouped forms.
    func settingsForm() -> some View {
        formStyle(.grouped).toggleStyle(.switch).controlSize(.small)
    }
}

/// One switch per ready-made set.
private struct SetRows: View {
    @Binding var picked: Set<SetID>

    var body: some View {
        ForEach(SetID.allCases, id: \.self) { set in
            Toggle(isOn: contains(set, { picked }, { picked = $0 })) {
                RowTitle(set.title, AppID.allCases.filter(set.apps.contains).map(\.title).joined(separator: ", "))
            }
        }
    }
}

struct FirstRunView: View {
    let model: AppModel
    let done: () -> Void
    @State private var picked: Set<SetID> = [.everyday]

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    SetRows(picked: $picked)
                } header: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("What do you want around your notch?").font(.title2.bold()).foregroundStyle(.primary)
                        Text("Pick one or more sets. You can change everything later in Settings.").font(.body).foregroundStyle(.secondary)
                    }
                    .textCase(nil).padding(.bottom, 8)
                }
            }
            .settingsForm()
            Divider()
            HStack {
                Spacer()
                Button("Get Started") { model.prefs.apply(picked); done() }
                    .controlSize(.large).keyboardShortcut(.defaultAction).disabled(picked.isEmpty)
            }
            .padding(14)
        }
        .frame(width: 520, height: 500)
    }
}

struct SettingsView: View {
    let model: AppModel

    private var selection: Binding<SettingsPane?> {
        Binding(get: { SettingsPane(rawValue: model.prefs.settingsPane) ?? .general },
                set: { if let pane = $0 { model.prefs.settingsPane = pane.rawValue } })
    }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(SettingsPane.allCases, selection: selection) { pane in
                Label { Text(pane.title) } icon: { SettingsIcon(symbol: pane.symbol, color: pane.color) }
                    .tag(pane)
            }
            .frame(minWidth: 215)
            .navigationSplitViewColumnWidth(min: 215, ideal: 215, max: 215)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            let pane = selection.wrappedValue ?? .general
            detail(pane)
                .navigationTitle(pane.title)
                .id(pane)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(width: 715)
        .frame(minHeight: 460, maxHeight: .infinity)
    }

    @ViewBuilder private func detail(_ pane: SettingsPane) -> some View {
        switch pane {
        case .general: GeneralSettings(model: model)
        case .media: MediaSettings(model: model)
        case .apps: AppsSettings(model: model)
        case .notch: NotchSettings(model: model)
        case .sets: SetsSettings(model: model)
        case .ai: AISettings(model: model)
        case .permissions: PermissionSettings(model: model)
        case .about: AboutSettings()
        }
    }
}

private struct GeneralSettings: View {
    let model: AppModel
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var loginError = ""

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(get: { login }, set: { setLogin($0) }))
                Toggle("Show menu bar icon", isOn: Binding(get: { model.prefs.menuBarIcon }, set: { model.prefs.menuBarIcon = $0 }))
            } footer: {
                footer(loginError.isEmpty ? "The gear in the open island always opens Settings." : loginError)
            }
            Section {
                Picker("Show on", selection: Binding(get: { model.prefs.showOn }, set: { model.prefs.showOn = $0 })) {
                    ForEach(ShowOn.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                LabeledContent("Hover delay") {
                    HStack {
                        Slider(value: Binding(get: { model.prefs.hoverDelay }, set: { model.prefs.hoverDelay = ($0 * 20).rounded() / 20 }), in: 0...0.8)
                            .labelsHidden().frame(width: 160).accessibilityLabel("Hover delay")
                        Text(String(format: "%.2f s", model.prefs.hoverDelay)).monospacedDigit().foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
                    }
                }
            } header: {
                Text("Island")
            } footer: {
                footer("⌃` opens the Terminal when that app is on.")
            }
            Section {
                LabeledContent { Button("Quit") { NSApp.terminate(nil) }.accessibilityLabel("Quit Paw Island") } label: {
                    RowTitle("Quit Paw Island", "Closes the island until you open the app again.")
                }
            }
        }
        .settingsForm()
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = ""
        } catch { loginError = error.localizedDescription }
        login = SMAppService.mainApp.status == .enabled
    }
}

private struct MediaSettings: View {
    let model: AppModel

    private func app(_ id: AppID) -> Binding<Bool> { contains(id, { model.prefs.apps }, { model.prefs.apps = $0 }) }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: app(.nowPlaying)) { RowTitle("Now Playing", "Every player with something playing or paused, each with its own controls.") }
                Toggle(isOn: contains(SignID.music, { model.prefs.signs }, { model.prefs.signs = $0 })) {
                    RowTitle("Music beside the notch", "Artwork and an equalizer while something plays.")
                }
            }
            Section {
                Toggle("Lyrics", isOn: app(.lyrics))
                Toggle("Current line under the notch", isOn: Binding(get: { model.prefs.lyricsLine }, set: { model.prefs.lyricsLine = $0 }))
                    .disabled(!model.has(.lyrics))
            } header: {
                Text("Lyrics")
            } footer: {
                footer("Lyrics are looked up on LRCLIB with the title, artist and length of the song.")
            }
        }
        .settingsForm()
    }
}

private struct AppsSettings: View {
    let model: AppModel
    var body: some View {
        Form {
            Section {
                ForEach(AppID.allCases, id: \.self) { app in
                    Toggle(isOn: contains(app, { model.prefs.apps }, { model.prefs.apps = $0 })) {
                        Label { Text(app.title) } icon: { SettingsIcon(symbol: app.symbol, color: .gray) }
                    }
                }
            } footer: {
                footer("An app that is off does nothing and has no tab.")
            }
        }
        .settingsForm()
    }
}

private struct NotchSettings: View {
    let model: AppModel
    @State private var trusted = MenuWatcher.trusted
    @FocusState private var focused: SignID?

    var body: some View {
        Form {
            Section("Signs") { ForEach(SignID.signs, id: \.self) { toggle($0) } }
            if model.on(.focus) && !FocusMonitor.readable {
                Section {
                    LabeledContent { Button("Open Settings…") { openSettingsPane("com.apple.preference.security?Privacy_AllFiles") } } label: {
                        RowTitle("Focus needs Full Disk Access", "Allow it, then reopen Paw Island.")
                    }
                }
            }
            Section {
                ForEach(model.prefs.liveOrder, id: \.self) { priority($0) }
            } header: {
                Text("Live Activities")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    footer("The highest one that has something to show takes the place beside the notch. Drag to reorder, or select a row and press ⌥↑ or ⌥↓. A timer in its last 10 seconds and “Time’s up” always stay on top, and camera, microphone and recording dots always fit in. Charging and device notices appear only when ranked above what is showing; low battery always appears.")
                    Button("Restore Default") { model.prefs.liveOrder = SignID.defaultLiveOrder }
                        .disabled(model.prefs.liveOrder == SignID.defaultLiveOrder)
                }
            }
            Section {
                Toggle(isOn: Binding(get: { model.prefs.hideMusicDuringVideo }, set: { model.prefs.hideMusicDuringVideo = $0 })) {
                    RowTitle("Hide music during videos", "While a film or video is on screen, nothing about it moves beside the notch.")
                }
            }
            Section {
                Picker("When menus need the space", selection: Binding(get: { model.prefs.menuSpace }, set: { model.prefs.menuSpace = $0 })) {
                    ForEach(MenuSpace.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if !trusted {
                    LabeledContent { Button("Allow Access…") { MenuWatcher.requestAccess() } } label: {
                        RowTitle("Accessibility", "Needed to measure the menus of the app in front.")
                    }
                }
            } header: {
                Text("App Menus")
            } footer: {
                footer(trusted ? "The island never covers the menus of the app in front or the status items."
                       : "Without Accessibility only the status items on the right are taken into account, so long menu bars may be covered.")
            }
        }
        .settingsForm()
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in trusted = MenuWatcher.trusted }
    }

    private func toggle(_ sign: SignID) -> some View {
        Toggle(sign.title, isOn: contains(sign, { model.prefs.signs }, { model.prefs.signs = $0 }))
    }

    private func move(_ sign: SignID, to index: Int) {
        var order = model.prefs.liveOrder
        guard let from = order.firstIndex(of: sign), index >= 0, index < order.count, from != index else { return }
        order.remove(at: from)
        order.insert(sign, at: index)
        model.prefs.liveOrder = order
        focused = sign
    }

    private func priority(_ sign: SignID) -> some View {
        let index = model.prefs.liveOrder.firstIndex(of: sign) ?? 0
        let last = model.prefs.liveOrder.count - 1
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
            Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 12).accessibilityHidden(true)
            Text(sign.title)
            Spacer()
            ControlGroup {
                Button { move(sign, to: index - 1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0).accessibilityLabel("Move \(sign.title) up")
                Button { move(sign, to: index + 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index == last).accessibilityLabel("Move \(sign.title) down")
            }
            .fixedSize()
            toggle(sign).labelsHidden().accessibilityLabel(sign.title)
        }
        // The row reaches into the form's own margins, so that all of it takes a drop.
        .padding(.horizontal, 10).padding(.vertical, 8)
        .contentShape(Rectangle())
        .focusable()
        .focused($focused, equals: sign)
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            guard press.modifiers.contains(.option) else { return .ignored }
            move(sign, to: press.key == .upArrow ? index - 1 : index + 1)
            return .handled
        }
        .draggable(sign.rawValue)
        .dropDestination(for: String.self) { items, _ in
            guard let dragged = items.first.flatMap(SignID.init(rawValue:)) else { return false }
            move(dragged, to: index)
            return true
        }
        .padding(.horizontal, -10).padding(.vertical, -8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(sign.title), priority \(index + 1) of \(last + 1)")
        .accessibilityAction(named: "Move Up") { move(sign, to: index - 1) }
        .accessibilityAction(named: "Move Down") { move(sign, to: index + 1) }
    }
}

private struct SetsSettings: View {
    let model: AppModel
    @State private var picked: Set<SetID> = []

    var body: some View {
        Form {
            Section {
                SetRows(picked: $picked)
            } footer: {
                VStack(alignment: .trailing, spacing: 8) {
                    footer("Applying turns on the apps and signs of the chosen sets and turns the rest off.")
                    Button("Apply") { model.prefs.apply(picked) }.disabled(picked.isEmpty)
                }
            }
        }
        .settingsForm()
        .onAppear { picked = model.prefs.sets }
    }
}

private struct AISettings: View {
    let model: AppModel
    @State private var connected = false
    @State private var message = ""

    var body: some View {
        Form {
            Section {
                ForEach(AITool.allCases, id: \.self) { tool in
                    Toggle(isOn: contains(tool, { model.prefs.aiTools }, { model.prefs.aiTools = $0 })) {
                        Label { RowTitle(tool.title, state(tool) + "\n" + tool.source) } icon: { SettingsIcon(symbol: tool.symbol, color: .gray) }
                    }
                }
            } header: {
                Text("Tools")
            } footer: {
                footer("A tool that is off is not read, watched or started. Only usage numbers are read, never prompts, replies or credentials.")
            }
            if model.prefs.aiTools.contains(.claude) {
                Section {
                    LabeledContent {
                        Button(connected ? "Disconnect" : "Connect") {
                            do {
                                if connected { try ClaudeConnector.standard.disconnect() } else { try ClaudeConnector.standard.connect() }
                                message = ""
                            } catch { message = "Could not edit settings.json: \(error.localizedDescription)" }
                            connected = ClaudeConnector.standard.isConnected
                        }
                    } label: {
                        RowTitle("Terminal status line", connected ? "Connected" : "Not connected")
                    }
                } footer: {
                    footer(message.isEmpty ? "Optional. The AI Usage tab asks Claude Code for your limits by itself; the status line also updates them after each reply in a terminal. Connecting backs up ~/.claude/settings.json, adds a small script that keeps those numbers and then runs your previous status line unchanged." : message)
                }
            }
        }
        .settingsForm()
        .onAppear { if model.prefs.aiTools.contains(.claude) { connected = ClaudeConnector.standard.isConnected } }
        .onChange(of: model.prefs.aiTools) { if model.prefs.aiTools.contains(.claude) { connected = ClaudeConnector.standard.isConnected } }
    }

    private func state(_ tool: AITool) -> String {
        let found = tool.detected ? "Detected" : "Not found"
        guard model.prefs.aiTools.contains(tool) else { return found + " · Off" }
        if !tool.detected { return found + " · Nothing to read" }
        if tool == .claude { return found + (connected ? " · Status line connected" : " · Asks Claude Code for limits") }
        return found + " · Reads local files"
    }
}

private struct PermissionSettings: View {
    let model: AppModel
    @State private var tick = 0

    var body: some View {
        Form {
            let _ = tick
            Section {
                row("Accessibility", "Keeps the island off app menus", MenuWatcher.trusted ? "Allowed" : "Not allowed", "Privacy_Accessibility") {
                    MenuWatcher.requestAccess()
                }
                row("Calendar", "Up Next, Home, next meeting", calendarState, "Privacy_Calendars") { model.calendar.requestAccess() }
                row("Camera", "Mirror", cameraState, "Privacy_Camera") {
                    AVCaptureDevice.requestAccess(for: .video) { _ in DispatchQueue.main.async { tick += 1 } }
                }
                row("Bluetooth", "Devices", bluetoothState, "Privacy_Bluetooth") { model.prefs.bluetoothAllowed = true }
                row("Downloads folder", "Downloads", model.prefs.downloadsAllowed ? "Enabled" : "Not asked yet", "Privacy_FilesAndFolders") {
                    model.prefs.downloadsAllowed = true
                }
                row("Full Disk Access", "Focus sign only", FocusMonitor.readable ? "Allowed" : "Not allowed", "Privacy_AllFiles") {
                    openSettingsPane("com.apple.preference.security?Privacy_AllFiles")
                }
            } footer: {
                footer("Nothing is asked for until you press Allow or use the feature.")
            }
        }
        .settingsForm()
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in tick += 1 }
    }

    private var calendarState: String {
        switch CalendarService.status {
        case .fullAccess: return "Allowed"
        case .notDetermined: return "Not asked yet"
        default: return "Denied"
        }
    }

    private var cameraState: String {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return "Allowed"
        case .notDetermined: return "Not asked yet"
        default: return "Denied"
        }
    }

    private var bluetoothState: String {
        switch CBManager.authorization {
        case .allowedAlways: return "Allowed"
        case .notDetermined: return "Not asked yet"
        default: return "Denied"
        }
    }

    /// Asks while it still can; after that only System Settings can change the answer.
    private func row(_ name: String, _ use: String, _ state: String, _ pane: String, ask: @escaping () -> Void) -> some View {
        let asks = state == "Not asked yet" || state == "Not allowed"
        return LabeledContent {
            HStack(spacing: 10) {
                Text(state).foregroundStyle(.secondary)
                Button(asks ? "Allow…" : "Open Settings…") {
                    if asks { ask() } else { openSettingsPane("com.apple.preference.security?\(pane)") }
                    tick += 1
                }
                .accessibilityLabel("\(asks ? "Allow" : "Open Settings for") \(name)")
            }
        } label: {
            RowTitle(name, use)
        }
    }
}

private struct AboutSettings: View {
    var body: some View {
        Form {
            Section {
                VStack(spacing: 6) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72).accessibilityHidden(true)
                    Text("Paw Island").font(.title2.bold())
                    Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            Section("Acknowledgements") {
                LabeledContent("Terminal", value: "SwiftTerm (MIT licence)")
                LabeledContent("Lyrics", value: "LRCLIB")
            }
        }
        .settingsForm()
    }
}
