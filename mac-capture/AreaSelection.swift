import AppKit
import CoreGraphics

@MainActor
final class AreaSelection {
    struct Selection {
        let displayID: CGDirectDisplayID
        let screenSize: CGSize
        let rect: CGRect
    }

    private var windows: [SelectionWindow] = []
    private let onSelection: (Selection?) -> Void

    init(screens: [NSScreen], onSelection: @escaping (Selection?) -> Void) {
        self.onSelection = onSelection
        for screen in screens {
            guard let displayID = screen.captureDisplayID else { continue }
            let screenSize = screen.frame.size
            let window = SelectionWindow(
                contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false
            )
            window.setFrame(screen.frame, display: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.contentView = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size)) {
                [weak self] rect in
                self?.finish(rect.map { Selection(displayID: displayID, screenSize: screenSize, rect: $0) })
            }
            windows.append(window)
        }
    }

    func present() {
        guard let keyWindow = windows.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? windows.first else {
            finish(nil)
            return
        }
        NSApp.activate()
        windows.forEach { $0.orderFrontRegardless() }
        keyWindow.makeKey()
        keyWindow.makeFirstResponder(keyWindow.contentView)
    }

    private func finish(_ selection: Selection?) {
        windows.forEach { $0.close() }
        windows.removeAll()
        onSelection(selection)
    }
}

extension NSScreen {
    var captureDisplayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

final class RecordingBorder: NSPanel {
    init(screen: NSScreen, area: CGRect) {
        // ScreenCaptureKit uses a top-left origin. AppKit windows use global bottom-left coordinates.
        let captured = CGRect(
            x: screen.frame.minX + area.minX, y: screen.frame.maxY - area.maxY,
            width: area.width, height: area.height
        )
        let frame = captured.insetBy(dx: -4, dy: -4)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        setFrame(frame, display: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = BorderView(frame: CGRect(origin: .zero, size: frame.size))
    }

    private final class BorderView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            // Both strokes stay outside the crop, with a one-point gap on the inside.
            let outline = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
            NSColor.black.withAlphaComponent(0.8).setStroke()
            outline.lineWidth = 3
            outline.stroke()
            NSColor.systemOrange.setStroke()
            outline.lineWidth = 2
            outline.stroke()
        }
    }
}

private final class SelectionWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        contentView?.cancelOperation(sender)
    }
}

private final class SelectionView: NSView {
    private let onSelection: (CGRect?) -> Void
    private var anchor: CGPoint?
    private var selection = CGRect.zero

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(frame: CGRect, onSelection: @escaping (CGRect?) -> Void) {
        self.onSelection = onSelection
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        anchor = convert(event.locationInWindow, from: nil)
        selection = .zero
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        updateSelection(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        updateSelection(with: event)
        anchor = nil
        if selection.width >= 4, selection.height >= 4 {
            onSelection(selection.integral)
        } else {
            selection = .zero
            needsDisplay = true
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onSelection(nil)
    }

    override func keyDown(with event: NSEvent) {
        interpretKeyEvents([event])
    }

    private func updateSelection(with event: NSEvent) {
        guard let anchor else { return }
        let point = convert(event.locationInWindow, from: nil)
        selection = CGRect(
            x: min(anchor.x, point.x), y: min(anchor.y, point.y),
            width: abs(point.x - anchor.x), height: abs(point.y - anchor.y)
        ).intersection(bounds)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)
        let mask = NSBezierPath(rect: bounds)
        if !selection.isEmpty { mask.appendRect(selection) }
        mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.42).setFill()
        mask.fill()

        if !selection.isEmpty {
            NSColor.white.setStroke()
            NSBezierPath(rect: selection.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }

        let label = anchor == nil
            ? "Trascina per selezionare un’area   ·   Esc per annullare"
            : "\(Int(selection.integral.width)) × \(Int(selection.integral.height))"
        let hint = NSAttributedString(
            string: label,
            attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.white]
        )
        let size = hint.size()
        let box = CGRect(x: (bounds.width - size.width) / 2 - 16, y: 64, width: size.width + 32, height: size.height + 16)
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10).fill()
        hint.draw(at: CGPoint(x: box.minX + 16, y: box.minY + 8))
    }
}
