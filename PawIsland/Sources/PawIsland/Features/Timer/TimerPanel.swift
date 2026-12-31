import SwiftUI

struct TimerPanel: View {
    let model: AppModel
    @State private var adding = false
    @State private var custom = ""
    private let presets = [1, 3, 5, 10, 15, 25, 45, 60]

    var body: some View {
        let timers = model.timers
        Group {
            if timers.items.isEmpty || adding {
                picker
            } else if timers.items.count == 1 {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    big(timers.items[0])
                    Spacer(minLength: 0)
                    HStack { Spacer(); newButton }.frame(height: 25)
                }
            } else {
                VStack(spacing: 6) {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 6) { ForEach(timers.items) { row($0) } }
                    }
                    HStack { Spacer(); newButton }
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 12)
    }

    private var newButton: some View {
        CircleButton(symbol: "plus", help: "New timer", size: 22) { adding = true }
    }

    private var picker: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                ForEach(presets, id: \.self) { minutes in
                    Button { start(Double(minutes * 60)) } label: {
                        VStack(spacing: 0) {
                            Text("\(minutes)").font(.system(size: 19, weight: .semibold, design: .rounded))
                            Text("min").font(.system(size: 10)).foregroundStyle(Color.dim)
                        }
                        .frame(maxWidth: .infinity).frame(height: 54)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.card))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("\(minutes) minute timer")
                }
            }
            HStack(spacing: 8) {
                HStack {
                    KeyTextField(text: $custom, placeholder: "Any time: 20, 1:30, 1h 15m", onSubmit: startCustom)
                }
                .padding(.horizontal, 10).frame(width: 230, height: 28)
                .background(Capsule().fill(Color.card))
                PillButton(symbol: "play.fill", title: "Start", fill: .islandOrange, text: .black, action: startCustom)
                    .opacity(TimerItem.parseDuration(custom) == nil ? 0.4 : 1)
                if adding && !model.timers.items.isEmpty {
                    PillButton(title: "Back") { adding = false }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func startCustom() {
        if let seconds = TimerItem.parseDuration(custom) { start(seconds); custom = "" }
    }

    private func start(_ seconds: Double) {
        model.timers.add(seconds: seconds)
        adding = false
    }

    private func controls(_ item: TimerItem, size: CGFloat) -> some View {
        HStack(spacing: 10) {
            PillButton(title: "+1 min") { model.timers.update(item.id) { $0.add(60) } }
            CircleButton(symbol: item.paused ? "play.fill" : "pause.fill", help: item.paused ? "Resume" : "Pause",
                         size: size, fill: .white, tint: .black) {
                model.timers.update(item.id) { item.paused ? $0.resume() : $0.pause() }
            }
            CircleButton(symbol: "xmark", help: "Cancel", size: size * 0.84) { model.timers.cancel(item.id) }
        }
    }

    private func subtitle(_ item: TimerItem) -> String {
        item.end.map { "Ends at " + Format.time($0) } ?? "Paused"
    }

    private func big(_ item: TimerItem) -> some View {
        let now = model.timers.now
        return HStack(spacing: 18) {
            ZStack {
                Ring(progress: item.progress(at: now), tint: .islandOrange, line: 6)
                Image(systemName: "timer").font(.system(size: 20, weight: .medium))
            }
            .frame(width: 78, height: 78)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.name).font(.system(size: 11.5)).foregroundStyle(Color.dim)
                Text(Format.clock(item.remaining(at: now).rounded(.up)))
                    .font(.system(size: 36, weight: .semibold, design: .rounded).monospacedDigit())
                Text(subtitle(item)).font(.system(size: 11)).foregroundStyle(Color.dim)
            }
            Spacer()
            controls(item, size: 37)
        }
    }

    private func row(_ item: TimerItem) -> some View {
        let now = model.timers.now
        return HStack(spacing: 12) {
            Ring(progress: item.progress(at: now), tint: .islandOrange, line: 3.5).frame(width: 30, height: 30)
            Text(Format.clock(item.remaining(at: now).rounded(.up)))
                .font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit())
                .frame(width: 80, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).font(.system(size: 12, weight: .medium))
                Text(subtitle(item)).font(.system(size: 10.5)).foregroundStyle(Color.dim)
            }
            Spacer()
            controls(item, size: 27)
        }
        .padding(.horizontal, 10).frame(height: 42)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.card))
    }
}
