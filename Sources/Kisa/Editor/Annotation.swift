import AppKit
import SwiftUI

struct RGBA: Equatable, Hashable {
    var r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1

    var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var ns: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }

    static let palette: [RGBA] = [
        RGBA(r: 1.00, g: 0.23, b: 0.19), // red
        RGBA(r: 1.00, g: 0.58, b: 0.00), // orange
        RGBA(r: 1.00, g: 0.84, b: 0.04), // yellow
        RGBA(r: 0.20, g: 0.78, b: 0.35), // green
        RGBA(r: 0.04, g: 0.52, b: 1.00), // blue
        RGBA(r: 0.69, g: 0.32, b: 0.87), // purple
        RGBA(r: 0.00, g: 0.00, b: 0.00), // black
        RGBA(r: 1.00, g: 1.00, b: 1.00), // white
    ]
}

enum Tool: String, CaseIterable, Identifiable {
    case select, arrow, line, rectangle, ellipse, pen, highlighter, text, counter, pixelate, crop
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .pen: "scribble"
        case .highlighter: "highlighter"
        case .text: "textformat"
        case .counter: "1.circle"
        case .pixelate: "square.grid.3x3.fill"
        case .crop: "crop"
        }
    }

    var key: Character {
        switch self {
        case .select: "v"
        case .arrow: "a"
        case .line: "l"
        case .rectangle: "r"
        case .ellipse: "o"
        case .pen: "p"
        case .highlighter: "h"
        case .text: "t"
        case .counter: "n"
        case .pixelate: "b"
        case .crop: "c"
        }
    }

    var title: String {
        switch self {
        case .select: "Select & Move"
        case .pixelate: "Pixelate"
        default: rawValue.capitalized
        }
    }

    var kind: AnnotationKind? {
        switch self {
        case .arrow: .arrow
        case .line: .line
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .pen: .pen
        case .highlighter: .highlighter
        case .text: .text
        case .counter: .counter
        case .pixelate: .pixelate
        case .select, .crop: nil
        }
    }
}

enum StrokeSize: String, CaseIterable, Identifiable {
    case small = "S", medium = "M", large = "L"
    var id: String { rawValue }
    /// Line width in points.
    var points: CGFloat { switch self { case .small: 2; case .medium: 4; case .large: 8 } }
    /// Font size in points.
    var font: CGFloat { switch self { case .small: 14; case .medium: 22; case .large: 36 } }
}

enum AnnotationKind {
    case arrow, line, rectangle, ellipse, pen, highlighter, text, counter, pixelate
}

/// All geometry is in image pixel coordinates, origin top-left.
struct Annotation: Identifiable {
    var id = UUID()
    var kind: AnnotationKind
    var start: CGPoint = .zero
    var end: CGPoint = .zero
    var points: [CGPoint] = []
    var color: RGBA
    var width: CGFloat
    var text: String = ""
    var number: Int = 0
    var fontSize: CGFloat = 0

    var rect: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    var counterRadius: CGFloat { max(14, width * 2.4) }

    var textAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: fontSize, weight: .bold), .foregroundColor: color.ns]
    }

    var textSize: CGSize { (text as NSString).size(withAttributes: textAttributes) }

    var bounds: CGRect {
        switch kind {
        case .pen, .highlighter:
            guard let f = points.first else { return .null }
            var r = CGRect(origin: f, size: .zero)
            for p in points { r = r.union(CGRect(origin: p, size: .zero)) }
            return r.insetBy(dx: -width * 2, dy: -width * 2)
        case .text:
            return CGRect(origin: start, size: textSize)
        case .counter:
            let r = counterRadius
            return CGRect(x: start.x - r, y: start.y - r, width: r * 2, height: r * 2)
        case .pixelate:
            return rect
        case .arrow, .line, .rectangle, .ellipse:
            return rect.insetBy(dx: -width * 1.5, dy: -width * 1.5)
        }
    }

    var isMeaningful: Bool {
        switch kind {
        case .pen, .highlighter: return points.count > 1
        case .text: return !text.isEmpty
        case .counter: return true
        default: return hypot(end.x - start.x, end.y - start.y) > 3
        }
    }

    func hitTest(_ p: CGPoint, tolerance t: CGFloat) -> Bool {
        let reach = width / 2 + t
        switch kind {
        case .arrow, .line:
            return distance(p, start, end) <= max(reach, width * 1.5)
        case .rectangle:
            let outer = rect.insetBy(dx: -reach, dy: -reach)
            let inner = rect.insetBy(dx: reach, dy: reach)
            return outer.contains(p) && (inner.isEmpty || !inner.contains(p))
        case .ellipse:
            let c = CGPoint(x: rect.midX, y: rect.midY)
            func inside(_ rx: CGFloat, _ ry: CGFloat) -> Bool {
                guard rx > 0, ry > 0 else { return false }
                let dx = (p.x - c.x) / rx, dy = (p.y - c.y) / ry
                return dx * dx + dy * dy <= 1
            }
            return inside(rect.width / 2 + reach, rect.height / 2 + reach) && !inside(rect.width / 2 - reach, rect.height / 2 - reach)
        case .pen, .highlighter:
            let r = kind == .highlighter ? width * 2.5 + t : reach
            guard points.count > 1 else { return points.first.map { hypot($0.x - p.x, $0.y - p.y) <= r } ?? false }
            for i in 1..<points.count where distance(p, points[i - 1], points[i]) <= r { return true }
            return false
        case .text, .counter, .pixelate:
            return bounds.insetBy(dx: -t, dy: -t).contains(p)
        }
    }

    mutating func move(by d: CGVector) {
        start.x += d.dx; start.y += d.dy
        end.x += d.dx; end.y += d.dy
        points = points.map { CGPoint(x: $0.x + d.dx, y: $0.y + d.dy) }
    }

    private func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}

/// Draws annotations into a context whose user space is image pixels with y pointing down.
enum AnnotationRenderer {
    /// Draws `image` into `rect` in a y-down context.
    static func drawImage(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    /// - Parameter shadowUnit: base-space units per image pixel (shadows ignore the CTM).
    static func draw(_ a: Annotation, ctx: CGContext, pixelated: CGImage?, imageRect: CGRect, shadowUnit: CGFloat) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        func shadow(_ strength: CGFloat = 0.35) {
            let u = shadowUnit * max(1, a.width / 4)
            ctx.setShadow(offset: CGSize(width: 0, height: -1.5 * u), blur: 4 * u,
                          color: NSColor.black.withAlphaComponent(strength).cgColor)
        }

        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(a.color.cg)
        ctx.setFillColor(a.color.cg)
        ctx.setLineWidth(a.width)

        switch a.kind {
        case .arrow:
            shadow()
            ctx.addPath(arrowPath(from: a.start, to: a.end, width: a.width))
            ctx.fillPath()

        case .line:
            shadow()
            ctx.strokeLineSegments(between: [a.start, a.end])

        case .rectangle:
            shadow()
            let radius = min(a.width, a.rect.width / 2, a.rect.height / 2)
            ctx.addPath(CGPath(roundedRect: a.rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.strokePath()

        case .ellipse:
            shadow()
            ctx.strokeEllipse(in: a.rect)

        case .pen:
            shadow(0.25)
            ctx.addPath(smoothPath(a.points))
            ctx.strokePath()

        case .highlighter:
            ctx.setBlendMode(.multiply)
            ctx.setStrokeColor(a.color.ns.withAlphaComponent(0.4).cgColor)
            ctx.setLineWidth(a.width * 5)
            ctx.setLineCap(.square)
            ctx.addPath(smoothPath(a.points))
            ctx.strokePath()

        case .text:
            shadow(0.3)
            let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ns
            (a.text as NSString).draw(at: a.start, withAttributes: a.textAttributes)
            NSGraphicsContext.restoreGraphicsState()

        case .counter:
            let r = a.counterRadius
            let circle = CGRect(x: a.start.x - r, y: a.start.y - r, width: r * 2, height: r * 2)
            ctx.saveGState()
            shadow()
            ctx.fillEllipse(in: circle)
            ctx.restoreGState()
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(max(1.5, r * 0.12))
            ctx.strokeEllipse(in: circle.insetBy(dx: r * 0.06, dy: r * 0.06))
            let isLight = a.color.r * 0.3 + a.color.g * 0.59 + a.color.b * 0.11 > 0.75
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: r * 1.1, weight: .bold),
                .foregroundColor: isLight ? NSColor.black : NSColor.white,
            ]
            let s = "\(a.number)" as NSString
            let size = s.size(withAttributes: attrs)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            s.draw(at: CGPoint(x: a.start.x - size.width / 2, y: a.start.y - size.height / 2), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

        case .pixelate:
            guard let pixelated, a.rect.width > 0, a.rect.height > 0 else { return }
            ctx.clip(to: a.rect)
            drawImage(pixelated, in: imageRect, ctx: ctx)
        }
    }

    /// A tapered arrow: thin tail, wide filled head.
    static func arrowPath(from s: CGPoint, to e: CGPoint, width w: CGFloat) -> CGPath {
        let dx = e.x - s.x, dy = e.y - s.y
        let len = max(hypot(dx, dy), 0.001)
        let u = CGPoint(x: dx / len, y: dy / len)
        let n = CGPoint(x: -u.y, y: u.x)
        let headLen = min(max(w * 4, 14), len * 0.6)
        let headHalf = max(w * 2.2, 8) * min(1, len / (headLen * 1.2))
        let shaftHalf = max(w * 0.6, 1.2)
        let tailHalf = shaftHalf * 0.35
        func p(_ base: CGPoint, _ along: CGFloat, _ side: CGFloat) -> CGPoint {
            CGPoint(x: base.x + u.x * along + n.x * side, y: base.y + u.y * along + n.y * side)
        }
        let path = CGMutablePath()
        path.move(to: p(s, 0, tailHalf))
        path.addLine(to: p(e, -headLen * 0.82, shaftHalf))
        path.addLine(to: p(e, -headLen, headHalf))
        path.addLine(to: e)
        path.addLine(to: p(e, -headLen, -headHalf))
        path.addLine(to: p(e, -headLen * 0.82, -shaftHalf))
        path.addLine(to: p(s, 0, -tailHalf))
        path.closeSubpath()
        return path
    }

    static func smoothPath(_ pts: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = pts.first else { return path }
        path.move(to: first)
        if pts.count < 3 {
            pts.dropFirst().forEach { path.addLine(to: $0) }
            return path
        }
        for i in 1..<pts.count - 1 {
            let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: pts[i])
        }
        path.addLine(to: pts[pts.count - 1])
        return path
    }
}
