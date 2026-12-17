import AppKit
import SwiftUI

/// The drawing surface of the editor. Annotations live in image pixel space (y down);
/// this view maps that space to fit-to-window.
final class CanvasView: NSView, NSTextFieldDelegate {
    var doc: EditorDocument!

    private var draft: Annotation?
    private var dragLast: CGPoint?
    private var didCheckpointDrag = false
    private var cropStart: CGPoint?
    private var textField: NSTextField?
    private var textOrigin: CGPoint = .zero
    private var editingExisting: Annotation?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Layout

    private var contentRect: CGRect {
        doc.tool == .crop ? doc.imageRect : (doc.crop ?? doc.imageRect)
    }

    private var layoutInfo: (scale: CGFloat, origin: CGPoint) {
        let c = contentRect
        let avail = bounds.insetBy(dx: 28, dy: 28)
        var s = min(avail.width / max(c.width, 1), avail.height / max(c.height, 1))
        s = max(0.02, min(s, 1 / doc.scale)) // never enlarge beyond native size
        let size = CGSize(width: c.width * s, height: c.height * s)
        return (s, CGPoint(x: (bounds.midX - size.width / 2).rounded(), y: (bounds.midY - size.height / 2).rounded()))
    }

    private func toImage(_ v: CGPoint) -> CGPoint {
        let (s, o) = layoutInfo, c = contentRect
        return CGPoint(x: (v.x - o.x) / s + c.minX, y: (v.y - o.y) / s + c.minY)
    }

    private func toView(_ p: CGPoint) -> CGPoint {
        let (s, o) = layoutInfo, c = contentRect
        return CGPoint(x: (p.x - c.minX) * s + o.x, y: (p.y - c.minY) * s + o.y)
    }

    private func toView(_ r: CGRect) -> CGRect {
        let s = layoutInfo.scale
        let o = toView(r.origin)
        return CGRect(x: o.x, y: o.y, width: r.width * s, height: r.height * s)
    }

    override func resetCursorRects() {
        let cursor: NSCursor = switch doc.tool {
        case .select: .arrow
        case .text: .iBeam
        default: .crosshair
        }
        addCursorRect(bounds, cursor: cursor)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, doc != nil else { return }
        window?.invalidateCursorRects(for: self)
        let (s, o) = layoutInfo
        let c = contentRect
        let imgView = CGRect(origin: o, size: CGSize(width: c.width * s, height: c.height * s))

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 16, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(imgView)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.clip(to: imgView)
        ctx.translateBy(x: o.x, y: o.y)
        ctx.scaleBy(x: s, y: s)
        ctx.translateBy(x: -c.minX, y: -c.minY)
        ctx.interpolationQuality = s < 1 ? .high : .none
        AnnotationRenderer.drawImage(doc.base, in: doc.imageRect, ctx: ctx)
        let shadowUnit = s * doc.scale
        for a in doc.annotations where a.id != editingExisting?.id {
            AnnotationRenderer.draw(a, ctx: ctx, pixelated: doc.pixelated, imageRect: doc.imageRect, shadowUnit: shadowUnit)
        }
        if let d = draft {
            AnnotationRenderer.draw(d, ctx: ctx, pixelated: doc.pixelated, imageRect: doc.imageRect, shadowUnit: shadowUnit)
        }
        if doc.tool == .crop, let r = doc.cropDraft ?? doc.crop {
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
            ctx.addRect(doc.imageRect)
            ctx.addRect(r)
            ctx.fillPath(using: .evenOdd)
        }
        ctx.restoreGState()

        if doc.tool == .crop, let r = doc.cropDraft ?? doc.crop {
            let vr = toView(r)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(vr.insetBy(dx: -0.5, dy: -0.5))
            // Rule of thirds
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.35).cgColor)
            for i in 1...2 {
                let f = CGFloat(i) / 3
                ctx.strokeLineSegments(between: [
                    CGPoint(x: vr.minX + vr.width * f, y: vr.minY), CGPoint(x: vr.minX + vr.width * f, y: vr.maxY),
                    CGPoint(x: vr.minX, y: vr.minY + vr.height * f), CGPoint(x: vr.maxX, y: vr.minY + vr.height * f),
                ])
            }
            let label = "\(Int(r.width)) × \(Int(r.height))" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white]
            label.draw(at: CGPoint(x: vr.minX + 6, y: vr.minY + 4), withAttributes: attrs)
        }

        if let sel = doc.selected {
            let r = toView(sel.bounds).insetBy(dx: -4, dy: -4)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [5, 3])
            ctx.stroke(r)
        }
    }

    // MARK: Mouse

    private func hit(_ p: CGPoint) -> Annotation? {
        let tol = 6 / layoutInfo.scale
        return doc.annotations.reversed().first { $0.hitTest(p, tolerance: tol) }
    }

    private func clampToImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), doc.imageRect.maxX), y: min(max(p.y, 0), doc.imageRect.maxY))
    }

    override func mouseDown(with event: NSEvent) {
        commitTextField()
        window?.makeFirstResponder(self)
        let p = toImage(convert(event.locationInWindow, from: nil))
        let tool = doc.tool

        switch tool {
        case .select:
            if let a = hit(p) {
                if event.clickCount == 2, a.kind == .text {
                    beginTextEditing(at: a.start, existing: a)
                    return
                }
                doc.selectedID = a.id
                dragLast = p
                didCheckpointDrag = false
            } else {
                doc.selectedID = nil
            }
        case .text:
            if let a = hit(p), a.kind == .text {
                beginTextEditing(at: a.start, existing: a)
            } else {
                beginTextEditing(at: p, existing: nil)
            }
        case .counter:
            doc.add(Annotation(kind: .counter, start: p, end: p, color: doc.color, width: doc.lineWidthPx, number: doc.nextNumber))
        case .pen, .highlighter:
            draft = Annotation(kind: tool.kind!, points: [p], color: doc.color, width: doc.lineWidthPx)
        case .crop:
            let c = clampToImage(p)
            cropStart = c
            doc.cropDraft = CGRect(origin: c, size: .zero)
        case .arrow, .line, .rectangle, .ellipse, .pixelate:
            draft = Annotation(kind: tool.kind!, start: p, end: p, color: doc.color, width: doc.lineWidthPx)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = toImage(convert(event.locationInWindow, from: nil))
        let shift = event.modifierFlags.contains(.shift)

        if doc.tool == .select, let id = doc.selectedID, let last = dragLast {
            if !didCheckpointDrag { doc.checkpoint(); didCheckpointDrag = true }
            doc.move(id: id, by: CGVector(dx: p.x - last.x, dy: p.y - last.y))
            dragLast = p
        } else if doc.tool == .crop, let a = cropStart {
            var b = clampToImage(p)
            if shift {
                let side = max(abs(b.x - a.x), abs(b.y - a.y))
                b = clampToImage(CGPoint(x: a.x + (b.x >= a.x ? side : -side), y: a.y + (b.y >= a.y ? side : -side)))
            }
            doc.cropDraft = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        } else if var d = draft {
            switch d.kind {
            case .pen, .highlighter:
                d.points.append(p)
            case .arrow, .line:
                d.end = shift ? snapAngle(from: d.start, to: p) : p
            default:
                if shift {
                    let side = max(abs(p.x - d.start.x), abs(p.y - d.start.y))
                    d.end = CGPoint(x: d.start.x + (p.x >= d.start.x ? side : -side), y: d.start.y + (p.y >= d.start.y ? side : -side))
                } else {
                    d.end = p
                }
            }
            draft = d
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let d = draft {
            if d.isMeaningful { doc.add(d) }
            draft = nil
        }
        if doc.tool == .crop, let r = doc.cropDraft, r.width < 4 || r.height < 4 { doc.cropDraft = nil }
        dragLast = nil
        cropStart = nil
        needsDisplay = true
    }

    private func snapAngle(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
        return CGPoint(x: a.x + cos(angle) * len, y: a.y + sin(angle) * len)
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        switch Int(event.keyCode) {
        case 51, 117: // delete, forward delete
            doc.deleteSelected()
        case 36, 76: // return, enter
            if doc.tool == .crop { doc.applyCrop() }
        case 53: // esc
            draft = nil
            doc.cropDraft = nil
            doc.selectedID = nil
        case 123, 124, 125, 126: // arrows nudge selection
            guard let id = doc.selectedID else { return }
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 * doc.scale : doc.scale
            let d: CGVector = switch Int(event.keyCode) {
            case 123: CGVector(dx: -step, dy: 0)
            case 124: CGVector(dx: step, dy: 0)
            case 125: CGVector(dx: 0, dy: step)
            default: CGVector(dx: 0, dy: -step)
            }
            doc.checkpoint()
            doc.move(id: id, by: d)
        default:
            if mods.isEmpty, let ch = event.charactersIgnoringModifiers?.lowercased().first,
               let tool = Tool.allCases.first(where: { $0.key == ch }) {
                doc.tool = tool
            } else {
                super.keyDown(with: event)
            }
        }
        needsDisplay = true
    }

    // MARK: Text

    private func beginTextEditing(at p: CGPoint, existing: Annotation?) {
        commitTextField()
        let s = layoutInfo.scale
        let fontPx = existing?.fontSize ?? doc.fontSizePx
        let color = existing?.color ?? doc.color
        let tf = NSTextField(string: existing?.text ?? "")
        tf.isBordered = false
        tf.drawsBackground = false
        tf.focusRingType = .none
        tf.isBezeled = false
        tf.font = .systemFont(ofSize: fontPx * s, weight: .bold)
        tf.textColor = color.ns
        tf.delegate = self
        tf.cell?.wraps = false
        tf.cell?.isScrollable = true
        tf.placeholderString = "Type…"
        let v = toView(p)
        tf.frame = CGRect(x: v.x - 2, y: v.y, width: 80, height: ceil(fontPx * s * 1.35))
        addSubview(tf)
        textField = tf
        textOrigin = p
        editingExisting = existing
        fitTextField()
        window?.makeFirstResponder(tf)
        needsDisplay = true
    }

    private func fitTextField() {
        guard let tf = textField else { return }
        let text = tf.stringValue.isEmpty ? "Type…" : tf.stringValue
        let w = (text as NSString).size(withAttributes: [.font: tf.font!]).width
        tf.frame.size.width = max(60, w + 24)
    }

    func controlTextDidChange(_ obj: Notification) { fitTextField() }
    func controlTextDidEndEditing(_ obj: Notification) { commitTextField() }

    private func commitTextField() {
        guard let tf = textField else { return }
        textField = nil
        let text = tf.stringValue
        tf.removeFromSuperview()
        if var old = editingExisting {
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                doc.remove(id: old.id)
            } else if text != old.text {
                old.text = text
                doc.replace(old)
            }
        } else if !text.trimmingCharacters(in: .whitespaces).isEmpty {
            doc.add(Annotation(kind: .text, start: textOrigin, end: textOrigin, color: doc.color,
                               width: doc.lineWidthPx, text: text, fontSize: doc.fontSizePx))
        }
        editingExisting = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }
}

struct CanvasRepresentable: NSViewRepresentable {
    @ObservedObject var doc: EditorDocument

    func makeNSView(context: Context) -> CanvasView {
        let v = CanvasView()
        v.doc = doc
        DispatchQueue.main.async { v.window?.makeFirstResponder(v) }
        return v
    }

    func updateNSView(_ v: CanvasView, context: Context) {
        v.needsDisplay = true
    }
}
