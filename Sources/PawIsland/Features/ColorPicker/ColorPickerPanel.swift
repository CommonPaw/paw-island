import AppKit
import PawKit
import SwiftUI

extension RGB {
    var color: Color { Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255) }
}

struct ColorPickerPanel: View {
    let model: AppModel
    @State private var copied = ""

    var body: some View {
        let service = model.colors
        HStack(spacing: 15) {
            VStack(spacing: 9) {
                RoundedRectangle(cornerRadius: PawRadius.card, style: .continuous)
                    .fill(service.current?.color ?? Color.card)
                    .overlay(RoundedRectangle(cornerRadius: PawRadius.card, style: .continuous).strokeBorder(Color.fillSelected))
                    .frame(width: 63, height: 63)
                PillButton(symbol: "eyedropper", title: "Pick", kind: .primary) { service.pick() }
            }
            VStack(spacing: 5) {
                row("HEX", service.current.map(ColorMath.hex))
                row("RGB", service.current.map(ColorMath.rgb))
                row("HSL", service.current.map(ColorMath.hsl))
            }
            .frame(width: 493)
            Rectangle().fill(Color.track).frame(width: 1, height: 40)
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("Recent").font(.pawCaptionStrong).foregroundStyle(Color.dim)
                    Spacer()
                    Button("Clear") { service.clearRecent() }
                        .buttonStyle(PressStyle()).font(.pawCaptionStrong).foregroundStyle(Color.dim)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(17), spacing: 6), count: 5), alignment: .leading, spacing: 6) {
                    ForEach(Array(service.recent.enumerated()), id: \.offset) { _, color in
                        Button { service.current = color } label: {
                            Circle().fill(color.color).frame(width: 15, height: 15)
                                .overlay(Circle().strokeBorder(.white, lineWidth: service.current == color ? 1.5 : 0).padding(-2.5))
                                .contentShape(Circle())
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityLabel(ColorMath.hex(color))
                    }
                }
            }
            .frame(width: 112)
        }
        .padding(.horizontal, 20).padding(.bottom, 14)
    }

    private func row(_ name: String, _ value: String?) -> some View {
        Button {
            guard let value else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            copied = name
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if copied == name { copied = "" } }
        } label: {
            HStack(spacing: 10) {
                Text(name).font(.pawCaptionStrong).foregroundStyle(Color.dim).frame(width: 26, alignment: .leading)
                Text(value ?? "—").font(.pawMono)
                Spacer()
                Image(systemName: copied == name ? "checkmark" : "doc.on.doc").font(.system(size: 10.5)).foregroundStyle(Color.dim)
            }
            .padding(.horizontal, 10).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: PawRadius.control, style: .continuous).fill(Color.card))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help("Copy \(name)")
    }
}
