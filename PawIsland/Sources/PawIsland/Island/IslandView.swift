import SwiftUI
import Observation

@Observable
final class IslandState {
    var isOpen = false
    var tab = AppID.home
    /// Where the next panel slides in from: 1 from the right, -1 from the left.
    var direction: CGFloat = 1
    var notch = CGSize(width: 185, height: 32)
    var hasNotch = true
    var size = CGSize(width: 185, height: 32)
    var flare: CGFloat = 0
    var radius: CGFloat = 10
    var live = LiveContent()
}

enum IslandMetrics {
    static let openWidth: CGFloat = 800
    static let openFlare: CGFloat = 19
    static let openRadius: CGFloat = 24
    static let tabSwitch = Animation.spring(response: 0.34, dampingFraction: 0.86)

    static func openSize(_ tab: AppID) -> CGSize {
        CGSize(width: openWidth, height: tab == .terminal ? 310 : 200)
    }

    /// Enabled apps in strip order, split around the notch.
    static func tabs(_ apps: Set<AppID>) -> (left: [AppID], right: [AppID]) {
        let all = AppID.allCases.filter(apps.contains)
        let half = (all.count + 1) / 2
        return (Array(all.prefix(half)), Array(all.suffix(all.count - half)))
    }
}

struct IslandActions {
    var select: (AppID) -> Void = { _ in }
    var tap: () -> Void = {}
    var settings: () -> Void = {}
    var close: () -> Void = {}
}

struct IslandView: View {
    let model: AppModel
    let state: IslandState
    let actions: IslandActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = IslandShape(flare: state.flare, radius: state.radius)
        ZStack(alignment: .top) {
            Color.black
            if state.isOpen {
                open
                    .frame(width: IslandMetrics.openWidth, height: IslandMetrics.openSize(state.tab).height, alignment: .top)
                    .transition(.opacity)
            } else {
                ClosedContent(model: model, content: state.live, notch: state.notch, hasNotch: state.hasNotch)
                    .frame(width: max(0, state.size.width), height: max(0, state.size.height), alignment: .top)
                    .transition(.opacity)
            }
        }
        .frame(width: state.size.width, height: state.size.height, alignment: .top)
        .clipShape(shape)
        .contentShape(shape)
        .onTapGesture { if !state.isOpen { actions.tap() } }
        .contextMenu {
            Button { actions.settings() } label: { Label("Settings…", systemImage: "gearshape") }
            if state.isOpen { Button("Close") { actions.close() } }
            Divider()
            Button("Quit Paw Island") { NSApp.terminate(nil) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
    }

    private var open: some View {
        VStack(spacing: 0) {
            TabStrip(model: model, selected: state.tab, notch: state.notch, select: actions.select, settings: actions.settings)
                .frame(height: state.notch.height)
            // Both panels share the space for a moment during a switch, so each keeps its own height
            // (a leaving Terminal must not be resized) and the island's shape does the clipping.
            ZStack(alignment: .top) {
                panel
                    .frame(width: IslandMetrics.openWidth - IslandMetrics.openFlare * 2,
                           height: IslandMetrics.openSize(state.tab).height - state.notch.height)
                    .id(state.tab)
                    .transition(switching)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    /// The old panel fades out fast; the new one slides in from the side of its tab.
    private var switching: AnyTransition {
        let slide = AnyTransition.offset(x: reduceMotion ? 0 : state.direction * 36)
        return .asymmetric(
            insertion: slide.animation(IslandMetrics.tabSwitch).combined(with: .opacity.animation(.easeOut(duration: 0.2).delay(0.05))),
            removal: .opacity.animation(.easeOut(duration: 0.11)))
    }

    @ViewBuilder private var panel: some View {
        if !model.has(state.tab) {
            EmptyState(symbol: "square.grid.2x2", title: "No apps are on", detail: "Turn some on in Settings.", button: "Open Settings") { actions.settings() }
        } else {
            switch state.tab {
            case .home: HomePanel(model: model, select: actions.select)
            case .nowPlaying: NowPlayingPanel(media: model)
            case .lyrics: LyricsPanel(model: model)
            case .timer: TimerPanel(model: model)
            case .battery: BatteryPanel(model: model)
            case .upNext: UpNextPanel(model: model)
            case .shelf: ShelfPanel(model: model)
            case .clipboard: ClipboardPanel(model: model)
            case .notes: NotesPanel(model: model)
            case .terminal: TerminalPanel(model: model)
            case .aiUsage: AIUsagePanel(model: model)
            case .colorPicker: ColorPickerPanel(model: model)
            case .keepAwake: KeepAwakePanel(model: model)
            case .mirror: MirrorPanel(model: model)
            case .downloads: DownloadsPanel(model: model)
            case .devices: DevicesPanel(model: model)
            case .stats: StatsPanel(model: model)
            }
        }
    }
}

struct TabStrip: View {
    let model: AppModel
    let selected: AppID
    let notch: CGSize
    let select: (AppID) -> Void
    var settings: () -> Void = {}
    @Namespace private var highlight

    var body: some View {
        let groups = IslandMetrics.tabs(model.prefs.apps)
        let side = (IslandMetrics.openWidth - IslandMetrics.openFlare * 2 - notch.width) / 2
        let count = max(groups.left.count, groups.right.count + 1)  // the gear
        let pitch = min(29, (side - 20) / CGFloat(count))
        HStack(spacing: 0) {
            group(groups.left, pitch: pitch).padding(.leading, 19).frame(width: side, alignment: .leading)
            Color.clear.frame(width: notch.width)
            HStack(spacing: 0) {
                group(groups.right, pitch: pitch)
                gear(pitch: pitch)
            }
            .padding(.trailing, 19).frame(width: side, alignment: .trailing)
        }
    }

    /// Not a tab: opens the Settings window.
    private func gear(pitch: CGFloat) -> some View {
        Button(action: settings) {
            Image(systemName: "gearshape")
                .font(.system(size: 10.5, weight: .medium))
                .opacity(0.5)
                .frame(width: pitch, height: 21)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help("Settings")
        .accessibilityLabel("Settings")
    }

    private func group(_ apps: [AppID], pitch: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(apps, id: \.self) { app in
                Button { select(app) } label: {
                    Image(systemName: app.symbol)
                        .symbolRenderingMode(.monochrome)
                        .font(.system(size: 10.5, weight: selected == app ? .bold : .medium))
                        .foregroundStyle(.white)
                        .opacity(selected == app ? 1 : 0.5)
                        .frame(width: min(25, pitch), height: 21)
                        .background {
                            if selected == app {
                                Capsule().fill(.white.opacity(0.17)).matchedGeometryEffect(id: "selected", in: highlight)
                            }
                        }
                        .frame(width: pitch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .help(app.title)
                .accessibilityLabel(app.title)
                .accessibilityAddTraits(selected == app ? .isSelected : [])
            }
        }
    }
}
