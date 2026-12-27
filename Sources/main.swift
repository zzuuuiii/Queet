// Queet: Quits a Dock app when its last window is closed.
// No UI, event-driven, official APIs only.
// Settings: open the app (settings window) or use Terminal (domain com.zzuuuiii.queet): (key names stay as they are so existing settings keep working)
//   defaults write com.zzuuuiii.queet ausnahmen -array com.example.app …    Apps that are never quit
//   defaults write com.zzuuuiii.queet pause -bool true                        Pause
//   defaults write com.zzuuuiii.queet gnadenfrist -float 0.5                  Wait time (long: gnadenfrist-lang)
// Check: Queet.app/Contents/MacOS/queet --check
import AppKit
import ApplicationServices
import ServiceManagement

let defaults = UserDefaults.standard // domain com.zzuuuiii.queet (bundle ID)
// Grace period (measured: windows vanish from the list after < 0.15 s).
// Short normally, long when the app has only just launched or windows were opened and closed shortly
// before (loading window, Open dialog, welcome window → document window).
func shortGrace() -> Double { let v = defaults.double(forKey: "gnadenfrist"); return v > 0 ? v : 0.5 }
func longGrace() -> Double { let v = defaults.double(forKey: "gnadenfrist-lang"); return v > 0 ? v : 2.5 }
var lastWindowActivity: [pid_t: Date] = [:]
var hadMainWindow: Set<pid_t> = []
var subroles: [pid_t: [(AXUIElement, String)]] = [:] // window → subrole, or "panel"
let alwaysExempt: Set<String> = ["com.apple.finder", "com.zzuuuiii.queet"]

/// Log in ~/Library/Logs/queet.log (autostart via SMAppService redirects nothing)
let logPath = NSHomeDirectory() + "/Library/Logs/queet.log"
func log(_ s: String) {
    let z = ISO8601DateFormatter().string(from: Date()) + " " + s + "\n"
    if !FileManager.default.fileExists(atPath: logPath) { FileManager.default.createFile(atPath: logPath, contents: nil) }
    guard let h = FileHandle(forWritingAtPath: logPath) else { return }
    h.seekToEndOfFile(); h.write(Data(z.utf8)); try? h.close()
}

/// Recently quit apps for the settings window (newest first, at most 20)
func rememberQuit(_ id: String?) {
    guard let id else { return }
    var list = (defaults.array(forKey: "verlauf") as? [[String: Any]]) ?? []
    list.removeAll { ($0["id"] as? String) == id }
    list.insert(["id": id, "zeit": Date()], at: 0)
    defaults.set(Array(list.prefix(20)), forKey: "verlauf")
}

func isExempt(_ app: NSRunningApplication) -> Bool {
    guard let id = app.bundleIdentifier else { return true }
    if alwaysExempt.contains(id) { return true }
    let list = (defaults.array(forKey: "ausnahmen") as? [String]) ?? []
    return list.contains { $0.caseInsensitiveCompare(id) == .orderedSame }
}

/// Exempt by bundle ID (Finder, Queet, user exceptions); unlike isExempt(), an app without an ID does not count
func isListedExempt(_ app: NSRunningApplication) -> Bool { app.bundleIdentifier != nil && isExempt(app) }

func attr<T>(_ el: AXUIElement, _ n: String) -> T? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, n as CFString, &v) == .success else { return nil }
    return v as? T
}

// MARK: Locked screen

/// While the screen is locked, macOS brings the login window to the front and Accessibility no longer
/// lists the windows of other apps. Every app then looks as if it had no window, so nothing is quit.
var lockCount = 0          // a check that was started before locking is dropped
var unlockedAt = Date.distantPast

func screenLocked() -> Bool {
    if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow" { return true }
    guard let s = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
    // Another user is active (fast user switching): same situation
    return (s["CGSSessionScreenIsLocked"] as? Bool) == true || (s["kCGSSessionOnConsoleKey"] as? Bool) == false
}

/// Locked, or unlocked so recently that the windows may not be listed again yet
func windowsUnknown() -> Bool { screenLocked() || Date().timeIntervalSince(unlockedAt) < 3 }

func watchLock() {
    let nc = DistributedNotificationCenter.default()
    nc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in lockCount += 1 }
    nc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
        unlockedAt = Date()
        for t in [1.0, 3.0] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { if !screenLocked() { catchUp() } } }
    }
}

// MARK: Windows according to the window server (public API, no permission needed)

struct ServerWindow { let id: Int; let pid: pid_t; let onScreen: Bool; let frame: CGRect }

/// Normal, visible-sized windows. Menu bars, icons and AppKit's unused 500 × 500 placeholder are left out.
func serverWindows(_ option: CGWindowListOption) -> [ServerWindow] {
    let list = (CGWindowListCopyWindowInfo([option, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    return list.compactMap { w in
        guard (w[kCGWindowLayer as String] as? Int) == 0, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
              let id = w[kCGWindowNumber as String] as? Int, let pid = w[kCGWindowOwnerPID as String] as? pid_t,
              let b = w[kCGWindowBounds as String] as? NSDictionary, let f = CGRect(dictionaryRepresentation: b),
              f.width > 100, f.height > 100 else { return nil }
        let on = (w[kCGWindowIsOnscreen as String] as? Bool) ?? false
        if !on && f.width == 500 && f.height == 500 && f.minX == 0 { return nil }
        return ServerWindow(id: id, pid: pid, onScreen: on, frame: f)
    }
}

/// Apps that were already running when Queet started: windows that Accessibility did not list then. They may
/// be on another desktop. As long as one of them exists, the app is not quit.
var unseen: [pid_t: Set<Int>] = [:]
var notedUnseen: Set<pid_t> = [] // log it only once per app

func rememberUnseen() {
    let windows = Dictionary(grouping: serverWindows(.optionAll).filter { !$0.onScreen }, by: \.pid)
    for (pid, list) in windows {
        var rest = list
        for (w, _) in subroles[pid] ?? [] { // minimized windows are off screen too, but known
            guard let f = frame(w), let i = rest.firstIndex(where: { abs($0.frame.minX - f.minX) < 3 && abs($0.frame.minY - f.minY) < 3
                && abs($0.frame.width - f.width) < 3 && abs($0.frame.height - f.height) < 3 }) else { continue }
            rest.remove(at: i)
        }
        if !rest.isEmpty { unseen[pid] = Set(rest.map(\.id)) }
    }
}

func hasUnseen(_ pid: pid_t) -> Bool {
    guard let ids = unseen[pid] else { return false }
    // Once on screen, Accessibility lists it as well (catchUp), so it is no longer unseen
    let left = ids.intersection(serverWindows(.optionAll).filter { !$0.onScreen }.map(\.id))
    unseen[pid] = left.isEmpty ? nil : left
    return !left.isEmpty
}

func frame(_ w: AXUIElement) -> CGRect? {
    var p: CFTypeRef?, s: CFTypeRef?, point = CGPoint.zero, size = CGSize.zero
    guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &p) == .success,
          AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &s) == .success,
          let p, let s, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID(),
          AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
    return CGRect(origin: point, size: size)
}

/// Subrole of a window. Some apps (WhatsApp, Messages) report a minimized window as a dialog; only real
/// windows can be minimized, so it counts as a normal one.
func subrole(_ w: AXUIElement) -> String? {
    let r = attr(w, kAXSubroleAttribute) as String?
    if r != nil, r != kAXStandardWindowSubrole as String, (attr(w, kAXMinimizedAttribute) as Bool?) == true { return kAXStandardWindowSubrole as String }
    return r
}

/// unknown: the app did not answer, or its last window is still disappearing. Then check again shortly
enum WindowState { case open, none, unknown }

/// Does the app still have a real window? When in doubt, yes (then nothing is quit).
func hasWindow(_ app: NSRunningApplication) -> Bool { windowState(app) != .none }

func windowState(_ app: NSRunningApplication) -> WindowState {
    let state = accessibilityState(app)
    guard state == .none else { return state }
    let pid = app.processIdentifier
    if hasUnseen(pid) {
        if notedUnseen.insert(pid).inserted { log("left open: \(app.bundleIdentifier ?? "?") may have a window on another desktop (running before Queet)") }
        return .open
    }
    // Second, independent source: never quit an app that still has a window on the screen
    return serverWindows(.optionOnScreenOnly).contains { $0.pid == pid } ? .unknown : .none
}

func accessibilityState(_ app: NSRunningApplication) -> WindowState {
    let pid = app.processIdentifier
    let a = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(a, 0.5)
    var v: CFTypeRef?
    let err = AXUIElementCopyAttributeValue(a, kAXWindowsAttribute as CFString, &v)
    guard err == .success, let ws = v as? [AXUIElement] else { return .unknown } // app not responding: leave it alone
    // Accessibility: every window counts, including minimized and hidden ones
    if ws.contains(where: { (attr($0, kAXSubroleAttribute) as String?) != nil || (attr($0, kAXMinimizedAttribute) as Bool?) == true }) {
        // A window that was only hidden and is shown again does not arrive as "opened": know it again
        if observers[pid] != nil { trackNew(pid, ws) }
        return .open
    }
    // Windows on other desktops or in full screen are not listed by Accessibility.
    // So keep our own list: every normal window that opened and has not closed yet counts as open.
    // Re-check it fresh each time: Open/Save windows are often just hidden and do not count,
    // windows that are no longer valid are dropped.
    var kept: [(AXUIElement, String)] = []
    var isOpen = false
    for (w, role) in subroles[pid] ?? [] {
        var v: CFTypeRef?
        if AXUIElementCopyAttributeValue(w, kAXRoleAttribute as CFString, &v) == .invalidUIElement { continue }
        let now = subrole(w) ?? role
        let id = attr(w, kAXIdentifierAttribute) as String?
        let panel = id == "open-panel" || id == "save-panel"
        kept.append((w, panel ? "panel" : now))
        if !panel && now == kAXStandardWindowSubrole as String { isOpen = true }
    }
    subroles[pid] = kept
    return isOpen ? .open : .none
}

func grace(_ app: NSRunningApplication, panel: Bool) -> Double {
    let pid = app.processIdentifier
    if panel { return longGrace() } // Open/Save window closed: usually the document follows right away
    if let start = app.launchDate, Date().timeIntervalSince(start) < 15 { return longGrace() }
    if Date().timeIntervalSince(unlockedAt) < 3 { return longGrace() }
    if let t = lastWindowActivity[pid], Date().timeIntervalSince(t) < 3 { return longGrace() }
    return shortGrace()
}

var scheduled: Set<pid_t> = []
/// Another window was closed while a check was already running: check once more afterwards
var again: [pid_t: (panel: Bool, hidden: Bool, reason: String)] = [:]
var quitByMe: [pid_t: String] = [:] // with bundle ID: it can no longer be read once the app is gone

/// Does the app have a minimized window? (That keeps it open, even if it has hidden itself)
func hasMinimized(_ app: NSRunningApplication) -> Bool {
    let a = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(a, 0.5)
    guard let ws: [AXUIElement] = attr(a, kAXWindowsAttribute) else { return true }
    return ws.contains { (attr($0, kAXMinimizedAttribute) as Bool?) == true }
}

/// hidden: the app hid itself completely when closing (e.g. Gemini). Then all that counts is whether it
/// is still hidden and has no minimized window; its hidden windows do not count.
func checkApp(_ pid: pid_t, panel: Bool = false, hidden: Bool = false, reason: String, attempt: Int = 1) {
    guard !screenLocked() else { return }
    if scheduled.contains(pid) { again[pid] = (panel, hidden, reason); return }
    guard let app0 = NSRunningApplication(processIdentifier: pid) else { return }
    scheduled.insert(pid)
    let f = grace(app0, panel: panel), locks = lockCount
    func undisturbed() -> Bool { locks == lockCount && !screenLocked() }
    // Normal closing of the last window: bring the app behind it to the front immediately, not only
    // after quitting (otherwise focus briefly stays with the windowless app)
    // (wait briefly until the window has vanished from the list)
    if !panel {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard undisturbed(), app0.isActive, isCandidate(app0), hidden ? app0.isHidden && !hasMinimized(app0) : accessibilityState(app0) == .none && !hasUnseen(pid),
                  let next = appBehind(pid) else { return }
            bringToFront(next)
        }
    }
    // Check twice: after the grace period and once more shortly afterwards
    func state(_ app: NSRunningApplication) -> WindowState {
        hidden ? (!app.isHidden || hasMinimized(app) ? .open : .none) : windowState(app)
    }
    // Not quit: another window closed in the meantime → check again, app did not answer → try again shortly
    func stay(_ result: WindowState?) {
        scheduled.remove(pid)
        let next = again.removeValue(forKey: pid)
        guard undisturbed(), !app0.isTerminated else { return }
        if let next { checkApp(pid, panel: next.panel, hidden: next.hidden, reason: next.reason) }
        else if result == .unknown, attempt < 4 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { checkApp(pid, panel: panel, hidden: hidden, reason: reason, attempt: attempt + 1) }
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + f) {
        guard undisturbed(), let app = NSRunningApplication(processIdentifier: pid), isCandidate(app) else { stay(nil); return }
        let first = state(app)
        guard first == .none else { stay(first); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard undisturbed(), isCandidate(app) else { stay(nil); return }
            let second = state(app)
            guard second == .none else { stay(second); return }
            scheduled.remove(pid); again[pid] = nil
            hadMainWindow.remove(pid)
            log("quitting \(app.bundleIdentifier ?? "?") (\(reason), delay \(f) s)")
            // Add to "Recently quit" only once it is really gone (cancelling on unsaved changes)
            quitByMe[pid] = app.bundleIdentifier ?? ""
            app.terminate() // like Command-Q: the app may ask (e.g. unsaved changes)
            dropMarkIfCancelled(app, tries: 0)
        }
    }
}

/// If the app did not quit (user cancelled, e.g. at a Save dialog), it must not count as quit by Queet.
/// Some apps take several seconds to quit (WhatsApp, Electron): as long as they show no window
/// again, keep the mark, otherwise they are missing from "Recently quit".
func dropMarkIfCancelled(_ app: NSRunningApplication, tries: Int) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        guard quitByMe[app.processIdentifier] != nil else { return }
        // macOS does not report the end of an app that turned into a background app while quitting (WhatsApp, Books)
        if app.isTerminated { ended(app); return }
        // Ask the app off the main thread: an app busy quitting may answer slowly
        checkQueue.async {
            let asking = isAskingUser(app), window = !asking && showsWindowAgain(app)
            DispatchQueue.main.async {
                if app.isTerminated { ended(app); return }
                if asking && tries < 150 || !asking && !window && tries < 30 { dropMarkIfCancelled(app, tries: tries + 1); return } // 5 min, 1 min
                quitByMe[app.processIdentifier] = nil
            }
        }
    }
}

/// The app is gone: note it under "Recently quit" if Queet quit it, and drop everything known about it.
func ended(_ app: NSRunningApplication) {
    if let id = quitByMe.removeValue(forKey: app.processIdentifier) { rememberQuit(id.isEmpty ? app.bundleIdentifier : id) }
    forget(app.processIdentifier); knownApps.remove(app.processIdentifier)
}

/// A normal or minimized window is visible again (quitting cancelled). An app that is busy
/// quitting and does not answer counts as no window.
func showsWindowAgain(_ app: NSRunningApplication) -> Bool {
    let a = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(a, 0.3)
    guard let ws: [AXUIElement] = attr(a, kAXWindowsAttribute) else { return false }
    return ws.contains { (attr($0, kAXSubroleAttribute) as String?) == kAXStandardWindowSubrole as String || (attr($0, kAXMinimizedAttribute) as Bool?) == true }
}

/// Does the app have any window at all (whatever its subrole)? On error: yes.
func hasAnyWindow(_ app: NSRunningApplication) -> Bool {
    let a = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(a, 0.5)
    guard let ws: [AXUIElement] = attr(a, kAXWindowsAttribute) else { return true }
    return !ws.isEmpty
}

/// Windows Queet knows that still exist but are not listed: on another desktop, in full screen or just hidden.
func unlistedWindows(_ pid: pid_t) -> [(AXUIElement, String)] {
    let a = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(a, 0.5)
    let listed = (attr(a, kAXWindowsAttribute) as [AXUIElement]?) ?? []
    return (subroles[pid] ?? []).filter { known in
        var v: CFTypeRef?
        return !listed.contains { CFEqual($0, known.0) }
            && AXUIElementCopyAttributeValue(known.0, kAXRoleAttribute as CFString, &v) != .invalidUIElement
    }
}

/// When quitting began, and the windows that were out of sight at that moment
struct QuitStart {
    let time = Date()
    var away: [pid_t: [AXUIElement]] = [:]
    init(_ apps: [NSRunningApplication]) {
        for a in apps {
            away[a.processIdentifier] = unlistedWindows(a.processIdentifier)
                .filter { $0.1 == kAXStandardWindowSubrole as String || $0.1 == kAXDialogSubrole as String }.map(\.0)
        }
    }
    /// The app may be asking about unsaved changes on another desktop, where Queet can't see it. Never force-quit then.
    /// A window that merely disappeared, without a change of desktop, was hidden by the app and does not count.
    func mayAskElsewhere(_ app: NSRunningApplication) -> Bool {
        let pid = app.processIdentifier
        if hasUnseen(pid) { return true }
        let left = unlistedWindows(pid)
        return !left.isEmpty && (desktopChangedAt > time
            || left.contains { w in (away[pid] ?? []).contains { CFEqual($0, w.0) } })
    }
}

/// The app with the topmost visible window behind the app pid (like macOS after quitting)
func appBehind(_ pid: pid_t) -> NSRunningApplication? {
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    for w in list where (w[kCGWindowLayer as String] as? Int) == 0 {
        guard let p = w[kCGWindowOwnerPID as String] as? pid_t, p != pid, p != getpid(),
              let app = NSRunningApplication(processIdentifier: p), app.activationPolicy == .regular, !app.isHidden else { continue }
        return app
    }
    return NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
}

/// Brings an app to the front. Via Accessibility, because macOS may otherwise ignore switches
/// from background apps.
func bringToFront(_ app: NSRunningApplication) {
    let el = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(el, 0.5)
    if AXUIElementSetAttributeValue(el, kAXFrontmostAttribute as CFString, kCFBooleanTrue) != .success { app.activate() }
}

/// Regular Dock apps only. Never menu bar and background apps (rcmd, BarDrop, helpers).
func isCandidate(_ app: NSRunningApplication) -> Bool {
    !app.isTerminated && app.isFinishedLaunching && app.activationPolicy == .regular
        && !defaults.bool(forKey: "pause") && !isExempt(app)
}

// MARK: Observer per app (event-driven, no constant polling)

var observers: [pid_t: AXObserver] = [:]

/// Get told when the window closes. A busy app may refuse at first, so try again.
func watchClosing(_ pid: pid_t, _ w: AXUIElement, tries: Int = 0) {
    guard let o = observers[pid] else { return }
    let e = AXObserverAddNotification(o, w, kAXUIElementDestroyedNotification as CFString, UnsafeMutableRawPointer(bitPattern: Int(pid)))
    guard e == .cannotComplete || e == .failure, tries < 3 else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + [0.3, 1, 3][tries]) { watchClosing(pid, w, tries: tries + 1) }
}

func trackWindow(_ pid: pid_t, _ w: AXUIElement) {
    if (subroles[pid] ?? []).contains(where: { CFEqual($0.0, w) }) { return }
    var role = subrole(w) ?? "?"
    if let id = attr(w, kAXIdentifierAttribute) as String?, id == "open-panel" || id == "save-panel" { role = "panel" }
    subroles[pid, default: []].append((w, role))
    if role == kAXStandardWindowSubrole as String { hadMainWindow.insert(pid) }
    // Brand-new windows often have no subrole yet. Read it later, otherwise closing them
    // (via the menu or a button in the app) triggers nothing.
    if role == "?" {
        for t in [0.3, 1.0, 3.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                guard let i = subroles[pid]?.firstIndex(where: { CFEqual($0.0, w) }), subroles[pid]![i].1 == "?",
                      let fresh = subrole(w) else { return }
                subroles[pid]![i].1 = fresh
                if fresh == kAXStandardWindowSubrole as String { hadMainWindow.insert(pid) }
            }
        }
    }
}

func trackNew(_ pid: pid_t, _ ws: [AXUIElement]) {
    for w in ws where !(subroles[pid] ?? []).contains(where: { CFEqual($0.0, w) }) { watchClosing(pid, w); trackWindow(pid, w) }
}

/// Was the closed window a normal window? Dialogs, loading windows and palettes trigger nothing.
func closedWindowRole(_ pid: pid_t, _ el: AXUIElement) -> String {
    guard var list = subroles[pid], let i = list.firstIndex(where: { CFEqual($0.0, el) }) else { return "?" } // unknown: treat as normal
    let role = list.remove(at: i).1
    subroles[pid] = list
    return role
}

let axCallback: AXObserverCallback = { _, element, name, refcon in
    let pid = pid_t(Int(bitPattern: refcon))
    // Keep our own list as it is while locked; hasWindow() drops windows that are really gone
    if name as String != kAXWindowCreatedNotification, screenLocked() { return }
    // Set the timestamp only after the check, otherwise the closing itself counts as "just active"
    defer { lastWindowActivity[pid] = Date() }
    if name as String == kAXWindowCreatedNotification {
        if observers[pid] != nil { watchClosing(pid, element); trackWindow(pid, element) }
    } else {
        // Only windows the helper knows as normal windows. Unknown ones (invisible
        // helper windows, e.g. in Mail, WhatsApp, Calendar at launch) trigger nothing: otherwise
        // apps were quit whose windows had never been closed
        let role = closedWindowRole(pid, element)
        if role == "panel" { checkApp(pid, panel: true, reason: "open panel closed") }
        else if role == kAXStandardWindowSubrole as String { checkApp(pid, reason: "window closed") }
    }
}

func observeApp(_ app: NSRunningApplication) {
    let pid = app.processIdentifier
    // Observe already during launch, so restored windows (also on other desktops) arrive as "opened".
    // Menu bar apps are filtered out in isCandidate().
    guard app.activationPolicy == .regular || !app.isFinishedLaunching, app.activationPolicy != .prohibited,
          !app.isTerminated, observers[pid] == nil else { return }
    var o: AXObserver?
    guard AXObserverCreate(pid, axCallback, &o) == .success, let obs = o else { return }
    let ref = UnsafeMutableRawPointer(bitPattern: Int(pid))
    let a = AXUIElementCreateApplication(pid)
    // Just-launched apps are sometimes not reachable yet: retry later
    guard AXObserverAddNotification(obs, a, kAXWindowCreatedNotification as CFString, ref) == .success else { return }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
    observers[pid] = obs
    if let ws: [AXUIElement] = attr(a, kAXWindowsAttribute) { for w in ws { watchClosing(pid, w); trackWindow(pid, w) } }
}

func forget(_ pid: pid_t) {
    subroles[pid] = nil; lastWindowActivity[pid] = nil; hadMainWindow.remove(pid); unseen[pid] = nil; notedUnseen.remove(pid); again[pid] = nil
    if let o = observers.removeValue(forKey: pid) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode)
    }
}

func observeAll() { NSWorkspace.shared.runningApplications.forEach(observeApp) }

/// Catch up on windows that only become visible now (e.g. after switching to another desktop).
func catchUp() {
    for pid in observers.keys {
        let a = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(a, 0.3)
        guard let ws: [AXUIElement] = attr(a, kAXWindowsAttribute) else { continue }
        trackNew(pid, ws)
    }
    if !unseen.isEmpty {
        let visible = Set(serverWindows(.optionOnScreenOnly).map(\.id))
        for (pid, ids) in unseen { let left = ids.subtracting(visible); unseen[pid] = left.isEmpty ? nil : left }
    }
}

// MARK: Windows that are only hidden when closed

/// Some apps hide their window when closing instead of closing it (Calendar, many
/// Electron apps). Then no "window closed" arrives. So detect clicks on the red button and Command-W
/// ourselves and then check whether the window is gone (model: Swift Quit, PR #64).
let systemWide = AXUIElementCreateSystemWide()
let checkQueue = DispatchQueue(label: "queet.click", qos: .userInitiated)

/// Accessibility lists only the windows of the current desktop. After a switch a window that is merely
/// missing from the list is not closed.
var desktopChangedAt = Date.distantPast
/// Windows just taken for hidden. If the desktop changes right afterwards, that was the reason: undo.
var justHidden: [(pid: pid_t, window: AXUIElement, role: String, time: Date)] = []

func desktopChanged() {
    desktopChangedAt = Date()
    for h in justHidden where Date().timeIntervalSince(h.time) < 2 && observers[h.pid] != nil
        && !(subroles[h.pid] ?? []).contains(where: { CFEqual($0.0, h.window) }) { subroles[h.pid, default: []].append((h.window, h.role)) }
    justHidden = []
}

func closeDetected(_ pid: pid_t, _ window: AXUIElement, wasHidden: Bool, button: Bool, late: Bool = false) {
    let since = Date()
    DispatchQueue.main.asyncAfter(deadline: .now() + (late ? 1.2 : 0.4)) {
        guard !screenLocked(), desktopChangedAt < since else { return }
        if late, NSRunningApplication(processIdentifier: pid)?.isHidden ?? true { return }
        // The app hid itself completely when closing instead of closing the window (Gemini).
        // Command-H alone does not trigger this, because the red button or Command-W must come first.
        if let app = NSRunningApplication(processIdentifier: pid), app.isHidden, !wasHidden {
            log("App hides itself when closed: \(app.bundleIdentifier ?? "?")")
            checkApp(pid, hidden: true, reason: "app hidden")
            return
        }
        let a = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(a, 0.5)
        guard let ws: [AXUIElement] = attr(a, kAXWindowsAttribute) else { return }
        // Still visible (only a tab closed, Cancel chosen): do nothing. After the red button look
        // once more: the button was held down for a moment or the app is slow
        if ws.contains(where: { CFEqual($0, window) }) {
            if button, !late { closeDetected(pid, window, wasHidden: wasHidden, button: true, late: true) }
            return
        }
        var v: CFTypeRef?
        // Really destroyed: the user closed it themselves, so check (even if the helper
        // did not know the window)
        if AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &v) == .invalidUIElement {
            checkApp(pid, reason: "closed by user")
            return
        }
        // Hidden: remove it from our own list, otherwise it would still count as open
        if let i = subroles[pid]?.firstIndex(where: { CFEqual($0.0, window) }) {
            let role = subroles[pid]!.remove(at: i).1
            justHidden.removeAll { Date().timeIntervalSince($0.time) > 2 }
            justHidden.append((pid, window, role, Date()))
            guard role == kAXStandardWindowSubrole as String || role == "?" else { return }
        }
        log("Window hidden instead of closed: \(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "?")")
        checkApp(pid, reason: "window hidden")
    }
}

// MARK: Command-Q quits completely

/// Some apps do not quit fully on Command-Q: they keep running without a window or leave
/// their own helper processes behind. After Command-Q Queet cleans up, with the same protection rules as for
/// the close button: exceptions, Finder, pause, menu bar and background apps are left untouched.
/// Only the app itself and processes it started itself are quit; whatever macOS starts separately
/// (login items, menu bar helpers, services) keeps running.
/// If a window stays open (Cancel, "hold Command-Q"), nothing happens; with a
/// Save dialog Queet waits until the user has decided.
func handleCmdQ(_ app: NSRunningApplication) {
    guard isCandidate(app), let package = app.bundleURL?.resolvingSymlinksInPath().path,
          !package.hasPrefix("/System/") else { return }
    let children = ownChildren(app.processIdentifier, package)
    log("⌘Q: \(app.bundleIdentifier ?? "?")")
    quitRecords = quitRecords.filter { Date().timeIntervalSince($0.value.time) < 30 }
    quitRecords[package] = (app.processIdentifier, Date())
    followUpCmdQ(app, children, start: QuitStart([app]), step: 1, withoutSince: nil)
}

/// After Command-Q: bundle → quit app and time (to detect a relaunch)
var quitRecords: [String: (pid: pid_t, time: Date)] = [:]

/// If an app relaunches in the background without a window shortly after Command-Q, a helper from its
/// own bundle is keeping it alive (Roblox: the menu bar helper immediately relaunches the game "into the bar").
/// The new process often reports itself as a menu bar app; that does not count here, because the user
/// has just quit the app with Command-Q themselves. Then quit the app and everything from its bundle. If the user opens the app again (with a window,
/// in the foreground), nothing happens.
func relaunched(_ app: NSRunningApplication) {
    guard let package = app.bundleURL?.resolvingSymlinksInPath().path, let q = quitRecords[package],
          q.pid != app.processIdentifier, Date().timeIntervalSince(q.time) < 30 else { return }
    for t in [2.0, 5.0] {
        DispatchQueue.main.asyncAfter(deadline: .now() + t) {
            guard quitRecords[package] != nil, !app.isTerminated, !app.isActive, !defaults.bool(forKey: "pause"), !isExempt(app), !windowsUnknown(), hasNoWindow(app), !isAskingUser(app) else { return }
            quitRecords[package] = nil
            log("⌘Q: \(app.bundleIdentifier ?? "?") relaunched itself in the background, quitting everything in the bundle")
            quitPackage(package, app)
        }
    }
}

/// The user opened the app again after Command-Q and it came to the front: while it is still loading without a window,
/// it must not be taken for a relaunch by a helper.
func openedAgain(_ app: NSRunningApplication) {
    guard app.activationPolicy == .regular, let package = app.bundleURL?.resolvingSymlinksInPath().path,
          let q = quitRecords[package], q.pid != app.processIdentifier else { return }
    quitRecords[package] = nil
}

/// Forcibly quit the app and everything from its bundle, helpers first (otherwise they relaunch the app).
/// Real background services are left alone: what macOS manages as its own service (login items under
/// "Allow in the Background", the app's services, update installers) Queet does not touch. Only
/// what the app itself started as an app (e.g. a menu bar helper) and its processes are quit.
func quitPackage(_ package: String, _ app: NSRunningApplication) {
    let exempt = NSWorkspace.shared.runningApplications.filter(isListedExempt).map(\.processIdentifier)
    let services = launchdServices().union(exempt)
    NSWorkspace.shared.runningApplications.filter { a in
        guard a != app, !services.contains(a.processIdentifier), let p = a.bundleURL?.resolvingSymlinksInPath().path else { return false }
        return p == package || p.hasPrefix(package + "/")
    }.forEach { $0.forceTerminate() }
    app.forceTerminate()
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        let rest = processesIn(package).filter { !services.contains($0) }; rest.forEach { kill($0, SIGTERM) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { processesIn(package).filter { !services.contains($0) }.forEach { kill($0, SIGKILL) } }
    }
}

/// Processes that launchd manages as its own service (label not "application.…", those are
/// normally opened apps). Read only when needed, not constantly.
func launchdServices() -> Set<pid_t> {
    let p = Process(); let pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl"); p.arguments = ["list"]
    p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return [] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    var result: Set<pid_t> = []
    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
        let parts = line.split(separator: "\t")
        guard parts.count == 3, let pid = pid_t(parts[0]), !parts[2].hasPrefix("application.") else { continue }
        result.insert(pid)
    }
    return result
}

private func followUpCmdQ(_ app: NSRunningApplication, _ children: [(pid: pid_t, path: String)], start: QuitStart, step: Int, withoutSince: Int?) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        if app.isTerminated { quitLeftovers(children); return }
        // Not isCandidate(): in the bar the app often reports itself as a menu bar app
        guard step < 600, !defaults.bool(forKey: "pause"), !isExempt(app) else { return } // wait at most 5 min
        // Locked: a Save dialog would be invisible to Queet, so wait instead of force-quitting
        if windowsUnknown() { followUpCmdQ(app, children, start: start, step: step, withoutSince: nil); return }
        if isAskingUser(app) { followUpCmdQ(app, children, start: start, step: step + 1, withoutSince: nil); return }
        guard hasNoWindow(app) else {
            // Window still there: the app may close its windows for a few seconds
            if step < 8 { followUpCmdQ(app, children, start: start, step: step + 1, withoutSince: nil) }
            return
        }
        let since = withoutSince ?? step
        let duration = step - since // half-seconds without a window
        // Switched to the menu bar: the app wants to keep running, a helper from its bundle often
        // relaunches it otherwise. Still normal (Dock app): it may just be quitting slowly (saving,
        // shutting down a virtual machine), so wait much longer and quit only the app itself.
        let inMenuBar = app.activationPolicy != .regular
        if !inMenuBar, start.mayAskElsewhere(app) { followUpCmdQ(app, children, start: start, step: step + 1, withoutSince: nil); return }
        if duration == 4 { app.terminate() } // after 2 s ask normally
        if duration < (inMenuBar ? 8 : 60) { followUpCmdQ(app, children, start: start, step: step + 1, withoutSince: since); return }
        if inMenuBar, let package = app.bundleURL?.resolvingSymlinksInPath().path {
            log("⌘Q: \(app.bundleIdentifier ?? "?") kept running in the menu bar, quitting everything in the bundle")
            quitByMe[app.processIdentifier] = app.bundleIdentifier ?? ""
            quitRecords[package] = nil; quitPackage(package, app); dropMarkIfCancelled(app, tries: 0)
        } else {
            // Never force-quit while any window, sheet or dialog is left (unsaved content)
            if hasAnyWindow(app) { followUpCmdQ(app, children, start: start, step: step + 1, withoutSince: since); return }
            log("⌘Q: \(app.bundleIdentifier ?? "?") not responding, force-quit")
            quitByMe[app.processIdentifier] = app.bundleIdentifier ?? ""
            app.forceTerminate(); quitLeftovers(children); dropMarkIfCancelled(app, tries: 0)
        }
    }
}

/// Processes from the bundle that the app started itself (not separate apps such as menu bar helpers)
func ownChildren(_ pid: pid_t, _ package: String) -> [(pid: pid_t, path: String)] {
    processesIn(package).compactMap { k in
        var info = proc_bsdinfo(); var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidinfo(k, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0,
              pid_t(info.pbi_ppid) == pid, NSRunningApplication(processIdentifier: k) == nil,
              proc_pidpath(k, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return (k, String(cString: buffer))
    }
}

/// Own helper processes that keep running after quitting: first gently, then forcibly
func quitLeftovers(_ children: [(pid: pid_t, path: String)]) {
    // Still the same process? (handed over to launchd, same executable; PIDs get reused)
    func orphaned(_ k: (pid: pid_t, path: String)) -> Bool {
        var info = proc_bsdinfo(); var buffer = [CChar](repeating: 0, count: 4096)
        return proc_pidinfo(k.pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 && info.pbi_ppid == 1
            && proc_pidpath(k.pid, &buffer, UInt32(buffer.count)) > 0 && String(cString: buffer) == k.path
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
        let rest = children.filter(orphaned)
        guard !rest.isEmpty else { return }
        log("⌘Q: quitting \(rest.count) remaining helper processes")
        rest.forEach { kill($0.pid, SIGTERM) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { rest.filter(orphaned).forEach { kill($0.pid, SIGKILL) } }
    }
}

/// Does the app have no window left here (neither open nor minimized nor a dialog)? Invisible
/// bars and hidden windows do not count. If the app does not respond: it has windows.
func hasNoWindow(_ app: NSRunningApplication) -> Bool {
    let a = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(a, 0.5)
    guard let ws: [AXUIElement] = attr(a, kAXWindowsAttribute) else { return false }
    return !ws.contains { w in
        let r = attr(w, kAXSubroleAttribute) as String?
        return r == kAXStandardWindowSubrole as String || r == kAXDialogSubrole as String
            || (attr(w, kAXMinimizedAttribute) as Bool?) == true
    }
}

/// Is the click in an upper corner of any window (right corner: right-to-left languages)? Only then ask the
/// app what is there: that is much more expensive and would otherwise happen on every click.
func nearCloseButton(_ p: CGPoint) -> Bool {
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    return list.contains { w in
        guard let b = w[kCGWindowBounds as String] as? NSDictionary, let f = CGRect(dictionaryRepresentation: b) else { return false }
        return p.y >= f.minY - 5 && p.y <= f.minY + 90 && p.x >= f.minX - 5 && p.x <= f.maxX + 5 && (p.x <= f.minX + 130 || p.x >= f.maxX - 130)
    }
}

func watchInput() {
    NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { _ in
        let p = NSEvent.mouseLocation
        guard let height = NSScreen.screens.first?.frame.height else { return }
        // Accessibility counts from the top left, AppKit from the bottom left
        let x = Float(p.x), y = Float(height - p.y)
        checkQueue.async {
            guard nearCloseButton(CGPoint(x: Double(x), y: Double(y))) else { return }
            var el: AXUIElement?
            guard AXUIElementCopyElementAtPosition(systemWide, x, y, &el) == .success, let el,
                  (attr(el, kAXSubroleAttribute) as String?) == kAXCloseButtonSubrole as String,
                  let window: AXUIElement = attr(el, kAXWindowAttribute) else { return }
            var pid: pid_t = 0
            AXUIElementGetPid(el, &pid)
            DispatchQueue.main.async { closeDetected(pid, window, wasHidden: NSRunningApplication(processIdentifier: pid)?.isHidden ?? false, button: true) }
        }
    }
    NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { e in
        // By character instead of key code, so it works with any keyboard layout
        let key = e.charactersIgnoringModifiers?.lowercased()
        if key == "q", !e.isARepeat, e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           let app = NSWorkspace.shared.frontmostApplication {
            handleCmdQ(app); return
        }
        // Command-W without other modifier keys
        guard key == "w", e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
              let app = NSWorkspace.shared.frontmostApplication else { return }
        let pid = app.processIdentifier
        checkQueue.async {
            let a = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(a, 0.5)
            guard let window: AXUIElement = attr(a, kAXFocusedWindowAttribute) else { return }
            DispatchQueue.main.async { closeDetected(pid, window, wasHidden: NSRunningApplication(processIdentifier: pid)?.isHidden ?? false, button: false) }
        }
    }
}

var knownApps: Set<pid_t> = []
var appListObserver: NSKeyValueObservation?

func startBackground() {
    let nc = NSWorkspace.shared.notificationCenter
    // See new processes immediately (earlier than "app launched"), with brief retries
    knownApps = Set(NSWorkspace.shared.runningApplications.map { $0.processIdentifier })
    appListObserver = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { ws, _ in
        DispatchQueue.main.async {
            for app in ws.runningApplications where !knownApps.contains(app.processIdentifier) {
                knownApps.insert(app.processIdentifier)
                relaunched(app)
                for t in [0.0, 0.05, 0.15, 0.3, 0.6, 1.0, 2.0] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { observeApp(app) } }
            }
        }
    }
    nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { n in
        guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        // Some apps become reachable for Accessibility only after a short while
        for t in [0.5, 2.0, 5.0] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { observeApp(app) } }
    }
    nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { n in
        guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        ended(app)
    }
    nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
        desktopChanged()
        // Windows appear in the list only after the switch animation: check several times
        for t in [0.5, 1.5, 3.0] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { catchUp() } }
    }
    // Catch up on apps that were not yet reachable at launch, upon activation
    nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
        if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            observeApp(app)
            if app.processIdentifier != getpid() { lastOtherApp = app }
            openedAgain(app)
        }
    }

    nc.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main) { n in
        // Apps older than Queet may have windows on other desktops and in full screen that Queet does not
        // know (seen with Safari after a Queet restart): windowState() takes care of that (unseen)
        guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              hadMainWindow.contains(app.processIdentifier) else { return }
        checkApp(app.processIdentifier, reason: "app switched")
    }

    // No system dialog: the user grants permission once themselves under Accessibility
    if !AXIsProcessTrusted() {
        log("Waiting for Accessibility permission")
        // Ask only the very first time after the permission is granted, so Queet appears in the list
        if !defaults.bool(forKey: "freigabe-gefragt") {
            defaults.set(true, forKey: "freigabe-gefragt")
            AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        }
    }
    startWhenTrusted()
}

// Wait for the permission without burdening the app
func startWhenTrusted() {
    if AXIsProcessTrusted() {
        AXUIElementSetMessagingTimeout(systemWide, 1.0)
        observeAll(); rememberUnseen(); watchInput(); watchLock(); log("running"); return
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { startWhenTrusted() }
}

// MARK: Right-click in Finder: "Quit App" and "Quit and Move to Trash"

/// First quit normally, then forcibly, finally leftover helper processes from the app bundle.
/// If the app asks (e.g. Save dialog), Queet waits until the user has decided.
/// If the user cancels there, the app stays open.
final class Services: NSObject {
    @objc func quitApp(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        perform(pb) { forceQuit($0) }
    }

    /// Like "Quit App", afterwards the app is in the Trash (like deleting in Finder, restorable)
    @objc func trashApp(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        perform(pb) { package in
            guard !package.hasPrefix("/System/") else { return }
            if package == Bundle.main.bundlePath { deleteSelf(); return }
            forceQuit(package) { ok in if ok { moveToTrash(package) } }
        }
    }

    private func perform(_ pb: NSPasteboard, _ body: (String) -> Void) {
        let urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        // macOS brings Queet to the front for the service: return focus to Finder right away
        let previous = lastOtherApp
        if let previous { bringToFront(previous) }
        for u in urls { body(u.resolvingSymlinksInPath().path) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid(), let previous, !previous.isTerminated { bringToFront(previous) }
        }
    }
}
let services = Services()
/// Last active app other than Queet (for the service)
var lastOtherApp: NSRunningApplication?

func moveToTrash(_ package: String) {
    let url = URL(fileURLWithPath: package)
    NSWorkspace.shared.recycle([url]) { _, failure in
        guard let failure else { log("Moved to Trash: \(url.lastPathComponent)"); return }
        log("Moving to Trash failed: \(failure.localizedDescription)")
        // Permissions are usually missing (e.g. App Store apps): Finder then asks for the password
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = L("„\(url.deletingPathExtension().lastPathComponent)“ ist beendet, liegt aber noch nicht im Papierkorb.", "“\(url.deletingPathExtension().lastPathComponent)” was quit but is not in the Trash yet.")
        a.informativeText = L("Queet darf die App nicht verschieben. Leg sie im Finder in den Papierkorb, der Finder fragt dann nach deinem Passwort.", "Queet isn’t allowed to move the app. Move it to the Trash in the Finder; the Finder will ask for your password.")
        a.addButton(withTitle: L("Im Finder zeigen", "Show in Finder")); a.addButton(withTitle: L("Abbrechen", "Cancel"))
        if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}

/// Delete Queet itself: remove autostart, quit other Queet processes, move to Trash, quit
func deleteSelf() {
    try? SMAppService.mainApp.unregister()
    // Quit normally first: after a kill the guard would open Queet again
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        .filter { $0.processIdentifier != getpid() }
    others.forEach { $0.terminate() }
    for _ in 0..<20 where others.contains(where: { kill($0.processIdentifier, 0) == 0 }) { usleep(100_000) }
    others.filter { kill($0.processIdentifier, 0) == 0 }.forEach { $0.forceTerminate() }
    NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, _ in exit(0) }
}

/// All own processes whose executable is inside the bundle
func processesIn(_ package: String) -> [pid_t] {
    var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
    let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
    var buffer = [CChar](repeating: 0, count: 4096)
    return pids.prefix(max(count, 0)).filter { pid in
        pid > 0 && pid != getpid() && proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0
            && String(cString: buffer).hasPrefix(package + "/")
    }
}

/// Is the app currently showing a dialog or sheet (Save, confirm quit)?
func isAskingUser(_ app: NSRunningApplication) -> Bool {
    let el = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(el, 0.5)
    guard let window: [AXUIElement] = attr(el, kAXWindowsAttribute) else { return false }
    return window.contains { f in
        subrole(f) == kAXDialogSubrole // a minimized window is not a question
            || ((attr(f, kAXChildrenAttribute) as [AXUIElement]?) ?? []).contains { (attr($0, kAXRoleAttribute) as String?) == kAXSheetRole }
    }
}

/// Does the app answer at all? Not while it hangs or is busy saving.
func answers(_ app: NSRunningApplication) -> Bool {
    let a = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(a, 0.5)
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(a, kAXWindowsAttribute as CFString, &v) != .cannotComplete
}

/// `completion(true)` as soon as nothing from the bundle is running any more; `completion(false)` if the app stays open
func forceQuit(_ package: String, completion: ((Bool) -> Void)? = nil) {
    guard package != Bundle.main.bundlePath else { completion?(false); return }
    let apps = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.resolvingSymlinksInPath().path == package }
    guard !apps.isEmpty || !processesIn(package).isEmpty else { completion?(true); return }
    log("Quit app (Finder): \((package as NSString).lastPathComponent)")
    let start = QuitStart(apps)
    apps.forEach { $0.terminate() }
    followUp(package, apps, start: start, step: 1, dialog: false, completion: completion)
}

/// answered: half-seconds since the app stopped asking; silentSince: when it stopped responding
private func followUp(_ package: String, _ apps: [NSRunningApplication], start: QuitStart, step: Int, dialog: Bool, answered: Int = 0, silentSince: Date? = nil, completion: ((Bool) -> Void)?) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        let remaining = apps.filter { !$0.isTerminated }
        if !remaining.isEmpty {
            // Without permission Queet sees no dialogs, so never force quit (unsaved documents)
            guard AXIsProcessTrusted() else { log("Force quit skipped: no permission"); completion?(false); return }
            // Locked: a dialog would be invisible to Queet, so wait
            if windowsUnknown() { followUp(package, apps, start: start, step: step, dialog: dialog, completion: completion); return }
            // An app that hangs shows no windows at all, which says nothing about other desktops
            let responding = remaining.filter(answers)
            if responding.contains(where: isAskingUser) || step >= 6 && responding.contains(where: start.mayAskElsewhere) {
                if step < 600 { followUp(package, apps, start: start, step: step + 1, dialog: true, completion: completion) } // up to 5 min
                else { completion?(false) }
                return
            }
            // Not responding: it may still be saving, so allow 10 s before going on
            let silent = responding.count < remaining.count ? silentSince ?? Date() : nil
            if let silent, Date().timeIntervalSince(silent) < 10 {
                followUp(package, apps, start: start, step: step + 1, dialog: dialog, answered: answered, silentSince: silent, completion: completion); return
            }
            // Dialog gone, app still running: it needs a moment to save and quit. If it doesn't, quitting was cancelled,
            // so leave it open
            if dialog {
                if answered < (remaining.allSatisfy(hasNoWindow) ? 20 : 6) {
                    followUp(package, apps, start: start, step: step + 1, dialog: true, answered: answered + 1, silentSince: silent, completion: completion); return
                }
                log("Quit cancelled: \((package as NSString).lastPathComponent)"); completion?(false); return
            }
            if step < 6 { followUp(package, apps, start: start, step: step + 1, dialog: false, silentSince: silent, completion: completion); return } // 3 s of time
            for a in remaining { log("Force-quit: \(a.bundleIdentifier ?? "?")"); a.forceTerminate() }
        }
        // Give helper processes a moment, then first gently, then forcibly
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let rest = processesIn(package); guard !rest.isEmpty else { completion?(true); return }
            log("Quitting \(rest.count) remaining processes"); rest.forEach { kill($0, SIGTERM) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                processesIn(package).forEach { kill($0, SIGKILL) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { completion?(processesIn(package).isEmpty) }
            }
        }
    }
}

// MARK: Guard

/// If Queet crashes or another program kills it, macOS brings it back only at the next login. So a second, sleeping
/// process waits for its end and opens it again. Both are connected by a pipe: before a normal end Queet says
/// goodbye, after a crash or a kill the pipe just closes. If the guard is gone, Queet starts a new one.
var guardLink: Pipe?
var guardStarts: [Date] = []

func startGuard() {
    guardStarts.removeAll { Date().timeIntervalSince($0) > 600 }
    guard guardStarts.count < 3, let me = Bundle.main.executablePath, Bundle.main.bundlePath.hasSuffix(".app") else { return }
    if guardStarts.isEmpty, guardLink == nil {
        atexit { if let g = guardLink { _ = write(g.fileHandleForWriting.fileDescriptor, "q", 1) } }
    }
    guardStarts.append(Date())
    let link = Pipe(), alive = Pipe(), p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", "exec 3<&0; \"$0\" --guard <&3 3<&- &", me] // the shell ends, so the guard is no child of Queet
    // A clean environment: programs that kill everything carrying their marks (some terminals) leave the guard alone
    p.environment = ["HOME": NSHomeDirectory(), "USER": NSUserName(), "PATH": "/usr/bin:/bin"]
    p.standardInput = link; p.standardOutput = alive; p.standardError = FileHandle.nullDevice
    _ = fcntl(link.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    alive.fileHandleForReading.readabilityHandler = { h in
        guard h.availableData.isEmpty else { return }
        h.readabilityHandler = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { startGuard() }
    }
    do { try p.run(); guardLink = link } catch { alive.fileHandleForReading.readabilityHandler = nil; log("Guard: \(error.localizedDescription)") }
}

/// The guard process itself: sleeps until Queet ends
func runGuard() -> Never {
    setsid()
    guard FileHandle.standardInput.readDataToEndOfFile().isEmpty else { exit(0) }
    sleep(2)
    let app = Bundle.main.bundleURL
    let helper = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        .contains { $0.activationPolicy != .regular && !$0.isTerminated }
    guard !helper, FileManager.default.fileExists(atPath: app.path) else { exit(0) }
    // If it keeps crashing, leave it: at most three times in ten minutes
    let recent = ((defaults.array(forKey: "neustarts") as? [Date]) ?? []).filter { abs($0.timeIntervalSinceNow) < 600 }
    guard recent.count < 3 else { log("Ended unexpectedly again, not restarting"); exit(0) }
    defaults.set(recent + [Date()], forKey: "neustarts")
    log("Ended unexpectedly, restarting")
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-n", "-g", app.path, "--args", "--quiet"]
    p.standardError = FileHandle.nullDevice
    try? p.run(); p.waitUntilExit()
    exit(0)
}

// MARK: Launch

/// At login Queet registers itself (System Settings > General > Login Items).
/// Only once, so that turning it off there sticks.
func setUpAutostart() {
    guard !defaults.bool(forKey: "autostart-eingerichtet"), Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
    do { try SMAppService.mainApp.register(); defaults.set(true, forKey: "autostart-eingerichtet"); log("Autostart registered") }
    catch { log("Autostart: \(error)") }
}

/// Start time of a process (sysctl)
func startTime(_ pid: pid_t) -> Date? {
    var info = kinfo_proc(); var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let t = info.kp_proc.p_starttime
    return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000)
}

/// Launched by login? Then without a window. Detects the login event or a launch
/// shortly after the Dock (the Dock starts with every login).
func launchedAtLogin() -> Bool {
    if let e = NSAppleEventManager.shared().currentAppleEvent,
       e.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem { return true }
    guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first,
          let d = startTime(dock.processIdentifier),
          let me = startTime(ProcessInfo.processInfo.processIdentifier) else { return false }
    return me.timeIntervalSince(d) < 90
}

/// Launched from the DMG or the Downloads folder: offer to move Queet to "Applications"
func offerMoveToApplications() -> Bool {
    let path = Bundle.main.bundlePath
    guard !path.hasPrefix("/Applications/") else { return false }
    NSApp.activate()
    let a = NSAlert()
    a.messageText = L("Queet in „Programme“ legen?", "Move Queet to Applications?")
    a.informativeText = L("Dann startet Queet bei jeder Anmeldung von selbst.", "Then Queet starts by itself at every login.")
    a.addButton(withTitle: L("In „Programme“ legen", "Move to Applications")); a.addButton(withTitle: L("Nicht jetzt", "Not Now"))
    guard a.runModal() == .alertFirstButtonReturn else { return false }
    let target = URL(fileURLWithPath: "/Applications/Queet.app")
    let fm = FileManager.default
    do {
        // Replace an older copy without putting it into the Trash
        let aside = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        let old = aside.appendingPathComponent("Queet.app")
        let hadOld = fm.fileExists(atPath: target.path)
        if hadOld { try fm.moveItem(at: target, to: old) }
        do { try fm.copyItem(at: Bundle.main.bundleURL, to: target) } catch {
            if hadOld { try? fm.removeItem(at: target); try? fm.moveItem(at: old, to: target) }
            try? fm.removeItem(at: aside)
            throw error
        }
        try? fm.removeItem(at: aside)
    } catch {
        let f = NSAlert(); f.messageText = L("Das hat nicht geklappt.", "That didn’t work.")
        f.informativeText = L("Zieh Queet bitte selbst in den Ordner „Programme“.", "Please drag Queet into the Applications folder yourself."); f.runModal(); return false
    }
    // The user already opened the copy, macOS should not ask again
    let x = Process(); x.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
    x.arguments = ["-dr", "com.apple.quarantine", target.path]; try? x.run(); x.waitUntilExit()
    // Only after this process has ended: otherwise the copy takes it for the helper and just shows the settings
    Updater.restart(quietly: false)
}

/// Starts the settings window as its own process; the helper stays without UI
func openSettings() {
    let p = Process(); p.executableURL = Bundle.main.executableURL
    p.arguments = ["--settings"]
    p.standardError = FileHandle.nullDevice // do not put the window's messages in the log
    try? p.run()
}

final class Background: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        let launchedQuietly = CommandLine.arguments.contains("--quiet") || launchedAtLogin()
        if !launchedQuietly, offerMoveToApplications() { return }
        setUpAutostart()
        startGuard()
        startBackground()
        Net.removeOldFiles()
        Updater.startAutomatic()
        if !launchedQuietly { openSettings() }
    }
    /// When the user opens Queet (Spotlight, double-click), macOS sends that to the running helper
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openSettings(); return false
    }
}
if CommandLine.arguments.contains("--guard") { runGuard() }
let background = Background()
NSApplication.shared.servicesProvider = services

if CommandLine.arguments.contains("--check") {
    print(AXIsProcessTrusted() ? "Permission: yes" : "Permission: no")
    print("Screen locked:", screenLocked() ? "yes" : "no")
    print("Autostart:", SMAppService.mainApp.status.rawValue == 1 ? "on" : "off")
    for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
        print(app.bundleIdentifier ?? "?", isCandidate(app) ? "would be quit without windows" : "exempt", hasWindow(app) ? "– has windows" : "– no windows")
    }
    exit(0)
}
let me = ProcessInfo.processInfo.processIdentifier
let others = NSRunningApplication.runningApplications(withBundleIdentifier: "com.zzuuuiii.queet").filter { $0.processIdentifier != me }
// Only a settings window running (e.g. opened during an update restart): become the helper
let helperRunning = others.contains { $0.activationPolicy != .regular }
if CommandLine.arguments.contains("--settings") || helperRunning {
    // Only the settings window, its own process that ends with the window.
    // If one is already open, bring it to the front.
    if let existing = others.first(where: { $0.activationPolicy == .regular }) { existing.activate(); exit(0) }
    SettingsApp.start()
} else {
    // Background helper without UI (no Dock icon: LSUIElement)
    NSApplication.shared.delegate = background
}
NSApplication.shared.run()
