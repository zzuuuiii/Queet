import AppKit
import Security

// MARK: Updates
//
// The background helper checks GitHub once a day and installs a new version silently: download the
// DMG, check it, replace the app, restart without a window. "Check for Updates…" in the settings
// window does the same on request. It only installs if the new app is signed with the same
// certificate as the running one: that keeps the Accessibility permission intact, and a foreign
// file cannot pass itself off as an update.
// Turn off the automatic check: defaults write com.zzuuuiii.queet auto-update -bool false

enum Updater {
    static let source = URL(string: ProcessInfo.processInfo.environment["QUEET_UPDATE_SOURCE"]
        ?? "https://api.github.com/repos/zzuuuiii/Queet/releases/latest")!
    static let target = URL(fileURLWithPath: "/Applications/Queet.app")
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    @MainActor static var busy = false

    struct UpdateError: Error { let text: String; init(_ t: String) { text = t } }

    /// Latest release on GitHub: version and DMG
    static func latest() async throws -> (version: String, dmg: URL) {
        var request = URLRequest(url: source, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await Net.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode ?? 200 == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let files = json["assets"] as? [[String: Any]],
              let dmg = files.first(where: { ($0["name"] as? String)?.hasSuffix(".dmg") == true }),
              let url = (dmg["browser_download_url"] as? String).flatMap(URL.init(string:))
        else { throw UpdateError(L("Die Antwort von GitHub war unvollständig.", "GitHub’s response was incomplete.")) }
        return (tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV")), url)
    }

    // MARK: Automatic (background helper)

    /// Check right away if due, then every hour whether a day has passed since the last successful check
    @MainActor static func startAutomatic() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { checkIfDue() }
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in MainActor.assumeIsolated { checkIfDue() } }
    }

    @MainActor static func checkIfDue() {
        guard !busy, defaults.object(forKey: "auto-update") as? Bool ?? true,
              Bundle.main.bundleURL.standardizedFileURL.path == target.path else { return }
        if let last = defaults.object(forKey: "update-geprueft") as? Date, Date().timeIntervalSince(last) < 86_400 { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                // Downloaded earlier but postponed: no new download
                if prepared == nil {
                    let (version, dmg) = try await latest()
                    guard isNewer(version, than: current) else { defaults.set(Date(), forKey: "update-geprueft"); return }
                    log("Update \(version) found, installing")
                    prepared = (version, try await prepare(dmg))
                }
                guard let (version, folder) = prepared else { return }
                // Not in the middle of quitting an app or while the settings window is open; else try again in an hour
                guard readyToRestart() else { log("Update postponed"); return }
                prepared = nil
                defer { try? FileManager.default.removeItem(at: folder) }
                let new = folder.appendingPathComponent("Queet.app")
                try await Task.detached { try replace(with: new) }.value
                defaults.set(Date(), forKey: "update-geprueft")
                log("Updated to \(version), restarting")
                try? FileManager.default.removeItem(at: folder)
                restart(quietly: true)
            } catch {
                // Without a connection try again in an hour, otherwise (broken file, no write access) tomorrow
                if !(error is URLError) { defaults.set(Date(), forKey: "update-geprueft") }
                log("Update: \((error as? UpdateError)?.text ?? error.localizedDescription)")
            }
        }
    }

    /// Downloaded and checked, waiting until Queet may restart
    @MainActor static var prepared: (version: String, folder: URL)?

    @MainActor static func readyToRestart() -> Bool {
        scheduled.isEmpty && quitByMe.isEmpty
            && NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                .allSatisfy { $0.processIdentifier == getpid() }
    }

    // MARK: On request (settings window)

    @MainActor static func check() {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let (newest, url) = try await latest()
                guard isNewer(newest, than: current) else {
                    notify(L("Queet ist aktuell.", "Queet is up to date."), L("Du hast die neueste Version (\(current)).", "You have the latest version (\(current)).")); return
                }
                let a = NSAlert()
                a.messageText = L("Queet \(newest) ist da.", "Queet \(newest) is available.")
                a.informativeText = L("Du hast \(current). Queet lädt die neue Version, ersetzt sich und startet neu.", "You have \(current). Queet will download the new version, replace itself and restart.")
                a.addButton(withTitle: L("Laden und installieren", "Download and Install")); a.addButton(withTitle: L("Später", "Later"))
                guard a.runModal() == .alertFirstButtonReturn else { return }
                let folder = try await prepare(url)
                defer { try? FileManager.default.removeItem(at: folder) }
                let new = folder.appendingPathComponent("Queet.app")
                try await Task.detached { try replace(with: new) }.value
                try? FileManager.default.removeItem(at: folder)
                // Quit the old version's background helper; the new version starts once all are gone
                let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                    .filter { $0.processIdentifier != getpid() }
                others.forEach { $0.terminate() }
                try? await Task.sleep(for: .seconds(1))
                others.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
                restart(quietly: false)
            } catch {
                notify(L("Update hat nicht geklappt.", "The update failed."), (error as? UpdateError)?.text ?? L("Keine Verbindung zu GitHub. Später noch einmal versuchen.", "Couldn’t reach GitHub. Try again later."))
            }
        }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    @MainActor static func notify(_ title: String, _ text: String) {
        NSApp.activate()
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

    /// Runs the tool off the main thread so the app stays responsive
    @discardableResult
    static func runAsync(_ path: String, _ arguments: [String]) async -> Int32 {
        await Task.detached { run(path, arguments) }.value
    }

    /// Downloads the DMG and checks the app in it. Returns a folder containing the new Queet.app
    /// (the caller removes it).
    static func prepare(_ url: URL) async throws -> URL {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("Queet-Update-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let (downloaded, _) = try await Net.session.download(from: url)
            let dmg = folder.appendingPathComponent("Queet.dmg")
            try fm.moveItem(at: downloaded, to: dmg)
            let mount = folder.appendingPathComponent("dmg")
            try fm.createDirectory(at: mount, withIntermediateDirectories: true)
            guard await runAsync("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path]) == 0
            else { throw UpdateError(L("Die geladene Datei ließ sich nicht öffnen.", "The downloaded file could not be opened.")) }
            let new = folder.appendingPathComponent("Queet.app")
            let copied = await runAsync("/usr/bin/ditto", [mount.appendingPathComponent("Queet.app").path, new.path])
            await runAsync("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
            guard copied == 0 else { throw UpdateError(L("In der geladenen Datei fehlt Queet.", "Queet is missing from the downloaded file.")) }
            // Only install the same app from the same sender
            guard Bundle(url: new)?.bundleIdentifier == Bundle.main.bundleIdentifier,
                  let old = certificate(Bundle.main.bundleURL), certificate(new) == old
            else { throw UpdateError(L("Die geladene Version ist nicht richtig signiert und wurde nicht installiert.", "The downloaded version is not signed correctly and was not installed.")) }
            // An older or the same version in the file would be installed again every day
            guard isNewer(Bundle(url: new)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0", than: current)
            else { throw UpdateError(L("Die geladene Datei enthält keine neuere Version.", "The downloaded file doesn’t contain a newer version.")) }
            return folder
        } catch {
            try? fm.removeItem(at: folder); throw error
        }
    }

    /// Set the old version aside, put the new one in place, then remove the old one (not into the Trash).
    /// The running process keeps working: its files are moved, not overwritten.
    static func replace(with new: URL) throws {
        let fm = FileManager.default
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
        run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", target.path])
    }

    /// Start the new version once this process has ended (otherwise it would see the old one
    /// still running and only bring it to the front), then end this process.
    static func restart(quietly: Bool) -> Never {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "for i in $(seq 100); do kill -0 \(getpid()) 2>/dev/null || break; sleep 0.1; done; /usr/bin/open -n \(quietly ? "-g " : "")\"$0\"\(quietly ? " --args --quiet" : "")", target.path]
        try? p.run()
        exit(0)
    }
}
