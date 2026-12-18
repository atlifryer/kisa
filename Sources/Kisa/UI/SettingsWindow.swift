import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private static var instance: SettingsWindowController?

    static func show() {
        let c = instance ?? SettingsWindowController()
        instance = c
        NSApp.activate()
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
    }

    private init() {
        let win = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 540, height: 640),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "Kisa Settings"
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.contentView = NSHostingView(rootView: SettingsView(shortcuts: .shared))
        win.delegate = self
        win.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        ShortcutStore.shared.endRecording()
        SettingsWindowController.instance = nil
    }
}

struct SettingsView: View {
    @ObservedObject var shortcuts: ShortcutStore
    @AppStorage("copyToClipboard") private var copyToClipboard = true
    @AppStorage("saveAfterCapture") private var saveAfterCapture = false
    @AppStorage("playSound") private var playSound = true
    @AppStorage("keepHistory") private var keepHistory = true
    @AppStorage("catPhotographer") private var catPhotographer = true
    @AppStorage("showClicks") private var showClicks = true
    @AppStorage("checkForUpdates") private var checkForUpdates = true
    @AppStorage("catStyle") private var catStyle = CatStyle.model3D
    @State private var folder = Prefs.saveDirectory

    var body: some View {
        Form {
            Section {
                ForEach(HotKeyAction.allCases) { action in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label(action.title, systemImage: action.symbol)
                            Spacer()
                            ShortcutRecorder(action: action, store: shortcuts)
                        }
                        if let msg = shortcuts.messages[action] {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } header: {
                Text("Keyboard Shortcuts")
            } footer: {
                HStack(alignment: .top) {
                    Text("Click a shortcut, then press the new keys. Esc cancels, ⌫ clears it. Shortcuts need ⌘ or ⌃.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Restore Defaults") { shortcuts.resetAll() }
                        .disabled(!shortcuts.isCustomized)
                }
            }

            Section("After Capture") {
                Toggle("Copy to clipboard", isOn: $copyToClipboard)
                Toggle("Save to folder", isOn: $saveAfterCapture)
                Toggle("Play sound", isOn: $playSound)
                Toggle("Keep capture history (\(HistoryStore.retentionDays) days)", isOn: $keepHistory)
            }

            Section {
                HStack(spacing: 12) {
                    ForEach(CatChoice.available) { choice in
                        CatCard(choice: choice, selected: catChoice == choice) { pick(choice) }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Cat Photographer")
            } footer: {
                Text("Pops up and takes a photo after each screenshot. Never in the picture. Click a cat to see it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Recording") {
                Toggle(isOn: $showClicks) {
                    Text("Show clicks")
                    Text("Draws a circle where you click, in the video and on screen.")
                }
            }

            Section("Save Folder") {
                HStack {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path))
                        .resizable()
                        .frame(width: 18, height: 18)
                    Text(folder.path(percentEncoded: false))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Choose…") { chooseFolder() }
                }
            }

            Section("Updates") {
                Toggle(isOn: $checkForUpdates) {
                    Text("Check for updates automatically")
                    Text("Once a day, from Kisa’s GitHub releases.")
                }
                HStack {
                    Text("Version \(UpdateChecker.currentVersion)")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Now") { Task { await UpdateChecker.shared.check(userInitiated: true) } }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 800)
    }

    private var catChoice: CatChoice {
        guard catPhotographer else { return .none }
        return catStyle == .model3D && CatModel.isAvailable ? .squishy : .drawn
    }

    private func pick(_ choice: CatChoice) {
        catPhotographer = choice != .none
        if let style = choice.style { catStyle = style }
        // Show it off: the chosen cat pops up and takes a picture.
        if let style = choice.style { CatPhotographer.play(style: style, onFlash: Output.playShutter) }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            Prefs.saveDirectory = url
            folder = url
        }
    }
}

struct ShortcutRecorder: View {
    let action: HotKeyAction
    @ObservedObject var store: ShortcutStore

    private var isRecording: Bool { store.recording == action }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                isRecording ? store.endRecording() : store.beginRecording(action)
            } label: {
                Text(isRecording ? "Type shortcut…" : (store.combo(action)?.display ?? "None"))
                    .font(.system(size: 12, weight: .medium).monospaced())
                    .foregroundStyle(isRecording ? Color.accentColor : (store.combo(action) == nil ? .secondary : .primary))
                    .frame(minWidth: 120)
            }
            .buttonStyle(.bordered)

            Button {
                store.set(action, action.defaultCombo)
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(.borderless)
            .help("Reset to \(action.defaultCombo.display)")
            .opacity(store.combo(action) == action.defaultCombo ? 0 : 1)
            .disabled(store.combo(action) == action.defaultCombo)
        }
    }
}

/// One cat in the picker: a little stage with the cat peeking up, its name, and a selection ring.
private struct CatCard: View {
    let choice: CatChoice
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.36, green: 0.42, blue: 0.95),
                                                      Color(red: 0.58, green: 0.36, blue: 0.86)],
                                             startPoint: .top, endPoint: .bottom))
                        .opacity(choice == .none ? 0.35 : 1)
                    if choice == .none {
                        Image(systemName: "moon.zzz.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(.white.opacity(0.85))
                    } else {
                        CatStagePreview(choice: choice, animating: hovering)
                            .padding(.top, 6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .frame(height: 104)

                Text(choice.name)
                    .font(.headline)
                Text(choice.blurb)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(hovering ? 0.06 : 0.03)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 2.5 : 1))
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.accentColor)
                        .padding(5)
                }
            }
            .scaleEffect(hovering ? 1.03 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hovering)
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("\(choice.name) cat")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
