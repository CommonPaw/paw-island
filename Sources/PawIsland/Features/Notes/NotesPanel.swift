import AppKit
import PawKit
import SwiftUI

struct NotesPanel: View {
    let model: AppModel

    var body: some View {
        let service = model.notes
        HStack(spacing: 10) {
            VStack(spacing: 6) {
                HStack(spacing: 4) {
                    Text("Notes").font(.pawControl)
                    Text("\(service.notes.count)").font(.pawDetail).foregroundStyle(Color.dim)
                    Spacer()
                    Button { service.create() } label: {
                        Image(systemName: "square.and.pencil").font(.system(size: 12)).frame(width: 20, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle()).help("New note").accessibilityLabel("New note")
                }
                .padding(.horizontal, 7)
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 2) { ForEach(service.sorted) { row($0) } }
                }
            }
            .frame(width: 175)
            editor
        }
        .padding(.horizontal, 17).padding(.top, 6).padding(.bottom, 13)
        .onDisappear { model.notes.flush() }
    }

    private func row(_ note: Note) -> some View {
        let selected = model.notes.current?.id == note.id
        return Button { model.notes.selected = note.id } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if note.pinned { Image(systemName: "pin.fill").font(.system(size: 8)) }
                    Text(note.title).font(.pawControl).lineLimit(1)
                }
                Text(subtitle(note)).font(.pawCaption).foregroundStyle(Color.dim).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 7).frame(height: 35)
            .background(RoundedRectangle(cornerRadius: PawRadius.control, style: .continuous).fill(selected ? Color.fillSelected : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func subtitle(_ note: Note) -> String {
        guard note.pinned else { return note.preview }
        let day = Foundation.Calendar.current.isDateInToday(note.modified) ? "Today" : Format.ago(note.modified)
        return "\(day) · \(note.preview)"
    }

    @ViewBuilder private var editor: some View {
        let service = model.notes
        if let note = service.current {
            VStack(spacing: 4) {
                NoteEditor(id: note.id, text: note.text) { service.edit(note.id, text: $0) }
                HStack(spacing: 10) {
                    Text("Saved as you type").font(.pawCaption).foregroundStyle(Color.dim)
                    Spacer()
                    icon(note.pinned ? "pin.slash" : "pin", note.pinned ? "Unpin" : "Pin") { service.togglePin(note.id) }
                    icon("trash", "Delete note") { service.delete(note.id) }
                }
            }
            .padding(.horizontal, 11).padding(.top, 9).padding(.bottom, 8)
            .background(RoundedRectangle(cornerRadius: PawRadius.card, style: .continuous).fill(Color.card))
        } else {
            EmptyState(symbol: "note.text", title: "No notes yet", button: "New Note") { service.create() }
                .background(RoundedRectangle(cornerRadius: PawRadius.card, style: .continuous).fill(Color.card))
        }
    }

    private func icon(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(Color.dim).frame(width: 16, height: 16).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).help(help).accessibilityLabel(help)
    }
}

final class ClaimingTextView: NSTextView {
    override func mouseDown(with event: NSEvent) {
        claimKeyboard()
        super.mouseDown(with: event)
    }
    override var needsPanelToBecomeKey: Bool { true }
}

struct NoteEditor: NSViewRepresentable {
    let id: UUID
    let text: String
    let onChange: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        let view = ClaimingTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        view.isRichText = false
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.insertionPointColor = .white
        view.allowsUndo = true
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.delegate = context.coordinator
        view.setAccessibilityLabel("Note text")
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        context.coordinator.onChange = onChange
        if context.coordinator.id != id || view.string != text {
            context.coordinator.id = id
            view.string = text
            view.undoManager?.removeAllActions()
            Coordinator.style(view)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var id: UUID?
        var onChange: (String) -> Void = { _ in }

        static func style(_ view: NSTextView) {
            guard let storage = view.textStorage else { return }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 2
            let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white, .paragraphStyle: paragraph]
            storage.setAttributes(body, range: NSRange(location: 0, length: storage.length))
            let ns = storage.string as NSString
            if ns.length > 0 {
                storage.addAttribute(.font, value: NSFont.systemFont(ofSize: 13, weight: .semibold), range: ns.lineRange(for: NSRange(location: 0, length: 0)))
            }
            view.typingAttributes = body
        }

        func textDidChange(_ note: Notification) {
            guard let view = note.object as? NSTextView else { return }
            if !view.hasMarkedText() { Self.style(view) }
            onChange(view.string)
        }
    }
}
