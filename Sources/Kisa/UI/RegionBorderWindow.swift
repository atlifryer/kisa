import AppKit

/// A click-through frame drawn just outside a screen region (recording / scrolling capture).
/// It belongs to Kisa, so the capture filter excludes it from the output.
final class RegionBorderWindow: NSWindow {
    init(globalRect: CGRect, color: NSColor, dashed: Bool) {
        let frame = globalRect.insetBy(dx: -4, dy: -4)
        super.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(frame, display: false)
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = true
        hasShadow = false
        isReleasedWhenClosed = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = BorderView(color: color, dashed: dashed)
    }

    private final class BorderView: NSView {
        let color: NSColor
        let dashed: Bool
        init(color: NSColor, dashed: Bool) {
            self.color = color
            self.dashed = dashed
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2))
            path.lineWidth = 2
            if dashed { path.setLineDash([6, 4], count: 2, phase: 0) }
            color.setStroke()
            path.stroke()
        }
    }
}
