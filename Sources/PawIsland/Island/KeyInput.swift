import SwiftUI
import AppKit

/// The panel only takes the keyboard when one of these (or the terminal) is clicked.
extension NSView {
    func claimKeyboard() {
        guard let panel = window as? IslandPanel else { return }
        panel.takeKeyboard(for: self)
    }
}

final class ClaimingTextField: NSTextField {
    override func mouseDown(with event: NSEvent) {
        claimKeyboard()
        super.mouseDown(with: event)
    }
    override var needsPanelToBecomeKey: Bool { true }
}

struct KeyTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    var size: CGFloat = 12
    var onSubmit: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = ClaimingTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = .white
        field.font = .systemFont(ofSize: size)
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .foregroundColor: NSColor(white: 1, alpha: 0.4), .font: NSFont.systemFont(ofSize: size)])
        field.delegate = context.coordinator
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.setAccessibilityLabel(placeholder)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: KeyTextField
        init(_ parent: KeyTextField) { self.parent = parent }
        func controlTextDidChange(_ note: Notification) {
            if let field = note.object as? NSTextField { parent.text = field.stringValue }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)) { parent.onSubmit(); return true }
            return false
        }
    }
}
