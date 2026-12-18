import AppKit
import KisaCore

/// Checks the GitHub releases of the Kisa repo for a newer version: shortly after launch and then
/// once a day. A new version shows one alert (per version) and an "Update Available" menu item.
@MainActor
final class UpdateChecker {
    static let shared = UpdateChecker()

    /// GitHub repository the releases come from.
    static let repo = "ofurtumi/kisa"
    static let interval: TimeInterval = 24 * 60 * 60

    struct Release: Decodable, Sendable {
        let tagName: String
        let htmlUrl: URL
        let body: String?
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
        struct Asset: Decodable, Sendable {
            let name: String
            let browserDownloadUrl: URL
        }
        var zip: URL? { assets.first { $0.name.hasPrefix("Kisa") && $0.name.hasSuffix(".zip") }?.browserDownloadUrl }
        var version: String { Version.parts(tagName).map(String.init).joined(separator: ".") }
    }

    /// A release newer than this build, if the last check found one.
    private(set) var available: Release?
    var onChange: (() -> Void)?
    private var timer: Timer?
    private var checking = false

    private let defaults = UserDefaults.standard
    private var lastCheck: Date? {
        get { defaults.object(forKey: "lastUpdateCheck") as? Date }
        set { defaults.set(newValue, forKey: "lastUpdateCheck") }
    }
    /// The version the user picked "Skip This Version" for.
    private var skipped: String? {
        get { defaults.string(forKey: "skippedUpdateVersion") }
        set { defaults.set(newValue, forKey: "skippedUpdateVersion") }
    }
    /// The last version we showed an alert for, so it isn't shown again every day.
    private var announced: String? {
        get { defaults.string(forKey: "announcedUpdateVersion") }
        set { defaults.set(newValue, forKey: "announcedUpdateVersion") }
    }

    static var currentVersion: String {
        // `-KisaPretendVersion 0.1.0` on the command line makes an older build, for testing the alert.
        UserDefaults.standard.string(forKey: "KisaPretendVersion")
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    func start() {
        Task {
            try? await Task.sleep(for: .seconds(5)) // let launch (and any permission prompt) settle first
            await checkIfDue()
        }
        // Hourly ticks catch the daily check even when the Mac slept through it.
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkIfDue() }
        }
    }

    private func checkIfDue() async {
        guard Prefs.checkForUpdates else { return }
        if let available, available.version != skipped, available.version != announced {
            present(available, userInitiated: false) // found earlier but couldn't be shown then
        }
        if let lastCheck, Date().timeIntervalSince(lastCheck) < Self.interval { return }
        await check(userInitiated: false)
    }

    /// `userInitiated` (menu / Settings): always reports the result, even "up to date" or an error.
    func check(userInitiated: Bool) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }

        let release: Release
        do {
            release = try await fetchLatest()
        } catch {
            NSLog("Kisa: update check failed \(error)")
            if userInitiated { info("Couldn’t check for updates", error.localizedDescription) }
            return
        }
        lastCheck = Date()

        let current = Self.currentVersion
        if !release.draft, !release.prerelease, Version.isNewer(release.version, than: current) {
            available = release
            onChange?()
            if userInitiated || (release.version != skipped && release.version != announced) {
                present(release, userInitiated: userInitiated)
            }
        } else {
            if available != nil { available = nil; onChange?() }
            if userInitiated { info("Kisa is up to date", "You have the latest version, \(current).") }
        }
    }

    private func fetchLatest() async throws -> Release {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Kisa-UpdateChecker", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw NSError(domain: "Kisa", code: code, userInfo: [NSLocalizedDescriptionKey:
                code == 404 ? "No releases were found on GitHub." : "GitHub answered with status \(code)."])
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Release.self, from: data)
    }

    /// Shows the update alert. Automatic alerts wait while a capture or recording is in progress.
    func present(_ release: Release, userInitiated: Bool = true) {
        if !userInitiated && (ScreenRecorder.shared.isRecording || NSApp.windows.contains { $0.level == .screenSaver && $0.isVisible && !$0.ignoresMouseEvents }) {
            return // the next hourly tick tries again
        }
        announced = release.version

        let alert = NSAlert()
        alert.messageText = "Kisa \(release.version) is available"
        var text = "You have \(Self.currentVersion)."
        let notes = Version.summary(ofNotes: release.body ?? "")
        if !notes.isEmpty { text += "\n\nWhat’s new:\n" + notes }
        text += "\n\nKisa will download the update, quit and reopen. Your settings, history and permissions carry over."
        alert.informativeText = text
        alert.icon = NSApp.applicationIconImage
        alert.addButton(withTitle: "Install and Relaunch")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Skip This Version")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task { await install(release) }
        case .alertThirdButtonReturn:
            skipped = release.version
        default:
            break
        }
    }

    private var installing = false

    private func install(_ release: Release) async {
        guard !installing else { return }
        if ScreenRecorder.shared.isRecording {
            info("Finish your recording first", "Stop the recording, then choose Update Available in the Kisa menu.")
            return
        }
        guard let zip = release.zip else {
            NSWorkspace.shared.open(release.htmlUrl)
            return
        }
        installing = true
        defer { installing = false }
        let progress = UpdateProgressPanel(version: release.version)
        progress.show()
        do {
            let app = Bundle.main.bundleURL
            try await UpdateInstaller.install(zipURL: zip, over: app)
            progress.close()
            UpdateInstaller.relaunch(app)
            NSApp.terminate(nil)
        } catch {
            progress.close()
            NSLog("Kisa: update install failed \(error)")
            let alert = NSAlert()
            alert.messageText = "Couldn’t install Kisa \(release.version)"
            alert.informativeText = error.localizedDescription + "\n\nYou can download it from the release page instead."
            alert.icon = NSApp.applicationIconImage
            alert.addButton(withTitle: "Open Download Page")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.htmlUrl) }
        }
    }

    private func info(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.icon = NSApp.applicationIconImage
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

/// A small "Updating Kisa…" window with a spinner, shown while the update downloads and installs.
@MainActor
private final class UpdateProgressPanel {
    private let panel: NSPanel

    init(version: String) {
        panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 300, height: 76),
                        styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        let label = NSTextField(labelWithString: "Updating to Kisa \(version)…")
        label.font = .systemFont(ofSize: 13, weight: .medium)
        let stack = NSStackView(views: [spinner, label])
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        panel.contentView = stack
    }

    func show() {
        panel.center()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() { panel.close() }
}
