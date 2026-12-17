import AppKit
import KisaCore

enum OverlayMode {
    case screenshot, record, scrolling, measure
}

struct FrozenScreen {
    let screen: NSScreen
    let image: CGImage
}

struct SelectionResult {
    let screen: NSScreen
    /// Selected rect in the screen's local AppKit coordinates (points, origin bottom-left).
    let rect: CGRect
    let frozen: CGImage

    var scale: CGFloat { CGFloat(frozen.width) / screen.frame.width }

    var croppedImage: CGImage? {
        let s = scale
        let px = CGRect(x: rect.minX * s, y: (screen.frame.height - rect.maxY) * s,
                        width: rect.width * s, height: rect.height * s).integral
        return frozen.cropping(to: px)
    }
}

/// Shows a borderless window per screen displaying a frozen screenshot, and lets the
/// user drag a selection, or measure distances on screen.
@MainActor
final class OverlayController {
    private static var current: OverlayController?
    static var isActive: Bool { current != nil }

    private var windows: [OverlayWindow] = []
    private let completion: (SelectionResult?) -> Void

    static func run(mode: OverlayMode, frozen: [FrozenScreen], completion: @escaping (SelectionResult?) -> Void) {
        guard current == nil, !frozen.isEmpty else { return }
        let c = OverlayController(mode: mode, frozen: frozen, completion: completion)
        current = c
        c.show()
    }

    private init(mode: OverlayMode, frozen: [FrozenScreen], completion: @escaping (SelectionResult?) -> Void) {
        self.completion = completion
        windows = frozen.map { fs in
            let w = OverlayWindow(screen: fs.screen)
            let v = OverlayView(frame: CGRect(origin: .zero, size: fs.screen.frame.size), frozen: fs, mode: mode)
            v.onFinish = { [weak self] r in self?.finish(r) }
            w.contentView = v
            return w
        }
    }

    private func show() {
        NSApp.activate()
        let mouse = NSEvent.mouseLocation
        for w in windows { w.orderFrontRegardless() }
        let key = windows.first { $0.frame.contains(mouse) } ?? windows.first
        key?.makeKey()
        if let key, let v = key.contentView as? OverlayView {
            key.makeFirstResponder(v)
            v.setMouse(CGPoint(x: mouse.x - key.frame.minX, y: mouse.y - key.frame.minY))
        }
        NSCursor.crosshair.set()
    }

    private func finish(_ r: SelectionResult?) {
        for w in windows { w.orderOut(nil) }
        windows = []
        OverlayController.current = nil
        NSCursor.arrow.set()
        completion(r)
    }
}

final class OverlayWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class OverlayView: NSView {
    let frozen: FrozenScreen
    let mode: OverlayMode
    var onFinish: ((SelectionResult?) -> Void)?

    private var measuring: Bool
    private var pixels: PixelBuffer?
    private var mouse: CGPoint?
    private var dragStart: CGPoint?
    private var dragEnd: CGPoint?
    private var ruler: (CGPoint, CGPoint)?
    private var toast: String?
    private var toastWork: DispatchWorkItem?
    private let imgScale: CGFloat

    private let accent = NSColor(srgbRed: 1, green: 0.18, blue: 0.55, alpha: 1)

    init(frame: CGRect, frozen: FrozenScreen, mode: OverlayMode) {
        self.frozen = frozen
        self.mode = mode
        self.measuring = mode == .measure
        self.imgScale = CGFloat(frozen.image.width) / max(frame.width, 1)
        super.init(frame: frame)
        let img = frozen.image
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let pb = PixelBuffer(image: img)
            DispatchQueue.main.async { [weak self] in
                self?.pixels = pb
                self?.needsDisplay = true
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .activeAlways, .inVisibleRect, .mouseEnteredAndExited, .cursorUpdate],
                                       owner: self))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    // MARK: Coordinates

    private func point(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    /// View point → pixel (column, row-from-top) in the frozen image.
    private func pixel(_ p: CGPoint) -> (x: Int, y: Int) {
        let x = Int(p.x * imgScale), y = Int((bounds.height - p.y) * imgScale)
        return (min(max(x, 0), frozen.image.width - 1), min(max(y, 0), frozen.image.height - 1))
    }

    private func pixelAligned(_ r: CGRect) -> CGRect {
        let s = imgScale
        let x0 = (r.minX * s).rounded() / s, y0 = (r.minY * s).rounded() / s
        let x1 = (r.maxX * s).rounded() / s, y1 = (r.maxY * s).rounded() / s
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    private var selectionRect: CGRect? {
        guard !measuring, let a = dragStart, let b = dragEnd else { return nil }
        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        return pixelAligned(r.intersection(bounds))
    }

    // MARK: Events

    func setMouse(_ p: CGPoint) {
        mouse = p
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
    }

    override func mouseExited(with event: NSEvent) {
        mouse = nil
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        mouse = point(event)
        NSCursor.crosshair.set()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let p = point(event)
        dragStart = p
        dragEnd = p
        ruler = nil
        mouse = p
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let a = dragStart else { return }
        var p = point(event)
        if event.modifierFlags.contains(.shift) {
            if measuring {
                // Snap the ruler to horizontal / vertical.
                if abs(p.x - a.x) > abs(p.y - a.y) { p.y = a.y } else { p.x = a.x }
            } else {
                // Square selection.
                let side = max(abs(p.x - a.x), abs(p.y - a.y))
                p = CGPoint(x: a.x + (p.x >= a.x ? side : -side), y: a.y + (p.y >= a.y ? side : -side))
            }
        }
        dragEnd = p
        mouse = p
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let a = dragStart, let b = dragEnd else { return }
        let moved = hypot(b.x - a.x, b.y - a.y) > 3
        if measuring {
            if moved {
                ruler = (a, b)
            } else if let text = edgeMeasurementText(at: a) {
                copyString(text)
                showToast("Copied \(text)")
            }
            dragStart = nil
            dragEnd = nil
            needsDisplay = true
            return
        }
        let rect = moved ? (selectionRect ?? bounds) : bounds
        dragStart = nil
        dragEnd = nil
        guard rect.width >= 2, rect.height >= 2 else { needsDisplay = true; return }
        onFinish?(SelectionResult(screen: frozen.screen, rect: rect, frozen: frozen.image))
    }

    override func rightMouseDown(with event: NSEvent) { onFinish?(nil) }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53: // esc
            if measuring && ruler != nil { ruler = nil; needsDisplay = true } else { onFinish?(nil) }
        case 46: // M
            if mode == .screenshot || mode == .measure {
                measuring.toggle()
                ruler = nil
                dragStart = nil
                dragEnd = nil
                needsDisplay = true
            }
        case 8 where event.modifierFlags.contains(.command): // ⌘C copies current measurement
            if measuring, let m = mouse, let text = edgeMeasurementText(at: m) {
                copyString(text)
                showToast("Copied \(text)")
            }
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: Measurement helpers

    private func fmt(_ v: CGFloat) -> String {
        abs(v - v.rounded()) < 0.05 ? "\(Int(v.rounded()))" : String(format: "%.1f", v)
    }

    private func edgeBox(at p: CGPoint) -> EdgeBox? {
        guard let pixels else { return nil }
        let (x, y) = pixel(p)
        return EdgeScanner.box(in: pixels, x: x, y: y)
    }

    private func edgeMeasurementText(at p: CGPoint) -> String? {
        guard let box = edgeBox(at: p) else { return nil }
        return "\(fmt(CGFloat(box.width) / imgScale)) × \(fmt(CGFloat(box.height) / imgScale))"
    }

    private func copyString(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    private func showToast(_ s: String) {
        toast = s
        toastWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.toast = nil; self?.needsDisplay = true }
        toastWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: w)
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .high
        ctx.draw(frozen.image, in: bounds)

        if measuring {
            drawMeasure(ctx)
        } else {
            drawSelection(ctx)
        }
        drawHint(ctx)
        if let toast {
            drawPill(toast, center: CGPoint(x: bounds.midX, y: bounds.midY), font: .systemFont(ofSize: 15, weight: .semibold))
        }
    }

    private func drawSelection(_ ctx: CGContext) {
        if let r = selectionRect, r.width > 0, r.height > 0 {
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.4).cgColor)
            ctx.addRect(bounds)
            ctx.addRect(r)
            ctx.fillPath(using: .evenOdd)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(r.insetBy(dx: -0.5, dy: -0.5))

            let label = "\(fmt(r.width)) × \(fmt(r.height))"
            var c = CGPoint(x: r.maxX - 40, y: r.minY - 18)
            if c.y < 16 { c.y = r.minY + 18 }
            drawPill(label, center: c)
            if let m = mouse { drawLoupe(ctx, at: m) }
        } else {
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.12).cgColor)
            ctx.fill(bounds)
            if let m = mouse {
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor)
                ctx.setLineWidth(1)
                ctx.setLineDash(phase: 0, lengths: [4, 4])
                ctx.strokeLineSegments(between: [
                    CGPoint(x: 0, y: m.y.rounded() + 0.5), CGPoint(x: bounds.width, y: m.y.rounded() + 0.5),
                    CGPoint(x: m.x.rounded() + 0.5, y: 0), CGPoint(x: m.x.rounded() + 0.5, y: bounds.height),
                ])
                ctx.setLineDash(phase: 0, lengths: [])
                drawLoupe(ctx, at: m)
            }
        }
    }

    private func drawMeasure(_ ctx: CGContext) {
        let color = accent.cgColor
        if let m = mouse, dragStart == nil, let box = edgeBox(at: m) {
            let s = imgScale
            let left = CGFloat(box.minX) / s, right = CGFloat(box.maxX + 1) / s
            let top = bounds.height - CGFloat(box.minY) / s, bottom = bounds.height - CGFloat(box.maxY + 1) / s
            let y = (m.y * s).rounded(.down) / s + 0.5 / s, x = (m.x * s).rounded(.down) / s + 0.5 / s
            ctx.setStrokeColor(color)
            ctx.setLineWidth(1)
            ctx.strokeLineSegments(between: [
                CGPoint(x: left, y: y), CGPoint(x: right, y: y),
                CGPoint(x: x, y: bottom), CGPoint(x: x, y: top),
                // End ticks
                CGPoint(x: left + 0.5, y: y - 5), CGPoint(x: left + 0.5, y: y + 5),
                CGPoint(x: right - 0.5, y: y - 5), CGPoint(x: right - 0.5, y: y + 5),
                CGPoint(x: x - 5, y: bottom + 0.5), CGPoint(x: x + 5, y: bottom + 0.5),
                CGPoint(x: x - 5, y: top - 0.5), CGPoint(x: x + 5, y: top - 0.5),
            ])
            let w = CGFloat(box.width) / s, h = CGFloat(box.height) / s
            drawPill("\(fmt(w)) × \(fmt(h))", center: clampedLabel(CGPoint(x: m.x + 50, y: m.y - 22)),
                     background: accent.withAlphaComponent(0.95))
            drawLoupe(ctx, at: m)
        }

        let line: (CGPoint, CGPoint)? = ruler ?? {
            if let a = dragStart, let b = dragEnd { return (a, b) }
            return nil
        }()
        if let (a, b) = line {
            ctx.setStrokeColor(color)
            ctx.setLineWidth(1.5)
            ctx.strokeLineSegments(between: [a, b])
            ctx.setFillColor(color)
            for p in [a, b] { ctx.fillEllipse(in: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)) }
            let dx = abs(b.x - a.x), dy = abs(b.y - a.y), len = hypot(dx, dy)
            var text = "\(fmt(len)) pt"
            if dx > 1 && dy > 1 { text += "  ·  \(fmt(dx)) × \(fmt(dy))" }
            drawPill(text, center: clampedLabel(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 + 18)),
                     background: accent.withAlphaComponent(0.95))
        }
    }

    private func clampedLabel(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 70), bounds.width - 70), y: min(max(p.y, 16), bounds.height - 16))
    }

    private func drawLoupe(_ ctx: CGContext, at m: CGPoint) {
        let cells = 15
        let size: CGFloat = 120
        let cell = size / CGFloat(cells)
        let (px, py) = pixel(m)
        let half = cells / 2
        let src = CGRect(x: px - half, y: py - half, width: cells, height: cells)
        let imageRect = CGRect(x: 0, y: 0, width: frozen.image.width, height: frozen.image.height)
        let clipped = src.intersection(imageRect)

        var origin = CGPoint(x: m.x + 24, y: m.y - 24 - size)
        if origin.x + size > bounds.width - 8 { origin.x = m.x - 24 - size }
        if origin.y < 40 { origin.y = m.y + 24 }
        let lr = CGRect(origin: origin, size: CGSize(width: size, height: size))
        let shape = CGPath(roundedRect: lr, cornerWidth: 10, cornerHeight: 10, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: NSColor.black.withAlphaComponent(0.5).cgColor)
        ctx.addPath(shape)
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        ctx.interpolationQuality = .none
        if !clipped.isNull, let sub = frozen.image.cropping(to: clipped) {
            let dx = (clipped.minX - src.minX) * cell
            let dTop = (clipped.minY - src.minY) * cell
            let dest = CGRect(x: lr.minX + dx, y: lr.maxY - dTop - clipped.height * cell,
                              width: clipped.width * cell, height: clipped.height * cell)
            ctx.draw(sub, in: dest)
        }
        // Pixel grid
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.08).cgColor)
        ctx.setLineWidth(0.5)
        for i in 1..<cells {
            let o = CGFloat(i) * cell
            ctx.strokeLineSegments(between: [CGPoint(x: lr.minX + o, y: lr.minY), CGPoint(x: lr.minX + o, y: lr.maxY),
                                             CGPoint(x: lr.minX, y: lr.minY + o), CGPoint(x: lr.maxX, y: lr.minY + o)])
        }
        let center = CGRect(x: lr.minX + CGFloat(half) * cell, y: lr.minY + CGFloat(half) * cell, width: cell, height: cell)
        ctx.setStrokeColor(NSColor.black.cgColor)
        ctx.setLineWidth(2)
        ctx.stroke(center.insetBy(dx: -1, dy: -1))
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(center)
        ctx.restoreGState()

        ctx.addPath(shape)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokePath()

        // Coordinates (points, origin top-left of this screen) and colour under cursor.
        var info = "\(Int(m.x)), \(Int(bounds.height - m.y))"
        if let pixels {
            let c = pixels.rgb(x: px, y: py)
            info += "   #" + String(format: "%02X%02X%02X", c.r, c.g, c.b)
        }
        drawPill(info, center: CGPoint(x: lr.midX, y: lr.minY - 14), font: .monospacedDigitSystemFont(ofSize: 11, weight: .medium))
    }

    private func drawHint(_ ctx: CGContext) {
        // Only on the screen the mouse is on.
        guard mouse != nil || dragStart != nil else { return }
        let text: String
        switch (mode, measuring) {
        case (_, true):
            text = "Hover to measure  ·  Drag for a ruler (⇧ to snap)  ·  Click to copy" + (mode == .screenshot || mode == .measure ? "  ·  M capture" : "") + "  ·  Esc"
        case (.screenshot, _), (.measure, _):
            text = "Drag to capture  ·  Click for full screen  ·  ⇧ square  ·  M measure  ·  Esc"
        case (.record, _):
            text = "Drag to select the recording area  ·  Click for full screen  ·  Esc"
        case (.scrolling, _):
            text = "Drag over the content you want to scroll  ·  Esc"
        }
        drawPill(text, center: CGPoint(x: bounds.midX, y: bounds.height - 60), font: .systemFont(ofSize: 13, weight: .medium))
    }

    private func drawPill(_ text: String, center: CGPoint, font: NSFont = .systemFont(ofSize: 12, weight: .semibold),
                          background: NSColor = NSColor.black.withAlphaComponent(0.75)) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attrs)
        let pad = CGSize(width: 10, height: 5)
        var r = CGRect(x: center.x - size.width / 2 - pad.width, y: center.y - size.height / 2 - pad.height,
                       width: size.width + pad.width * 2, height: size.height + pad.height * 2)
        r.origin.x = min(max(r.origin.x, 4), bounds.width - r.width - 4)
        r.origin.y = min(max(r.origin.y, 4), bounds.height - r.height - 4)
        let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        background.setFill()
        path.fill()
        (text as NSString).draw(at: CGPoint(x: r.minX + pad.width, y: r.minY + pad.height), withAttributes: attrs)
    }
}
