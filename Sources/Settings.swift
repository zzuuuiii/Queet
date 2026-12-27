import SwiftUI
import AppKit
import ApplicationServices

// MARK: Queet settings in the style of BarDrop
//
// Opens when the app is started by hand (double-click, Spotlight). The background helper
// runs separately (login item) and rereads the values on every check, so changes apply
// immediately. Closing the window only ends the window process.

/// Values in the com.zzuuuiii.queet domain (the UserDefaults keys are persisted: do not rename)
final class QueetSettings: ObservableObject {
    private let d = UserDefaults.standard

    @Published var enabled: Bool { didSet { d.set(!enabled, forKey: "pause") } }
    @Published var grace: Double { didSet { d.set(grace, forKey: "gnadenfrist") } }
    @Published var exceptions: [String] { didSet { d.set(exceptions, forKey: "ausnahmen") } }
    @Published var trusted = AXIsProcessTrusted()
    @Published var history: [(id: String, time: Date)] = []

    init() {
        enabled = !d.bool(forKey: "pause")
        let f = d.double(forKey: "gnadenfrist")
        grace = f > 0 ? f : 0.5
        exceptions = (d.array(forKey: "ausnahmen") as? [String]) ?? []
        // Recheck the permission while the window is open (it is granted in System Settings)
        readHistory()
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            let now = AXIsProcessTrusted()
            if self?.trusted != now { self?.trusted = now }
            self?.readHistory()
        }
    }

    private func readHistory() {
        let fresh = ((d.array(forKey: "verlauf") as? [[String: Any]]) ?? []).compactMap { e -> (id: String, time: Date)? in
            guard let id = e["id"] as? String, let time = e["zeit"] as? Date else { return nil }
            return (id, time)
        }
        if fresh.map(\.id) != history.map(\.id) || fresh.map(\.time) != history.map(\.time) { history = fresh }
    }

    func isNeverQuit(_ id: String) -> Bool { exceptions.contains(id) }

    func neverQuit(_ id: String) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) {
            if !exceptions.contains(id) { exceptions.append(id) }
        }
    }

    var list: [String] {
        get { exceptions }
        set { exceptions = newValue }
    }
}

// MARK: App and window

enum SettingsApp {
    static let settings = QueetSettings()
    static var window: NSWindow?
    private static let delegate = Delegate()

    /// Separate process just for the window; it ends with the window
    static func start() {
        NSApplication.shared.delegate = delegate
        // For product images: QUEET_APPEARANCE=light|dark
        switch ProcessInfo.processInfo.environment["QUEET_APPEARANCE"] {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        show()
    }

    static func show() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.mainMenu = makeMenu()
        let w = window ?? makeWindow()
        window = w
        w.makeKeyAndOrderFront(nil)
        app.activate()
    }

    private final class Delegate: NSObject, NSApplicationDelegate {
        func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
        func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
            SettingsApp.show()
            return true
        }
    }

    /// Minimal menu so that ⌘W, ⌘Q and Edit work as usual
    private static func makeMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(ClosureMenuItem(L("Nach Updates suchen …", "Check for Updates…")) { MainActor.assumeIsolated { Updater.check() } })
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Queet ausblenden", "Hide Queet"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Einstellungen schließen", "Close Settings"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: L("Fenster", "Window"))
        windowMenu.addItem(withTitle: L("Schließen", "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: L("Im Dock ablegen", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        return main
    }

    static let size = NSSize(width: 440, height: 580)

    /// Window like the BarDrop settings: translucent, tall title bar without a title
    private static func makeWindow() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.toolbar = NSToolbar(identifier: "QueetEinstellungen")
        if #available(macOS 26.0, *) { w.toolbarStyle = .unifiedCompact } else { w.toolbarStyle = .unified }
        w.titlebarSeparatorStyle = .none
        w.title = "Queet"
        w.isMovableByWindowBackground = false
        w.isReleasedWhenClosed = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.contentView = NSHostingView(rootView: SettingsRoot(settings: settings))
        w.setContentSize(size)
        w.center()
        w.setFrameAutosaveName("QueetEinstellungen")
        return w
    }
}

// MARK: Content

struct SettingsRoot: View {
    @ObservedObject var settings: QueetSettings

    var body: some View {
        detail
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SettingsTheme.contentBackdrop)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SettingsBackdrop().ignoresSafeArea())
            .ignoresSafeArea()
    }

    /// As in BarDrop: from macOS 26 the heading sits as a bar above the content.
    /// No sidebar: the traffic lights have the title bar to themselves, the name sits below
    /// on the same left edge as the cards
    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 46)
            heading
                .padding(.leading, 20)
                .padding(.bottom, 14)
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Just the name, no symbol
    private var heading: some View {
        Text("Queet")
            .font(.system(size: 17, weight: .semibold))
    }

    private var page: some View {
        SettingsPage {
            if !settings.trusted {
                SettingsSection(note: L("Ohne diese Freigabe kann Queet nicht sehen, wann ein Fenster zugeht.", "Without this permission, Queet can’t see when a window closes.")) {
                    SettingsRow(L("Zugriff auf Bedienungshilfen fehlt", "Accessibility access is missing")) {
                        Button(L("Öffnen", "Open")) { openAccessibilitySettings() }
                            .buttonStyle(KlackButtonStyle())
                    }
                }
            }

            SettingsSection {
                ToggleRow(L("Apps beim Schließen beenden", "Quit apps when closed"), isOn: $settings.enabled)
                // Slider in seconds, value on the right
                VStack(spacing: 0) {
                    SettingsRow(L("Wartezeit", "Delay"),
                                info: L("So lange wartet Queet nach dem letzten Fenster, bevor die App beendet wird. Direkt nach dem Start einer App und nach einem Öffnen-Fenster wartet es länger, damit nichts beim Laden beendet wird.", "How long Queet waits after the last window closes before quitting the app. Right after an app launches, and after an Open window, it waits longer so nothing is quit while loading.")) {
                        Text(settings.grace.formatted(.number.precision(.fractionLength(1...2))) + " s")
                            .font(.system(size: 12.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().strokeBorder(Color.primary.opacity(0.15)))
                    }
                    // Coarse steps of 0.25 s with haptic feedback on each step
                    Slider(value: Binding(get: { settings.grace },
                                          set: { new in
                                              let step = (new * 4).rounded() / 4
                                              guard step != settings.grace else { return }
                                              settings.grace = step
                                              NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                                          }), in: 0.25...2, step: 0.25)
                        .padding(.horizontal, SettingsTheme.rowPadding)
                        .padding(.bottom, 12)
                }
                .disabled(!settings.enabled)
            }

            SettingsSection(L("Zuletzt beendet", "Recently Quit")) {
                if settings.history.isEmpty {
                    Text(L("Noch keine App beendet", "No apps quit yet"))
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, SettingsTheme.rowPadding)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                ForEach(Array(settings.history.prefix(3)), id: \.id) { e in
                    let never = settings.isNeverQuit(e.id)
                    AppRow(bundleID: e.id, button: never ? nil : L("Nie beenden", "Never Quit"), hint: never ? L("Wird nie beendet", "Never quit") : nil) {
                        settings.neverQuit(e.id)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SettingsSection(L("Ausnahmen", "Exceptions")) {
                    if settings.list.isEmpty {
                        Text(L("Keine Apps ausgenommen", "No apps excluded"))
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, SettingsTheme.rowPadding)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    ForEach(settings.list, id: \.self) { id in
                        AppRow(bundleID: id, button: L("Entfernen", "Remove")) {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) {
                                settings.list.removeAll { $0 == id }
                            }
                        }
                    }
                }
                AddAppRow(settings: settings)
                    .padding(.top, 4)
            }
            .disabled(!settings.enabled)
        }
    }

    private func openAccessibilitySettings() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Name and icon of an app, read once and cached (otherwise the icons flicker on hover,
/// because every redraw reloads them)
@MainActor private enum AppInfo {
    static var cache: [String: (name: String, icon: NSImage?)] = [:]
    static func read(_ id: String) -> (name: String, icon: NSImage?) {
        if let c = cache[id] { return c }
        var e: (name: String, icon: NSImage?) = (id, nil)
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            e = ((FileManager.default.displayName(atPath: url.path) as NSString).deletingPathExtension,
                 NSWorkspace.shared.icon(forFile: url.path))
        }
        cache[id] = e; return e
    }
}

/// An app in a list: icon, name; on hover it gets a gray background and a button on the right.
/// The same for "Recently Quit" and "Exceptions".
private struct AppRow: View {
    let bundleID: String
    let button: String?
    var hint: String? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let info = AppInfo.read(bundleID)
        HStack(spacing: 10) {
            Group {
                if let icon = info.icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "app.dashed").font(.system(size: 18)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 24, height: 24)
            Text(info.name).font(.system(size: 13.5)).lineLimit(1)
            Spacer(minLength: 8)
            if hovering, let button {
                Button(button, action: action).buttonStyle(KlackButtonStyle())
            } else if let hint {
                Text(hint).font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, SettingsTheme.rowPadding)
        .frame(height: 44)
        .background(Color.primary.opacity(hovering && button != nil ? 0.04 : 0))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// "+ ⌄" below the list: choose a recently opened app or another one (as in BarDrop).
private struct AddAppRow: View {
    @ObservedObject var settings: QueetSettings
    @State private var frame: CGRect = .zero

    var body: some View {
        AddListRow(title: L("App hinzufügen", "Add App"), frame: $frame, action: showMenu)
    }

    private func showMenu() {
        let own = Bundle.main.bundleIdentifier
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .sorted { ($0.launchDate ?? .distantPast) > ($1.launchDate ?? .distantPast) }
            .compactMap { app -> (id: String, name: String, icon: NSImage?)? in
                guard let id = app.bundleIdentifier, id != own, id != "com.apple.finder",
                      !settings.list.contains(id) else { return nil }
                return (id, app.localizedName ?? id, app.icon)
            }
            .prefix(8)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let menu = NSMenu()
        if !running.isEmpty {
            menu.addItem(.sectionHeader(title: L("Geöffnete Apps", "Open Apps")))
            for app in running {
                let item = ClosureMenuItem(app.name) { add(app.id) }
                if let icon = app.icon { item.image = MenuIcon.file(icon) }
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        let other = ClosureMenuItem(L("Andere App wählen", "Choose Other App…")) { choose() }
        other.image = MenuIcon.file(NSWorkspace.shared.icon(forFile: "/Applications"))
        menu.addItem(other)
        MenuPresenter.show(menu, below: frame)
    }

    private func add(_ id: String) {
        guard !settings.list.contains(id) else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) {
            settings.list.append(id)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = L("Hinzufügen", "Add")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier { add(id) }
        }
    }
}
