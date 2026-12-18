import AppKit
import UniformTypeIdentifiers

/// A captured image plus its backing scale (2 on Retina), so we can paste/save at the right size.
struct Capture {
    let image: CGImage
    let scale: CGFloat

    var pointSize: CGSize { CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale) }
    var nsImage: NSImage { NSImage(cgImage: image, size: pointSize) }
}

enum Prefs {
    private static let d = UserDefaults.standard

    static var copyToClipboard: Bool {
        get { d.object(forKey: "copyToClipboard") as? Bool ?? true }
        set { d.set(newValue, forKey: "copyToClipboard") }
    }
    static var saveAfterCapture: Bool {
        get { d.object(forKey: "saveAfterCapture") as? Bool ?? false }
        set { d.set(newValue, forKey: "saveAfterCapture") }
    }
    static var playSound: Bool {
        get { d.object(forKey: "playSound") as? Bool ?? true }
        set { d.set(newValue, forKey: "playSound") }
    }
    static var keepHistory: Bool {
        get { d.object(forKey: "keepHistory") as? Bool ?? true }
        set { d.set(newValue, forKey: "keepHistory") }
    }
    static var checkForUpdates: Bool {
        get { d.object(forKey: "checkForUpdates") as? Bool ?? true }
        set { d.set(newValue, forKey: "checkForUpdates") }
    }
    static var showClicks: Bool {
        get { d.object(forKey: "showClicks") as? Bool ?? true }
        set { d.set(newValue, forKey: "showClicks") }
    }
    /// The last area selected in the overlay, for Repeat Last Area: the display and the rect in that
    /// screen's local coordinates (points, origin bottom-left).
    static var lastArea: (displayID: CGDirectDisplayID, rect: CGRect)? {
        get {
            guard let v = d.dictionary(forKey: "lastArea"), let id = v["display"] as? Int,
                  let r = v["rect"] as? [Double], r.count == 4 else { return nil }
            return (CGDirectDisplayID(id), CGRect(x: r[0], y: r[1], width: r[2], height: r[3]))
        }
        set {
            guard let newValue else { d.removeObject(forKey: "lastArea"); return }
            let r = newValue.rect
            d.set(["display": Int(newValue.displayID), "rect": [r.minX, r.minY, r.width, r.height]], forKey: "lastArea")
        }
    }
    static var catPhotographer: Bool {
        get { d.object(forKey: "catPhotographer") as? Bool ?? true }
        set { d.set(newValue, forKey: "catPhotographer") }
    }
    static var catStyle: CatStyle {
        get { d.string(forKey: "catStyle").flatMap(CatStyle.init(rawValue:)) ?? .model3D }
        set { d.set(newValue.rawValue, forKey: "catStyle") }
    }
    static var saveDirectory: URL {
        get {
            if let p = d.string(forKey: "saveDirectory") { return URL(fileURLWithPath: p, isDirectory: true) }
            return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first!
        }
        set { d.set(newValue.path, forKey: "saveDirectory") }
    }
}

enum Output {
    static func filename(_ prefix: String, ext: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "\(prefix) \(f.string(from: Date())).\(ext)"
    }

    private static func rep(_ c: Capture) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(cgImage: c.image)
        rep.size = c.pointSize // embeds 144 dpi for Retina so it pastes/opens at the right size
        return rep
    }

    static func pngData(_ c: Capture) -> Data? {
        rep(c).representation(using: .png, properties: [:])
    }

    static func copy(_ c: Capture) {
        let r = rep(c)
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        if let png = r.representation(using: .png, properties: [:]) { item.setData(png, forType: .png) }
        if let tiff = r.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        pb.writeObjects([item])
    }

    static func copyFile(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
    }

    @discardableResult
    static func save(_ c: Capture, to dir: URL = Prefs.saveDirectory) -> URL? {
        guard let data = pngData(c) else { return nil }
        let url = uniqueURL(dir.appendingPathComponent(filename("Screenshot", ext: "png")))
        do { try data.write(to: url); return url } catch {
            NSLog("Kisa: save failed \(error)")
            return nil
        }
    }

    static func saveWithPanel(_ c: Capture, window: NSWindow?) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = filename("Screenshot", ext: "png")
        panel.directoryURL = Prefs.saveDirectory
        let handler: (NSApplication.ModalResponse) -> Void = { resp in
            guard resp == .OK, let url = panel.url, let data = pngData(c) else { return }
            try? data.write(to: url)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handler) } else { handler(panel.runModal()) }
    }

    /// A temp PNG used for drag & drop out of the app.
    static func tempFile(_ c: Capture) -> URL? {
        guard let data = pngData(c) else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Kisa", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(filename("Screenshot", ext: "png"))
        do { try data.write(to: url); return url } catch { return nil }
    }

    static func uniqueURL(_ url: URL) -> URL {
        var candidate = url
        var i = 2
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent().appendingPathComponent("\(base) (\(i)).\(ext)")
            i += 1
        }
        return candidate
    }

    static func playShutter() {
        guard Prefs.playSound else { return }
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        if FileManager.default.fileExists(atPath: path) {
            NSSound(contentsOfFile: path, byReference: true)?.play()
        } else {
            NSSound(named: "Tink")?.play()
        }
    }
}
