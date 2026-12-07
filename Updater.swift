import AppKit
import Security

// MARK: Check for Updates (Queet menu in the settings window)
//
// Asks GitHub for the latest version, downloads the DMG and replaces the app. It only installs
// if the new app is signed with the same certificate as the running one: that keeps the
// Accessibility permission intact, and a foreign file cannot pass itself off as an update.

enum Updater {
    static let source = URL(string: "https://api.github.com/repos/zzuuuiii/Queet/releases/latest")!

    @MainActor static func check() {
        Task { @MainActor in
            do {
                var request = URLRequest(url: source)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                let (data, _) = try await URLSession.shared.data(for: request)
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = json["tag_name"] as? String,
                      let files = json["assets"] as? [[String: Any]],
                      let dmg = files.first(where: { ($0["name"] as? String)?.hasSuffix(".dmg") == true }),
                      let url = (dmg["browser_download_url"] as? String).flatMap(URL.init(string:))
                else { throw UpdateError(L("Die Antwort von GitHub war unvollständig.", "GitHub’s response was incomplete.")) }
                let latest = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
                guard isNewer(latest, than: current) else {
                    notify(L("Queet ist aktuell.", "Queet is up to date."), L("Du hast die neueste Version (\(current)).", "You have the latest version (\(current)).")); return
                }
                let a = NSAlert()
                a.messageText = L("Queet \(latest) ist da.", "Queet \(latest) is available.")
                a.informativeText = L("Du hast \(current). Queet lädt die neue Version, ersetzt sich und startet neu.", "You have \(current). Queet will download the new version, replace itself and restart.")
                a.addButton(withTitle: L("Laden und installieren", "Download and Install")); a.addButton(withTitle: L("Später", "Later"))
                guard a.runModal() == .alertFirstButtonReturn else { return }
                try await install(url)
            } catch {
                notify(L("Update hat nicht geklappt.", "The update failed."), (error as? UpdateError)?.text ?? L("Keine Verbindung zu GitHub. Später noch einmal versuchen.", "Couldn’t reach GitHub. Try again later."))
            }
        }
    }

    struct UpdateError: Error { let text: String; init(_ t: String) { text = t } }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    @MainActor static func notify(_ title: String, _ text: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = text; a.runModal()
    }

    /// First certificate of the signature (nil for an invalid or ad-hoc signature)
    static func certificate(_ app: URL) -> Data? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess
        else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let d = info as? [String: Any],
              let cert = (d[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first
        else { return nil }
        return SecCertificateCopyData(cert) as Data
    }

    @discardableResult
    static func run(_ path: String, _ arguments: [String]) -> Int32 {
        let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit(); return p.terminationStatus
    }

    /// Runs the tool off the main thread so the UI stays responsive
    @discardableResult
    static func runAsync(_ path: String, _ arguments: [String]) async -> Int32 {
        await Task.detached { run(path, arguments) }.value
    }

    @MainActor static func install(_ url: URL) async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("Queet-Update-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }

        let (downloaded, _) = try await URLSession.shared.download(from: url)
        let dmg = folder.appendingPathComponent("Queet.dmg")
        try fm.moveItem(at: downloaded, to: dmg)
        let mount = folder.appendingPathComponent("dmg")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        guard await runAsync("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-mountpoint", mount.path, dmg.path]) == 0
        else { throw UpdateError(L("Die geladene Datei ließ sich nicht öffnen.", "The downloaded file could not be opened.")) }
        let new = folder.appendingPathComponent("Queet.app")
        let copied = await runAsync("/usr/bin/ditto", [mount.appendingPathComponent("Queet.app").path, new.path])
        await runAsync("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
        guard copied == 0 else { throw UpdateError(L("In der geladenen Datei fehlt Queet.", "Queet is missing from the downloaded file.")) }

        // Only install the same app from the same sender
        guard Bundle(url: new)?.bundleIdentifier == Bundle.main.bundleIdentifier,
              let old = certificate(Bundle.main.bundleURL), certificate(new) == old
        else { throw UpdateError(L("Die geladene Version ist nicht richtig signiert und wurde nicht installiert.", "The downloaded version is not signed correctly and was not installed.")) }

        let target = URL(fileURLWithPath: "/Applications/Queet.app")
        // Set the old version aside, put the new one in place, then remove the old one (not into the Trash)
        let aside = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        let previous = aside.appendingPathComponent("Queet.app")
        let hadOld = fm.fileExists(atPath: target.path)
        if hadOld { try fm.moveItem(at: target, to: previous) }
        do { try fm.copyItem(at: new, to: target) } catch {
            // Do not leave the user without an app: put the old one back
            if hadOld { try? fm.removeItem(at: target); try? fm.moveItem(at: previous, to: target) }
            try? fm.removeItem(at: aside)
            throw error
        }
        try? fm.removeItem(at: aside)
        await runAsync("/usr/bin/xattr", ["-dr", "com.apple.quarantine", target.path])

        // Quit the old version's background helper, start the new version
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != me }
        others.forEach { $0.terminate() }
        try? await Task.sleep(for: .seconds(1))
        others.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
        let config = NSWorkspace.OpenConfiguration(); config.createsNewApplicationInstance = true
        _ = try? await NSWorkspace.shared.openApplication(at: target, configuration: config)
        exit(0)
    }
}
