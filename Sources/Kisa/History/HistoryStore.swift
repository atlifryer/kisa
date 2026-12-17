import AppKit
import AVFoundation
import ImageIO

struct HistoryEntry: Codable, Identifiable, Hashable {
    enum Kind: String, Codable { case screenshot, recording }

    let id: UUID
    let kind: Kind
    let date: Date
    /// Screenshots: a PNG owned by the history folder.
    let fileName: String?
    /// Recordings: the .mov in the user's save folder (not owned, never deleted by history).
    let externalPath: String?
    let thumbName: String
    let pixelWidth: Int
    let pixelHeight: Int
    let scale: Double
    var duration: Double?
}

/// Keeps every screenshot and recording for `retentionDays`, in
/// ~/Library/Application Support/Kisa/History.
@MainActor
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()
    static let retentionDays = 30

    @Published private(set) var entries: [HistoryEntry] = [] // oldest first
    @Published var toast: String?

    let directory: URL
    private var indexURL: URL { directory.appendingPathComponent("history.json") }
    private let thumbCache = NSCache<NSString, NSImage>()
    private var pruneTimer: Timer?

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        directory = support.appendingPathComponent("Kisa/History", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
        prune()
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            Task { @MainActor in HistoryStore.shared.prune() }
        }
    }

    // MARK: Files

    func fileURL(_ e: HistoryEntry) -> URL? {
        if let n = e.fileName { return directory.appendingPathComponent(n) }
        if let p = e.externalPath { return URL(fileURLWithPath: p) }
        return nil
    }

    private func thumbURL(_ e: HistoryEntry) -> URL { directory.appendingPathComponent(e.thumbName) }

    func thumbnail(_ e: HistoryEntry) -> NSImage? {
        let key = e.id.uuidString as NSString
        if let img = thumbCache.object(forKey: key) { return img }
        guard let img = NSImage(contentsOf: thumbURL(e)) else { return nil }
        thumbCache.setObject(img, forKey: key)
        return img
    }

    // MARK: Adding

    func add(_ capture: Capture) {
        guard Prefs.keepHistory else { return }
        let id = UUID()
        let dir = directory
        let fileName = "\(id.uuidString).png", thumbName = "\(id.uuidString)-thumb.png"
        Task {
            // PNG encoding of large (e.g. scrolling) captures is slow – keep it off the main thread.
            let ok = await Task.detached(priority: .utility) { () -> Bool in
                guard let data = Output.pngData(capture) else { return false }
                do {
                    try data.write(to: dir.appendingPathComponent(fileName))
                    if let thumb = Self.makeThumbnail(capture.image) {
                        try thumb.write(to: dir.appendingPathComponent(thumbName))
                    }
                    return true
                } catch { return false }
            }.value
            guard ok else { return }
            append(HistoryEntry(id: id, kind: .screenshot, date: Date(), fileName: fileName, externalPath: nil,
                                thumbName: thumbName, pixelWidth: capture.image.width, pixelHeight: capture.image.height,
                                scale: capture.scale, duration: nil))
        }
    }

    func addRecording(_ url: URL) {
        guard Prefs.keepHistory else { return }
        let id = UUID()
        let thumbName = "\(id.uuidString)-thumb.png"
        let thumbURL = directory.appendingPathComponent(thumbName)
        Task {
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 480, height: 480)
            let frame = try? await gen.image(at: .zero).image
            if let frame, let data = Self.pngData(frame) { try? data.write(to: thumbURL) }
            let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds)
            let size = (try? await asset.loadTracks(withMediaType: .video).first?.load(.naturalSize)) ?? .zero
            append(HistoryEntry(id: id, kind: .recording, date: Date(), fileName: nil, externalPath: url.path,
                                thumbName: thumbName, pixelWidth: Int(size.width), pixelHeight: Int(size.height),
                                scale: 1, duration: duration))
        }
    }

    private func append(_ e: HistoryEntry) {
        entries.append(e)
        save()
    }

    nonisolated private static func makeThumbnail(_ image: CGImage) -> Data? {
        let maxSide = 480.0
        // Very tall scrolling captures: keep the thumbnail readable by showing the top part.
        var src = image
        if Double(image.height) > Double(image.width) * 3, let top = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: image.width * 3)) {
            src = top
        }
        let scale = min(1, maxSide / Double(max(src.width, src.height)))
        let w = max(1, Int(Double(src.width) * scale)), h = max(1, Int(Double(src.height) * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage().flatMap(pngData)
    }

    nonisolated private static func pngData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    // MARK: Actions

    func loadCapture(_ e: HistoryEntry) -> Capture? {
        guard e.kind == .screenshot, let url = fileURL(e),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return Capture(image: img, scale: e.scale)
    }

    func copy(_ e: HistoryEntry) {
        switch e.kind {
        case .screenshot:
            guard let c = loadCapture(e) else { return }
            Output.copy(c)
        case .recording:
            guard let url = fileURL(e) else { return }
            Output.copyFile(url)
        }
        flash("Copied")
    }

    func open(_ e: HistoryEntry) {
        switch e.kind {
        case .screenshot:
            if let c = loadCapture(e) { EditorWindowController.open(c) }
        case .recording:
            if let url = fileURL(e) { NSWorkspace.shared.open(url) }
        }
    }

    func reveal(_ e: HistoryEntry) {
        guard let url = fileURL(e) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Removes the entry. Screenshot files belong to the history folder and are deleted;
    /// recordings stay in the user's save folder.
    func remove(_ e: HistoryEntry) {
        deleteFiles(e)
        entries.removeAll { $0.id == e.id }
        save()
    }

    func removeAll() {
        entries.forEach(deleteFiles)
        entries.removeAll()
        save()
    }

    private func deleteFiles(_ e: HistoryEntry) {
        let fm = FileManager.default
        if let n = e.fileName { try? fm.removeItem(at: directory.appendingPathComponent(n)) }
        try? fm.removeItem(at: thumbURL(e))
        thumbCache.removeObject(forKey: e.id.uuidString as NSString)
    }

    func prune() {
        let cutoff = Date().addingTimeInterval(-Double(Self.retentionDays) * 86_400)
        let fm = FileManager.default
        let stale = entries.filter { e in
            e.date < cutoff || fileURL(e).map { !fm.fileExists(atPath: $0.path) } ?? true
        }
        guard !stale.isEmpty else { return }
        stale.forEach(deleteFiles)
        let ids = Set(stale.map(\.id))
        entries.removeAll { ids.contains($0.id) }
        save()
    }

    func flash(_ s: String) {
        toast = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { [weak self] in
            if self?.toast == s { self?.toast = nil }
        }
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: indexURL) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        entries = (try? dec.decode([HistoryEntry].self, from: data)) ?? []
    }

    private func save() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(entries) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}
