import AppKit
import PawKit
import Quartz
import SwiftUI

struct ShelfPanel: View {
    let model: AppModel

    var body: some View {
        let shelf = model.shelf
        VStack(spacing: 0) {
            if shelf.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down").font(.system(size: 24)).foregroundStyle(Color.dim)
                    Text("Drop files here").font(.pawHeadline)
                    Text(shelf.status.isEmpty ? "Drag them to the notch, then drag them out wherever you need them." : shelf.status)
                        .font(.pawDetail).foregroundStyle(Color.dim)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: PawRadius.card, style: .continuous).strokeBorder(Color.fillSelected, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                .padding(.horizontal, 18).padding(.bottom, 14).padding(.top, 8)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 1) {
                        ForEach(shelf.items) { item in tile(item) }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(maxHeight: .infinity)
                footer.frame(height: 26).padding(.horizontal, 18).padding(.bottom, 13)
            }
        }
        .onDisappear { if model.visibleTab != .shelf { model.shelf.dropThumbnails() } }
    }

    private func tile(_ item: ShelfItem) -> some View {
        let selected = model.shelf.selection.contains(item.id)
        return VStack(spacing: 6) {
            Group {
                if item.missing {
                    Image(systemName: "questionmark.folder").font(.system(size: 26)).foregroundStyle(Color.dim)
                } else if let image = model.shelf.thumbnails[item.id] {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: PawRadius.small, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: PawRadius.small, style: .continuous).fill(Color.card)
                }
            }
            .frame(width: 46, height: 46)
            Text(item.name).font(.pawCaptionStrong).lineLimit(1).truncationMode(.tail)
        }
        .padding(.vertical, 6).padding(.horizontal, 4)
        .frame(width: 74)
        .background(RoundedRectangle(cornerRadius: PawRadius.control, style: .continuous).fill(selected ? Color.fillSelected : .clear))
        .overlay(DragHandle(item: item, shelf: model.shelf))
        .onAppear { if !model.isDemo { model.shelf.loadThumbnail(item) } }
        .opacity(item.missing ? 0.55 : 1)
        .help(item.missing ? "\(item.name) is missing. Select it and remove it from the shelf." : item.name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.missing ? "\(item.name), missing" : item.name)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var footer: some View {
        let shelf = model.shelf
        return HStack(spacing: 7) {
            Text(shelf.status.isEmpty ? shelf.summary : shelf.status)
                .font(.pawDetail).foregroundStyle(Color.dim).lineLimit(1)
            Spacer(minLength: 6)
            CircleButton(symbol: "eye", help: "Quick Look") { ShelfActions.shared.quickLook(urls) }
            CircleButton(symbol: "arrow.up.forward.square", help: "Open") { urls.forEach { NSWorkspace.shared.open($0) } }
            CircleButton(symbol: "folder", help: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            separator
            CircleButton(symbol: "square.and.arrow.up", help: "Share") { ShelfActions.shared.share(urls) }
            CircleButton(symbol: "dot.radiowaves.left.and.right", help: "AirDrop") {
                NSApp.activate(ignoringOtherApps: true)
                NSSharingService(named: .sendViaAirDrop)?.perform(withItems: urls)
            }
            separator
            CircleButton(symbol: "arrow.triangle.2.circlepath", help: "Convert image") { ShelfActions.shared.convertMenu(urls, shelf: shelf) }
            CircleButton(symbol: "doc.richtext", help: "Make PDF") { let u = urls; shelf.perform("Making PDF") { try ShelfOps.makePDF(u) } }
            CircleButton(symbol: "doc.zipper", help: "Compress") { let u = urls; shelf.perform("Compressing") { try ShelfOps.compress(u) } }
            CircleButton(symbol: "person.and.background.dotted", help: "Remove background") { let u = urls; shelf.perform("Removing background") { try ShelfOps.removeBackground(u) } }
            separator
            CircleButton(symbol: "xmark", help: "Remove from shelf") { shelf.remove(Set(shelf.targets.map(\.id))) }
        }
    }

    private var urls: [URL] { model.shelf.targetURLs }
    private var separator: some View { Rectangle().fill(Color.track).frame(width: 1, height: 18).padding(.horizontal, 2) }
}

/// Click selects, double-click opens, dragging copies the selection out.
struct DragHandle: NSViewRepresentable {
    let item: ShelfItem
    let shelf: ShelfService

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) { view.item = item; view.shelf = shelf }

    final class Handle: NSView, NSDraggingSource {
        var item: ShelfItem?
        weak var shelf: ShelfService?
        private var down: NSPoint?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { down = event.locationInWindow }

        override func mouseDragged(with event: NSEvent) {
            guard let start = down, let item, !item.missing, let shelf,
                  hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4 else { return }
            down = nil
            let group = (shelf.selection.contains(item.id) ? shelf.targets : [item]).filter { !$0.missing }
            let origin = convert(start, from: nil)
            let dragged = group.enumerated().map { index, entry -> NSDraggingItem in
                let d = NSDraggingItem(pasteboardWriter: entry.url as NSURL)
                let image = shelf.thumbnails[entry.id] ?? NSWorkspace.shared.icon(forFile: entry.url.path)
                d.setDraggingFrame(NSRect(x: origin.x - 22 + CGFloat(index * 6), y: origin.y - 22 - CGFloat(index * 6), width: 44, height: 44), contents: image)
                return d
            }
            IslandHolds.shared.begin(.dragOut)
            beginDraggingSession(with: dragged, event: event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            guard down != nil, let item, let shelf else { return }
            down = nil
            if event.clickCount >= 2 && !item.missing { NSWorkspace.shared.open(item.url) }
            else { shelf.click(item.id, command: event.modifierFlags.contains(.command), shift: event.modifierFlags.contains(.shift)) }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? .copy : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            IslandHolds.shared.end(.dragOut)
        }
    }
}

/// Actions that need AppKit delegates.
final class ShelfActions: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate, NSSharingServicePickerDelegate {
    static let shared = ShelfActions()
    private var previewing: [URL] = []
    private var picker: NSSharingServicePicker?
    private var convertTargets: ([URL], ShelfService?) = ([], nil)

    func quickLook(_ urls: [URL]) {
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        previewing = urls
        NSApp.activate(ignoringOtherApps: true)
        panel.dataSource = self
        panel.delegate = self
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewing.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { previewing[index] as NSURL }

    func share(_ urls: [URL]) {
        guard !urls.isEmpty, let window = NSApp.windows.first(where: { $0 is IslandPanel && $0.frame.contains(NSEvent.mouseLocation) }),
              let view = window.contentView else { return }
        let point = view.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        let p = NSSharingServicePicker(items: urls)
        p.delegate = self
        picker = p
        IslandHolds.shared.begin(.share)
        p.show(relativeTo: NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2), of: view, preferredEdge: .minY)
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        picker = nil
        // A chosen service may still be showing its own sheet; give the pointer time to get there.
        DispatchQueue.main.asyncAfter(deadline: .now() + (service == nil ? 0.2 : 8)) { IslandHolds.shared.end(.share) }
    }

    func convertMenu(_ urls: [URL], shelf: ShelfService) {
        convertTargets = (urls, shelf)
        let menu = NSMenu()
        for (index, format) in ShelfOps.formats.enumerated() {
            let item = NSMenuItem(title: "Convert to " + format.0, action: #selector(convert(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func convert(_ item: NSMenuItem) {
        let (urls, shelf) = convertTargets
        let format = ShelfOps.formats[item.tag]
        shelf?.perform("Converting") { try ShelfOps.convert(urls, to: format.1, ext: format.2) }
    }
}
