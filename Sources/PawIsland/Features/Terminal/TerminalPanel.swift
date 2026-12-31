import SwiftUI

struct TerminalPanel: View {
    let model: AppModel

    var body: some View {
        let service = model.terminal
        HStack(alignment: .top, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.085))
                Group {
                    if model.isDemo { DemoTerminal() } else { TerminalHost(service: service) }
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                if !service.hasKeyboard && !model.isDemo {
                    Text("Click to type").font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Capsule().fill(.white.opacity(0.14)))
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            CircleButton(symbol: service.pinned ? "pin.fill" : "pin", help: service.pinned ? "Unpin" : "Keep open",
                         fill: .white.opacity(service.pinned ? 0.9 : 0.11), tint: service.pinned ? .black : .white) {
                service.pinned.toggle()
            }
        }
        .padding(.leading, 18).padding(.trailing, 14).padding(.top, 5).padding(.bottom, 12)
    }
}

/// Re-parents the long-lived terminal view into the panel.
struct TerminalHost: NSViewRepresentable {
    let service: TerminalService

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        let terminal = service.ensure()
        terminal.removeFromSuperview()
        terminal.frame = container.bounds
        terminal.autoresizingMask = [.width, .height]
        container.addSubview(terminal)
        return container
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        view.subviews.forEach { $0.removeFromSuperview() }
    }
}

struct DemoTerminal: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            prompt("~", "cd Projects/site")
            prompt("~/Projects/site", "git pull")
            out("Already up to date.")
            prompt("~/Projects/site", "npm run build")
            ok("Compiled successfully in 3.8s")
            ok("Generated 27 static pages")
            out("Done in 9.2s.")
            prompt("~/Projects/site", "git commit -am \"Island page\"")
            out(" 6 files changed, 412 insertions(+)")
            prompt("~/Projects/site", "")
        }
        .font(.system(size: 11.5, design: .monospaced))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func prompt(_ dir: String, _ command: String) -> some View {
        Text("\(Text(dir).foregroundStyle(Color(hex: 0x8AB4F8))) \(Text("%").foregroundStyle(Color.islandGreen)) \(command)")
    }
    private func out(_ s: String) -> some View { Text(s).foregroundStyle(Color.dim) }
    private func ok(_ s: String) -> some View { Text("\(Text("✓").foregroundStyle(Color.islandGreen)) \(s)") }
}
