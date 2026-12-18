import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    private static var openEditors: Set<EditorWindowController> = []
    let doc: EditorDocument

    static func open(_ capture: Capture) {
        let c = EditorWindowController(capture: capture)
        openEditors.insert(c)
        NSApp.activate()
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
    }

    static func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url,
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }
        // Use the DPI to recover the Retina scale (144 dpi → 2x).
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let dpi = (props?[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        open(Capture(image: img, scale: max(1, (dpi / 72).rounded())))
    }

    private init(capture: Capture) {
        doc = EditorDocument(capture: capture)
        let pts = capture.pointSize
        let vf = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let size = CGSize(width: min(max(pts.width + 80, 820), vf.width * 0.9),
                          height: min(max(pts.height + 140, 520), vf.height * 0.9))
        let win = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                           styleMask: [.titled, .closable, .resizable, .miniaturizable],
                           backing: .buffered, defer: false)
        win.title = "Kisa — \(capture.image.width) × \(capture.image.height)"
        win.isReleasedWhenClosed = false
        win.minSize = CGSize(width: 760, height: 400)
        super.init(window: win)
        win.contentView = NSHostingView(rootView: EditorView(doc: doc, window: { [weak win] in win }))
        win.delegate = self
        win.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        EditorWindowController.openEditors.remove(self)
        // With no other Kisa window left, hand focus back to the app you were in before the editor.
        let closing = window
        DispatchQueue.main.async {
            let others = NSApp.windows.contains { $0 !== closing && $0.isVisible && $0.styleMask.contains(.titled) }
            if !others { NSApp.hide(nil) }
        }
    }
}

struct EditorView: View {
    @ObservedObject var doc: EditorDocument
    let window: () -> NSWindow?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            ZStack(alignment: .bottom) {
                CanvasRepresentable(doc: doc)
                    .background(Color(nsColor: .underPageBackgroundColor))
                if let t = doc.toast {
                    Text(t)
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(Capsule().fill(.black.opacity(0.75)))
                        .foregroundStyle(.white)
                        .padding(.bottom, 18)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: doc.toast)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                ForEach(Tool.allCases) { tool in
                    Button { doc.tool = tool } label: {
                        Image(systemName: tool.symbol)
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 26)
                            .background(RoundedRectangle(cornerRadius: 6)
                                .fill(doc.tool == tool ? Color.accentColor : .clear))
                            .foregroundStyle(doc.tool == tool ? .white : .primary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(tool.title) (\(String(tool.key).uppercased()))")
                }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))

            HStack(spacing: 5) {
                ForEach(RGBA.palette, id: \.self) { c in
                    Button { doc.color = c } label: {
                        Circle()
                            .fill(c.color)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.5))
                            .frame(width: 16, height: 16)
                            .padding(2)
                            .overlay(Circle().strokeBorder(doc.color == c ? Color.accentColor : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                }
            }

            Picker("", selection: $doc.strokeSize) {
                ForEach(StrokeSize.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 96)
            .help("Stroke / text size")

            Spacer(minLength: 8)

            if doc.tool == .crop {
                if doc.cropDraft != nil {
                    Button("Apply Crop") { doc.applyCrop() }
                        .buttonStyle(.borderedProminent)
                }
                if doc.crop != nil {
                    Button("Reset Crop") { doc.resetCrop() }
                }
            }

            HStack(spacing: 4) {
                Button { doc.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!doc.canUndo)
                    .help("Undo (⌘Z)")
                Button { doc.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!doc.canRedo)
                    .help("Redo (⇧⌘Z)")
            }

            Button { doc.copyToClipboard() } label: { Label("Copy", systemImage: "doc.on.doc") }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .help("Copy image (⇧⌘C)")
            Button { doc.save(window: window()) } label: { Label("Save", systemImage: "square.and.arrow.down") }
                .keyboardShortcut("s", modifiers: .command)
                .buttonStyle(.borderedProminent)
                .help("Save as PNG (⌘S)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }
}
