import SwiftUI

struct BatteryGlyph: View {
    let state: BatteryState
    var width: CGFloat

    var tint: Color {
        if state.charging || state.pluggedIn { return .islandGreen }
        if state.percent <= 10 { return .islandRed }
        if state.percent <= 20 || state.lowPower { return .islandYellow }
        return .islandGreen
    }

    var body: some View {
        let height = width * 0.48
        HStack(spacing: width * 0.03) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height * 0.3).strokeBorder(.white.opacity(0.4), lineWidth: max(1, width * 0.028))
                RoundedRectangle(cornerRadius: height * 0.18).fill(tint)
                    .frame(width: max(1, (width - height * 0.28) * CGFloat(state.percent) / 100))
                    .padding(height * 0.14)
                if state.pluggedIn {
                    Image(systemName: "bolt.fill").font(.system(size: height * 0.62, weight: .bold))
                        .shadow(color: .black.opacity(0.45), radius: 1)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(width: width, height: height)
            RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.4)).frame(width: width * 0.04, height: height * 0.35)
        }
        .accessibilityElement()
        .accessibilityLabel("Battery \(state.percent) percent")
    }
}

struct BatteryPanel: View {
    let model: AppModel

    var body: some View {
        let s = model.battery.state
        if !s.present {
            EmptyState(symbol: "powerplug", title: "No battery", detail: "This Mac runs on mains power.")
        } else {
            HStack(spacing: 18) {
                BatteryGlyph(state: s, width: 58)
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(s.percent)%").font(.system(size: 36, weight: .semibold, design: .rounded))
                    Text(s.status).font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(s.charging || s.pluggedIn ? Color.islandGreen : Color.dim)
                }
                Spacer()
                VStack(spacing: 6) {
                    if s.pluggedIn {
                        row("clock", "Until full", s.minutesToFull.map(minutes) ?? (s.percent >= 100 ? "Full" : "—"))
                        row("powerplug", "Power", s.adapterWatts.map { "\($0) W adapter" } ?? "Adapter")
                    } else {
                        row("clock", "Until empty", s.minutesToEmpty.map(minutes) ?? "Estimating…")
                        row("powerplug", "Power", "Battery")
                    }
                    Button { openSettingsPane("com.apple.Battery-Settings.extension") } label: {
                        row("leaf", "Low Power Mode", s.lowPower ? "On" : "Off", chevron: true)
                    }
                    .buttonStyle(PressStyle())
                    .help("Open Battery settings")
                }
                .frame(width: 196)
            }
            .padding(.leading, 26).padding(.trailing, 20).padding(.bottom, 8)
        }
    }

    private func minutes(_ m: Int) -> String { Format.duration(Double(m * 60)) }

    private func row(_ symbol: String, _ title: String, _ value: String, chevron: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(Color.dim).frame(width: 14)
            Text(title).font(.system(size: 11.5)).foregroundStyle(Color.dim)
            Spacer()
            Text(value).font(.system(size: 11.5, weight: .semibold))
            if chevron { Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Color.dim) }
        }
        .padding(.horizontal, 10).frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.card))
        .contentShape(Rectangle())
    }
}
