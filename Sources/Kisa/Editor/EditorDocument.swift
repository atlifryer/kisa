import AppKit
import CoreImage
import SwiftUI

@MainActor
final class EditorDocument: ObservableObject {
    let base: CGImage
    let scale: CGFloat
    let pixelated: CGImage?
    var imageRect: CGRect { CGRect(x: 0, y: 0, width: base.width, height: base.height) }

    @Published var annotations: [Annotation] = []
    @Published var crop: CGRect?
    @Published var cropDraft: CGRect?
    @Published var selectedID: UUID?
    @Published var toast: String?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    @Published var tool: Tool = .arrow {
        didSet {
            if tool != .crop { cropDraft = nil }
            if tool != .select { selectedID = nil }
        }
    }
    @Published var color: RGBA = RGBA.palette[0] {
        didSet { updateSelected { $0.color = color } }
    }
    @Published var strokeSize: StrokeSize = .medium {
        didSet {
            updateSelected {
                if $0.kind == .text { $0.fontSize = fontSizePx } else { $0.width = lineWidthPx }
            }
        }
    }

    private struct Snapshot { var annotations: [Annotation]; var crop: CGRect? }
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []

    init(capture: Capture) {
        base = capture.image
        scale = capture.scale
        pixelated = Self.makePixelated(capture.image)
    }

    var lineWidthPx: CGFloat { strokeSize.points * scale }
    var fontSizePx: CGFloat { strokeSize.font * scale }
    var nextNumber: Int { (annotations.filter { $0.kind == .counter }.map(\.number).max() ?? 0) + 1 }
    var selected: Annotation? { annotations.first { $0.id == selectedID } }

    private static func makePixelated(_ img: CGImage) -> CGImage? {
        let ci = CIImage(cgImage: img)
        let blockSize = max(8, Double(max(img.width, img.height)) / 70)
        let out = ci.clampedToExtent()
            .applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: blockSize, kCIInputCenterKey: CIVector(x: 0, y: 0)])
            .cropped(to: ci.extent)
        return CIContext().createCGImage(out, from: ci.extent)
    }

    // MARK: Undo

    func checkpoint() {
        undoStack.append(Snapshot(annotations: annotations, crop: crop))
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        syncUndoFlags()
    }

    func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(Snapshot(annotations: annotations, crop: crop))
        annotations = s.annotations
        crop = s.crop
        selectedID = nil
        syncUndoFlags()
    }

    func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(Snapshot(annotations: annotations, crop: crop))
        annotations = s.annotations
        crop = s.crop
        selectedID = nil
        syncUndoFlags()
    }

    private func syncUndoFlags() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    // MARK: Editing

    func add(_ a: Annotation) {
        checkpoint()
        annotations.append(a)
    }

    func replace(_ a: Annotation) {
        guard let i = annotations.firstIndex(where: { $0.id == a.id }) else { return }
        checkpoint()
        annotations[i] = a
    }

    func remove(id: UUID) {
        guard annotations.contains(where: { $0.id == id }) else { return }
        checkpoint()
        annotations.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
    }

    func deleteSelected() {
        if let id = selectedID { remove(id: id) }
    }

    /// Moves without a checkpoint (the caller checkpoints once per drag).
    func move(id: UUID, by d: CGVector) {
        guard let i = annotations.firstIndex(where: { $0.id == id }) else { return }
        annotations[i].move(by: d)
    }

    private func updateSelected(_ change: (inout Annotation) -> Void) {
        guard let id = selectedID, let i = annotations.firstIndex(where: { $0.id == id }) else { return }
        checkpoint()
        change(&annotations[i])
    }

    func applyCrop() {
        guard let d = cropDraft?.intersection(imageRect).integral, d.width >= 4, d.height >= 4 else { return }
        checkpoint()
        crop = d
        cropDraft = nil
        tool = .select
    }

    func resetCrop() {
        guard crop != nil else { return }
        checkpoint()
        crop = nil
        cropDraft = nil
    }

    // MARK: Export

    func render() -> CGImage? {
        let c = (crop ?? imageRect).integral
        let cs: CGColorSpace = (base.colorSpace?.model == .rgb ? base.colorSpace : nil) ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: Int(c.width), height: Int(c.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: c.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -c.minX, y: -c.minY)
        ctx.interpolationQuality = .high
        AnnotationRenderer.drawImage(base, in: imageRect, ctx: ctx)
        for a in annotations {
            AnnotationRenderer.draw(a, ctx: ctx, pixelated: pixelated, imageRect: imageRect, shadowUnit: scale)
        }
        return ctx.makeImage()
    }

    var renderedCapture: Capture? { render().map { Capture(image: $0, scale: scale) } }

    func copyToClipboard() {
        guard let c = renderedCapture else { return }
        Output.copy(c)
        flash("Copied to clipboard")
    }

    func save(window: NSWindow?) {
        guard let c = renderedCapture else { return }
        Output.saveWithPanel(c, window: window)
    }

    func flash(_ s: String) {
        toast = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            if self?.toast == s { self?.toast = nil }
        }
    }
}
