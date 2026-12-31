import AppKit
import SwiftUI

/// Reasons that keep an open island from closing when the pointer leaves.
final class IslandHolds {
    enum Reason: Hashable { case dragIn, dragOut, menu, share, terminalPin, sampler }
    static let shared = IslandHolds()
    private(set) var active: Set<Reason> = []
    var onChange: (() -> Void)?
    /// Any hold ending may free an island: a pinned Terminal only counts on its own tab.
    var onRelease: (() -> Void)?

    func begin(_ reason: Reason) {
        if active.insert(reason).inserted { onChange?() }
    }
    func end(_ reason: Reason) {
        guard active.remove(reason) != nil else { return }
        onChange?()
        onRelease?()
    }
}

/// Non-activating panel above the menu bar that takes the keyboard only on request.
final class IslandPanel: NSPanel {
    private(set) var allowsKey = false
    var onKeyChange: ((Bool) -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        allowsToolTipsWhenApplicationIsInactive = true
        becomesKeyOnlyIfNeeded = true
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func takeKeyboard(for view: NSView) {
        allowsKey = true
        makeKey()
        if firstResponder !== view { makeFirstResponder(view) }
    }

    /// Hands the keyboard back to whatever had it.
    func releaseKeyboard() {
        guard allowsKey else { return }
        makeFirstResponder(nil)
        allowsKey = false
        if isKeyWindow {
            orderOut(nil)
            orderFrontRegardless()
        }
    }

    override func becomeKey() {
        super.becomeKey()
        onKeyChange?(true)
    }

    override func resignKey() {
        super.resignKey()
        allowsKey = false
        onKeyChange?(false)
    }

    /// Editing shortcuts without the app being active.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased() {
            let actions: [String: Selector] = ["x": #selector(NSText.cut(_:)), "c": #selector(NSText.copy(_:)),
                                              "v": #selector(NSText.paste(_:)), "a": #selector(NSText.selectAll(_:)),
                                              "z": flags.contains(.shift) ? Selector(("redo:")) : Selector(("undo:"))]
            if let action = actions[key] {
                if key == "z", let text = firstResponder as? NSTextView {
                    flags.contains(.shift) ? text.undoManager?.redo() : text.undoManager?.undo()
                    return true
                }
                if NSApp.sendAction(action, to: nil, from: self) { return true }
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Pointer tracking and file drops for the whole island.
final class IslandContentView: NSView {
    var onEnter: () -> Void = {}
    var onExit: () -> Void = {}
    var onDragEnter: () -> Bool = { false }
    var onDragExit: () -> Void = {}
    var onDrop: ([URL]) -> Bool = { _ in false }
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onEnter() }
    override func mouseExited(with event: NSEvent) { onExit() }

    private func urls(_ info: NSDraggingInfo) -> [URL] {
        // Our own shelf items being dragged out must not be re-added.
        if info.draggingSource is DragHandle.Handle { return [] }
        return info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        !urls(sender).isEmpty && onDragEnter() ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        urls(sender).isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { onDragExit() }
    override func draggingEnded(_ sender: NSDraggingInfo) { onDragExit() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { onDrop(urls(sender)) }
}
