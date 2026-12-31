import SwiftUI
import AppKit

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.55 : 1)
    }
}

/// Capsule button used across the panels.
struct PillButton: View {
    var symbol: String?
    var title: String?
    var fill = Color.white.opacity(0.11)
    var text = Color.white
    var help: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)) }
                if let title { Text(title).font(.system(size: 11.5, weight: .semibold)) }
            }
            .padding(.horizontal, 12).frame(height: 25)
            .background(Capsule().fill(fill))
            .foregroundStyle(text)
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(help ?? title ?? "")
        .help(help ?? "")
    }
}

struct CircleButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 25
    var fill = Color.white.opacity(0.11)
    var tint = Color.white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.43, weight: .semibold))
                .frame(width: size, height: size)
                .background(Circle().fill(fill))
                .foregroundStyle(tint)
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(help)
        .help(help)
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    var detail = ""
    var button: String?
    var action: () -> Void = {}

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(.white.opacity(0.4))
            Text(title).font(.system(size: 13, weight: .semibold))
            if !detail.isEmpty {
                Text(detail).font(.system(size: 11)).foregroundStyle(Color.dim).multilineTextAlignment(.center)
            }
            if let button { PillButton(title: button, fill: .islandBlue, action: action).padding(.top, 4) }
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 8)
    }
}

struct LevelBar: View {
    var fraction: Double
    var tint = Color.white
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.15))
                Capsule().fill(tint).frame(width: geo.size.width * min(1, max(0, fraction)))
            }
        }
        .frame(height: height)
    }
}

struct Ring: View {
    var progress: Double
    var tint: Color
    var line: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.14), lineWidth: line)
            Circle().trim(from: 0, to: min(1, max(0, progress)))
                .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(line / 2)
    }
}
