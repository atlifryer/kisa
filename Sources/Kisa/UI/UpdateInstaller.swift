import Foundation
import Security

/// Installs an update in place: downloads the release zip, checks that the app inside is signed
/// by the same certificate as the installed copy, and swaps it in. Because it's the same signer,
/// macOS keeps Kisa's permissions (Screen Recording, Accessibility) across the update.
enum UpdateInstaller {
    enum Failure: LocalizedError {
        case translocated
        case notWritable(String)
        case notSigned
        case download(Int)
        case unzip
        case noApp
        case wrongApp
        case badSignature

        var errorDescription: String? {
            switch self {
            case .translocated:
                "Kisa is running from a temporary location. Move Kisa to the Applications folder, open it from there, and try again."
            case .notWritable(let folder):
                "Kisa can’t write to \(folder)."
            case .notSigned:
                "This copy of Kisa isn’t signed with a certificate, so an update can’t be checked."
            case .download(let code):
                "The download failed (status \(code))."
            case .unzip:
                "The downloaded update couldn’t be unpacked."
            case .noApp:
                "The download doesn’t contain Kisa."
            case .wrongApp:
                "The download contains a different app."
            case .badSignature:
                "The update isn’t signed by the same developer as this copy of Kisa, so it wasn’t installed."
            }
        }
    }

    /// Replaces the app at `target` with the one in the zip at `zipURL`.
    static func install(zipURL: URL, over target: URL) async throws {
        let fm = FileManager.default
        // Opened straight from Downloads, macOS runs the app from a random read-only copy.
        if target.path.contains("/AppTranslocation/") { throw Failure.translocated }
        let folder = target.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: folder.path), fm.isWritableFile(atPath: target.path) else {
            throw Failure.notWritable(folder.path)
        }
        let requirement = try designatedRequirement(of: target)

        // A scratch folder on the same volume as the app, so the final swap is a rename.
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? fm.removeItem(at: work) }

        var request = URLRequest(url: zipURL)
        request.setValue("Kisa-Updater", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 60
        let (downloaded, response) = try await URLSession.shared.download(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure.download(status) }
        let zip = work.appendingPathComponent("update.zip")
        try fm.moveItem(at: downloaded, to: zip)

        let unpacked = work.appendingPathComponent("unpacked")
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path]) == 0 else { throw Failure.unzip }
        guard let app = findApp(named: target.lastPathComponent, in: unpacked) else { throw Failure.noApp }

        guard let newID = Bundle(url: app)?.bundleIdentifier, newID == Bundle(url: target)?.bundleIdentifier else {
            throw Failure.wrongApp
        }
        try verify(app, against: requirement)
        // Signature checked: the update gets the trust the installed copy already has.
        _ = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])

        _ = try fm.replaceItemAt(target, withItemAt: app)
    }

    /// Opens `app` once the current process has quit. Call `NSApp.terminate` right after.
    static func relaunch(_ app: URL) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$1\"", "sh", app.path]
        try? p.run()
    }

    // MARK: Code signing

    /// The installed app's designated requirement: its bundle ID and signing certificate.
    static func designatedRequirement(of app: URL) throws -> SecRequirement {
        var code: SecStaticCode?
        var req: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &req) == errSecSuccess, let req
        else { throw Failure.notSigned }
        var text: CFString?
        SecRequirementCopyString(req, [], &text)
        // Ad-hoc signatures pin the exact binary (cdhash), so no update could ever match.
        if (text as String?)?.contains("cdhash") ?? true { throw Failure.notSigned }
        return req
    }

    static func verify(_ app: URL, against requirement: SecRequirement) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw Failure.badSignature
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw Failure.badSignature
        }
    }

    // MARK: Helpers

    private static func findApp(named name: String, in folder: URL) -> URL? {
        // The release zip holds Kisa/Kisa.app; look a few levels down to be safe.
        var queue = [(folder, 0)]
        while !queue.isEmpty {
            let (dir, depth) = queue.removeFirst()
            let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            if let app = items.first(where: { $0.lastPathComponent == name }) { return app }
            if depth < 3 {
                for item in items where (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    && item.pathExtension != "app" {
                    queue.append((item, depth + 1))
                }
            }
        }
        return nil
    }

    @discardableResult
    private static func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
