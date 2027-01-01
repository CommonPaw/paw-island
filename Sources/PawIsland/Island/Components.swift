import PawKit
import SwiftUI

/// For rows and tiles that are buttons as a whole.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.55 : 1)
    }
}

/// PawKit's capsule button, with its symbol, title and tooltip in one line.
struct PillButton: View {
    var symbol: String?
    let title: String
    var kind = PawButtonStyle.Kind.standard
    var help: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
        }
        .buttonStyle(.paw(kind))
        .accessibilityLabel(help ?? title)
        .help(help ?? "")
    }
}

/// PawKit's round button. `help` is its tooltip and what VoiceOver reads.
struct CircleButton: View {
    let symbol: String
    let help: String
    var size = ControlSize.regular
    var kind = PawButtonStyle.Kind.standard
    let action: () -> Void

    var body: some View {
        Button(help, systemImage: symbol, action: action)
            .buttonStyle(.pawIcon(kind))
            .controlSize(size)
            .help(help)
    }
}

/// PawKit's empty state, with the one button that solves it.
struct EmptyState: View {
    let symbol: String
    let title: String
    var detail = ""
    var button: String?
    var action: () -> Void = {}

    var body: some View {
        PawEmptyState(title, symbol: symbol, detail: detail) {
            if let button { PillButton(title: button, kind: .primary, action: action) }
        }
    }
}
