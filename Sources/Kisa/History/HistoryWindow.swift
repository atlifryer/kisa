import AppKit
import SwiftUI

@MainActor
final class HistoryWindowController: NSWindowController, NSWindowDelegate {
    private static var instance: HistoryWindowController?

    /// The history shortcut and menu item: closes the window if it's open and in front, otherwise opens it
    /// (or brings it forward when it's hidden behind other apps' windows).
    static func toggle() {
        if let window = instance?.window, window.isVisible, !window.isMiniaturized, window.isKeyWindow, NSApp.isActive {
            window.performClose(nil)
        } else {
            show()
        }
    }

    static func show() {
        let c = instance ?? HistoryWindowController()
        instance = c
        NSApp.activate()
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
    }

    private init() {
        let win = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 620),
                           styleMask: [.titled, .closable, .resizable, .miniaturizable],
                           backing: .buffered, defer: false)
        win.title = "Capture History"
        win.minSize = CGSize(width: 520, height: 360)
        win.isReleasedWhenClosed = false
        win.setFrameAutosaveName("KisaHistory")
        super.init(window: win)
        win.contentView = NSHostingView(rootView: HistoryView(store: .shared))
        win.delegate = self
        if !win.setFrameUsingName("KisaHistory") { win.center() }
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        HistoryWindowController.instance = nil
    }
}

private enum HistoryFilter: String, CaseIterable, Identifiable {
    case all = "All", screenshots = "Screenshots", recordings = "Recordings"
    var id: String { rawValue }
}

struct HistoryView: View {
    @ObservedObject var store: HistoryStore
    @State private var filter: HistoryFilter = .all
    @State private var confirmClear = false

    private var items: [HistoryEntry] {
        store.entries.reversed().filter {
            switch filter {
            case .all: true
            case .screenshots: $0.kind == .screenshot
            case .recordings: $0.kind == .recording
            }
        }
    }

    /// Items grouped by day, newest day first.
    private var sections: [(title: String, items: [HistoryEntry])] {
        let cal = Calendar.current
        var out: [(Date, [HistoryEntry])] = []
        for e in items {
            let day = cal.startOfDay(for: e.date)
            if let i = out.firstIndex(where: { $0.0 == day }) { out[i].1.append(e) } else { out.append((day, [e])) }
        }
        let fmt = DateFormatter()
        fmt.dateStyle = .full
        fmt.timeStyle = .none
        return out.map { day, items in
            let title = cal.isDateInToday(day) ? "Today" : cal.isDateInYesterday(day) ? "Yesterday" : fmt.string(from: day)
            return (title, items)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("", selection: $filter) {
                    ForEach(HistoryFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 300)
                Spacer()
                Text("\(items.count) item\(items.count == 1 ? "" : "s") · kept for \(HistoryStore.retentionDays) days")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Clear All…") { confirmClear = true }
                    .disabled(store.entries.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
            Divider()

            if items.isEmpty {
                ContentUnavailableView(
                    "No captures yet",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("Screenshots and recordings from the last \(HistoryStore.retentionDays) days show up here.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 280), spacing: 16)],
                              alignment: .leading, spacing: 16, pinnedViews: [.sectionHeaders]) {
                        ForEach(sections, id: \.title) { section in
                            Section {
                                ForEach(section.items) { HistoryCell(entry: $0, store: store) }
                            } header: {
                                Text(section.title)
                                    .font(.headline)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 6)
                                    .background(.background)
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let t = store.toast {
                Text(t)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Capsule().fill(.black.opacity(0.75)))
                    .foregroundStyle(.white)
                    .padding(.bottom, 18)
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.toast)
        .confirmationDialog("Clear the whole capture history?", isPresented: $confirmClear) {
            Button("Clear All", role: .destructive) { store.removeAll() }
        } message: {
            Text("Screenshots in the history are deleted. Recordings stay in your save folder.")
        }
    }
}

private struct HistoryCell: View {
    let entry: HistoryEntry
    @ObservedObject var store: HistoryStore
    @State private var hovering = false

    private var timeText: String {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f.string(from: entry.date)
    }

    private var detailText: String {
        if entry.kind == .recording, let d = entry.duration, d.isFinite {
            let s = Int(d.rounded())
            return String(format: "%d:%02d", s / 60, s % 60)
        }
        let w = Int(Double(entry.pixelWidth) / entry.scale), h = Int(Double(entry.pixelHeight) / entry.scale)
        return "\(w) × \(h)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color(white: 0.13)
                if let thumb = store.thumbnail(entry) {
                    Image(nsImage: thumb)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(6)
                }
                if entry.kind == .recording && !hovering {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white.opacity(0.85))
                        .shadow(radius: 3)
                }
                if hovering {
                    Color.black.opacity(0.45)
                    HStack(spacing: 8) {
                        action("doc.on.doc", "Copy") { store.copy(entry) }
                        action(entry.kind == .recording ? "play.fill" : "pencil",
                               entry.kind == .recording ? "Open" : "Edit") { store.open(entry) }
                        action("folder", "Show in Finder") { store.reveal(entry) }
                        action("trash", "Remove from History") { store.remove(entry) }
                    }
                }
            }
            .aspectRatio(4 / 3, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.1)))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(count: 2) { store.open(entry) }
            .onDrag {
                store.fileURL(entry).flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider()
            }

            HStack {
                Image(systemName: entry.kind == .recording ? "video" : "photo")
                Text(timeText)
                Spacer()
                Text(detailText).monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .contextMenu {
            Button("Copy") { store.copy(entry) }
            Button(entry.kind == .recording ? "Open" : "Edit") { store.open(entry) }
            Button("Show in Finder") { store.reveal(entry) }
            Divider()
            Button("Remove from History", role: .destructive) { store.remove(entry) }
        }
    }

    private func action(_ symbol: String, _ help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.black)
                .frame(width: 30, height: 30)
                .background(Circle().fill(.white))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
