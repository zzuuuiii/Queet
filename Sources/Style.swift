// Copied from BarDrop's SettingsStyle.swift so the settings look the same.
import SwiftUI
import AppKit

// MARK: Settings in the style of Klack
//
// Custom building blocks instead of the system form, so the window looks the same on every
// macOS version: gray surface, on it cards with rows and
// thin separator lines, short headings, elongated switches, plain
// selection menus with ⌃⌄. Dimensions and colors are measured from Klack.

enum SettingsTheme {
    // Dark: colors taken from Klack. Light: macOS system colors, so contrasts,
    // surfaces and lines look like in Apple's own windows. Sidebar and content
    // sit slightly translucent over the desktop, cards and selection lists too,
    // but clearly less so.
    /// Opacity of sidebar and content over the desktop (dark). Translucent, but text and
    /// cards stay calm on any background.
    static let backdropOpacity = 0.48
    static let contentBackdrop = dynamic(dark: rgb(0.192, 0.196, 0.2, backdropOpacity),
                                         light: systemColor(.windowBackgroundColor, alpha: 0.66))
    /// Selection lists sit directly over the (blurred) desktop: somewhat more see-through
    /// than the cards, but less than the background
    static let menuOpacity = 0.72
    /// Cards. Dark is lighter than the content beneath, as in Klack (content 85, card 94 of 255).
    /// Light likewise as in Klack (content 230, card 244): slightly gray instead of pure white, same see-through
    /// Dark is a hint of white instead of a fixed gray: over a light desktop a fixed gray
    /// was as light as the background and the card edges disappeared. White on top is
    /// lighter than its surroundings on any background
    static let card = dynamic(dark: NSColor.white.withAlphaComponent(0.075),
                              light: rgb(0.97, 0.97, 0.97, 0.78))
    /// Surface of the selection lists
    static let menu = dynamic(dark: rgb(0.184, 0.188, 0.188, menuOpacity),
                              light: systemColor(.controlBackgroundColor, alpha: 0.9))
    /// Border of the cards
    static let cardBorder = dynamic(dark: NSColor.white.withAlphaComponent(0.11), light: .separatorColor)
    /// Separator lines between rows, track of the sliders
    static let separator = dynamic(dark: NSColor.white.withAlphaComponent(0.09), light: .separatorColor)
    /// Switched-off switch, well of the sliders
    static let switchOff = dynamic(dark: rgb(0.255, 0.259, 0.259), light: .quaternaryLabelColor)

    // Controls (dark unchanged, light with system colors)
    /// Knob of the switches and sliders: white in light, as in macOS
    static let knob = dynamic(dark: rgb(0.9, 0.9, 0.9), light: .white)
    static let knobOn = dynamic(dark: rgb(0.86, 0.91, 0.99), light: .white)
    /// Gray buttons in light: white with a thin border like macOS buttons (for dark see KlackButtonStyle)
    static let buttonLight = Color(nsColor: .controlColor)
    static let buttonLightHover = Color(nsColor: rgb(0.96, 0.96, 0.96))
    static let buttonLightPressed = Color(nsColor: rgb(0.9, 0.9, 0.9))
    /// Border of the buttons: light only (dark without border as before)
    static let buttonBorder = dynamic(dark: .clear, light: .separatorColor)
    /// Shadow of the buttons: light only, as in macOS
    static let controlShadow = dynamic(dark: .clear, light: NSColor.black.withAlphaComponent(0.12))

    static let rowHeight: CGFloat = 45
    static let cardRadius: CGFloat = 11
    static let rowPadding: CGFloat = 12

    private static func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    /// System color with its own opacity, resolved in the light appearance
    private static func systemColor(_ color: NSColor, alpha: CGFloat) -> NSColor {
        var resolved = color
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        return resolved.withAlphaComponent(alpha)
    }

    private static func dynamic(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

/// A page of the settings: scrolling vertically, sections one below the other.
/// `footer` always sits at the very bottom of the page (buttons like "Import"), even if the
/// content is shorter than the window; with long content it sits below it.
struct SettingsPage<Content: View, Footer: View>: View {
    let content: Content
    let footer: Footer
    /// Subpages (plugins): when the value changes, new content arrives and the page jumps to
    /// the top. The scroll view itself stays the same: a new one (`.id` on the whole
    /// page) loses the bar below the heading from macOS 26.
    var page: AnyHashable?
    init(page: AnyHashable? = nil, @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.page = page
        self.content = content()
        self.footer = footer()
    }

    /// Visible height of the page (without the bar with the heading above it)
    @State private var visibleHeight: CGFloat = 0

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                content
                if Footer.self != EmptyView.self {
                    Spacer(minLength: 0)
                    footer
                }
            }
            .id(page)
            .padding(.leading, 20)
            .padding(.trailing, 18)
            .padding(.top, 4)
            .padding(.bottom, Footer.self == EmptyView.self ? 24 : 16)
            .frame(maxWidth: .infinity, minHeight: visibleHeight, alignment: .topLeading)
        }
        .modifier(ScrollToTopOnPage(page: page, legacy: { proxy.scrollTo($0, anchor: .top) }))
        }
        // Do not wrap in GeometryReader: that separated the page from the bar above it
        .onGeometryChange(for: CGFloat.self) { $0.size.height - $0.safeAreaInsets.top - $0.safeAreaInsets.bottom } action: {
            visibleHeight = max(0, $0)
        }
        .scrollIndicators(.automatic)
        // Up to macOS 15 nothing scrolls under the page heading, from macOS 26 the
        // content runs under it as in Apple's apps (SettingsRoot.detail)
        .modifier(HardTopEdge())
    }
}

extension SettingsPage where Footer == EmptyView {
    init(page: AnyHashable? = nil, @ViewBuilder content: () -> Content) {
        self.init(page: page, content: content, footer: { EmptyView() })
    }
}

/// New subpage: all the way to the top. From macOS 15 via the edge of the scroll view, which counts the
/// bar with the heading. `scrollTo(id, anchor: .top)` put the start of the page
/// under this bar: going forward and back, something at the top was cut off, and the bar
/// turned gray as when scrolling
private struct ScrollToTopOnPage: ViewModifier {
    let page: AnyHashable?
    let legacy: (AnyHashable?) -> Void

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.modifier(EdgeScroll(page: page))
        } else {
            content.onChange(of: page) { _, new in legacy(new) }
        }
    }

    @available(macOS 15.0, *)
    private struct EdgeScroll: ViewModifier {
        let page: AnyHashable?
        @State private var position = ScrollPosition(edge: .top)

        func body(content: Content) -> some View {
            content
                .scrollPosition($position)
                .onChange(of: page) { _, _ in position.scrollTo(edge: .top) }
        }
    }
}

/// From macOS 26 the page heading sits as a bar over the content (`safeAreaBar` in
/// SettingsRoot.detail), the content runs under it when scrolling. The transition there is provided by
/// the window's title bar itself (glass as in System Settings). An
/// additional transition from SwiftUI already sat over the top edge of the first card at rest
/// and made the bar wider, so it is off. Up to macOS 15 it is clipped as before.
private struct HardTopEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            // Do not clip: the frame of the scroll view ends below the heading, with
            // `.clipped()` nothing ran beneath it, and a stripe appeared there
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content.clipped()
        }
    }
}

/// Section: heading (optionally with info and buttons), card, a hint below.
struct SettingsSection<Content: View, Trailing: View>: View {
    let title: String?
    var info: String?
    var note: String?
    var noteColor: Color = .secondary
    let trailing: () -> Trailing
    let content: Content

    init(_ title: String? = nil, info: String? = nil, note: String? = nil, noteColor: Color = .secondary,
         @ViewBuilder trailing: @escaping () -> Trailing,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.info = info
        self.note = note
        self.noteColor = noteColor
        self.trailing = trailing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if title != nil || info != nil {
                SettingsHeader(title ?? "", info: info, trailing: trailing)
                    .padding(.horizontal, 8)
            }
            SettingsCard { content }
            if let note, !note.isEmpty {
                SectionNote(note, color: noteColor)
                    .padding(.horizontal, 8)
            }
        }
    }
}

extension SettingsSection where Trailing == EmptyView {
    init(_ title: String? = nil, info: String? = nil, note: String? = nil, noteColor: Color = .secondary,
         @ViewBuilder content: () -> Content) {
        self.init(title, info: info, note: note, noteColor: noteColor,
                  trailing: { EmptyView() }, content: content)
    }
}

/// Card with thin lines between the rows.
struct SettingsCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        _VariadicView.Tree(DividedRows()) { content }
            .background(
                RoundedRectangle(cornerRadius: SettingsTheme.cardRadius, style: .continuous)
                    .fill(SettingsTheme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SettingsTheme.cardRadius, style: .continuous)
                    .strokeBorder(SettingsTheme.cardBorder, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: SettingsTheme.cardRadius, style: .continuous))
    }
}

/// Puts a thin line between the rows of a card.
private struct DividedRows: _VariadicView_MultiViewRoot {
    func body(children: _VariadicView.Children) -> some View {
        let last = children.last?.id
        VStack(spacing: 0) {
            ForEach(children) { child in
                child
                if child.id != last {
                    Rectangle()
                        .fill(SettingsTheme.separator)
                        .frame(height: 1)
                }
            }
        }
    }
}

/// Row: label on the left (optionally with info), control on the right.
struct SettingsRow<Control: View>: View {
    let title: String
    var subtitle: String?
    var info: String?
    let control: Control

    init(_ title: String, subtitle: String? = nil, info: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.subtitle = subtitle
        self.info = info
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13.5))
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                if let info { InfoButton(info) }
            }
            Spacer(minLength: 8)
            control
        }
        .padding(.horizontal, SettingsTheme.rowPadding)
        .frame(minHeight: SettingsTheme.rowHeight)
    }
}

/// Row with switch.
struct ToggleRow: View {
    let title: String
    var info: String?
    @Binding var isOn: Bool

    init(_ title: String, info: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.info = info
        self._isOn = isOn
    }

    var body: some View {
        SettingsRow(title, info: info) {
            // The switch itself has no text: otherwise VoiceOver reads only "Switch, on"
            KlackSwitch(isOn: $isOn)
                .accessibilityLabel(title)
        }
        .contentShape(Rectangle())
    }
}

/// Elongated switch as in Klack: 48 × 24, knob as a capsule.
struct KlackSwitch: View {
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        if #available(macOS 26.0, *) {
            // From macOS 26 the system switch: when toggling and dragging its knob
            // becomes Liquid Glass, just like in System Settings
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        } else {
            klack
        }
    }

    private var klack: some View {
        Button {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { isOn.toggle() }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? Color(nsColor: .controlAccentColor) : SettingsTheme.switchOff)
                Capsule()
                    .fill(isOn ? SettingsTheme.knobOn : SettingsTheme.knob)
                    .frame(width: 27, height: 18)
                    .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
                    .padding(.horizontal, 3)
            }
            .frame(width: 48, height: 24)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? L("Ein", "On") : L("Aus", "Off"))
    }
}

/// Remembers the position of a view in the window (for menus that are aligned to it).
private struct FrameReader: ViewModifier {
    @Binding var frame: CGRect
    func body(content: Content) -> some View {
        content.background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { frame = geo.frame(in: .global) }
                    .onChange(of: geo.frame(in: .global)) { _, new in frame = new }
            }
        )
    }
}

extension View {
    func readFrame(_ frame: Binding<CGRect>) -> some View { modifier(FrameReader(frame: frame)) }
}

/// Shows a menu at a fixed place in the settings window instead of at the mouse pointer.
enum MenuPresenter {
    /// Selection under the value, right-aligned to it (the values are on the right in the row)
    static func show(_ menu: NSMenu, over frame: CGRect, selected: NSMenuItem?) {
        // From macOS 26 the system menu (Liquid Glass): the chosen entry over the value,
        // as with macOS pop-up buttons
        if #available(macOS 26.0, *), let view = settingsView {
            matchAppearance(menu, to: view)
            menu.popUp(positioning: selected, at: point(frame.minX, frame.minY, in: view), in: view)
            return
        }
        menu.popUp(positioning: selected, at: NSEvent.mouseLocation, in: nil) // BarDrop: own menu up to macOS 15
    }

    /// List under a button, left-aligned to it; with too little room, upward
    static func show(_ menu: NSMenu, below frame: CGRect) {
        if #available(macOS 26.0, *), let view = settingsView {
            matchAppearance(menu, to: view)
            // If the room under the button is not enough (window low on the screen), the
            // menu opens upward; otherwise the screen edge cut it off and it had to scroll
            var at = point(frame.minX, frame.maxY + 4, in: view)
            if let window = view.window, let screen = window.screen {
                let below = window.convertPoint(toScreen: view.convert(at, to: nil)).y - screen.visibleFrame.minY
                if menu.size.height > below {
                    at = point(frame.minX, frame.minY - 4 - menu.size.height, in: view)
                }
            }
            menu.popUp(positioning: nil, at: at, in: view)
            return
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) // BarDrop: own menu up to macOS 15
    }

    /// Content of the settings window (the frames come from SwiftUI, measured from the top left)
    private static var settingsView: NSView? {
        (SettingsApp.window?.isVisible == true ? SettingsApp.window : nil)?.contentView
    }

    /// The menu light or dark like the window, i.e. as the system is set
    private static func matchAppearance(_ menu: NSMenu, to view: NSView) {
        menu.appearance = view.effectiveAppearance
        menu.items.compactMap(\.submenu).forEach { matchAppearance($0, to: view) }
    }

    private static func point(_ x: CGFloat, _ y: CGFloat, in view: NSView) -> NSPoint {
        NSPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y)
    }
}

/// Gray button like "Check Updates…" in Klack.
struct KlackButtonStyle: ButtonStyle {
    var prominent = false
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        KlackButtonBody(configuration: configuration, prominent: prominent, destructive: destructive)
    }

    private struct KlackButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        let destructive: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme
        @State private var hovering = false

        /// Dark as in Klack (unchanged), light like the macOS buttons
        private var background: Color {
            if colorScheme == .dark {
                return Color.primary.opacity(configuration.isPressed ? 0.2 : hovering ? 0.15 : 0.11)
            }
            return configuration.isPressed ? SettingsTheme.buttonLightPressed
                : hovering ? SettingsTheme.buttonLightHover : SettingsTheme.buttonLight
        }

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(prominent ? Color.white : destructive ? Color.red : Color.primary)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(prominent ? Color(nsColor: .controlAccentColor) : background)
                        .shadow(color: prominent ? .clear : SettingsTheme.controlShadow, radius: 0.5, y: 0.5)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(prominent ? Color.clear : SettingsTheme.buttonBorder, lineWidth: 0.5)
                )
                .opacity(isEnabled ? (configuration.isPressed && prominent ? 0.85 : 1) : 0.45)
                .onHover { hovering = $0 }
        }
    }
}

/// Heading of a section: title on the left, optionally info and further buttons on the right.
struct SettingsHeader<Trailing: View>: View {
    let title: String
    var info: String?
    let trailing: () -> Trailing

    init(_ title: String, info: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.info = info
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if let info { InfoButton(info) }
            trailing()
        }
    }
}

/// Small round info symbol; a click shows the explanation.
struct InfoButton: View {
    let text: String
    @State private var shown = false
    @State private var hovering = false

    init(_ text: String) { self.text = text }

    var body: some View {
        Button {
            shown.toggle()
        } label: {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(Color.secondary.opacity(hovering ? 0.95 : 0.6))
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading)
                .padding(12)
        }
        .accessibilityLabel("Info")
    }
}

/// Explanatory text below a card: always left-aligned.
struct SectionNote: View {
    let text: String
    var color: Color = .secondary
    init(_ text: String, color: Color = .secondary) {
        self.text = text
        self.color = color
    }
    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(color)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Blur of the desktop behind the window; the colors of sidebar and content
/// lie slightly translucent over it.
struct SettingsBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}


extension SettingsTheme {
    /// Light gradient for colored symbol tiles as in System Settings: a touch
    /// lighter at the top, the color itself at the bottom
    static func iconGradient(_ tint: Color) -> LinearGradient {
        LinearGradient(colors: iconColors(tint), startPoint: .top, endPoint: .bottom)
    }

    /// Colors of this gradient, top and bottom
    static func iconColors(_ tint: Color) -> [Color] {
        let base = NSColor(tint).usingColorSpace(.sRGB) ?? NSColor(tint)
        let top = base.blended(withFraction: 0.18, of: .white) ?? base
        return [Color(nsColor: top), tint]
    }
}

extension View {
    /// Light shadow under a colored symbol tile as in System Settings.
    /// `size`: edge length of the tile, the shadow grows with it.
    func iconTileShadow(size: CGFloat) -> some View {
        let k = size / 22
        return shadow(color: .black.opacity(0.28), radius: 1.1 * k, y: 0.7 * k)
    }

    /// Hint of a shadow under the white glyph on the tile
    func iconGlyphShadow(size: CGFloat) -> some View {
        let k = size / 22
        return shadow(color: .black.opacity(0.22), radius: 0.6 * k, y: 0.5 * k)
    }
}

// MARK: Small helpers

/// German if the app's language (system language or per-app setting) is German, otherwise English
let german: Bool = {
    let b = Bundle.main
    if b.localizations.contains("de") { return b.preferredLocalizations.first == "de" }
    return Locale.preferredLanguages.first?.hasPrefix("de") ?? false
}()

/// Picks the German or English text
func L(_ de: String, _ en: String) -> String { german ? de : en }

/// Menu item with action (BarDrop: DragSource.swift)
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("init(coder:) not supported") }
    @objc private func fire() { handler() }
}

/// App icons in menus (BarDrop: SettingsView.swift)
enum MenuIcon {
    static let size: CGFloat = 16
    static func file(_ icon: NSImage) -> NSImage {
        let copy = (icon.copy() as? NSImage) ?? icon
        copy.size = NSSize(width: size, height: size)
        return copy
    }
}

/// Below a list: small button "+ ⌄" that opens the menu for adding (actions,
/// excluded apps), like under lists in macOS. What it does is shown
/// on hover
struct AddListRow: View {
    let title: String
    var enabled = true
    @Binding var frame: CGRect
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack {
            Button(action: action) {
                HStack(spacing: 7) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .opacity(0.8)
                }
                .foregroundStyle(enabled ? Color.primary.opacity(0.9) : Color.secondary)
                .padding(.horizontal, 11)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(SettingsTheme.card)
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(hovering && enabled ? 0.06 : 0)))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(SettingsTheme.cardBorder, lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .onHover { hovering = $0 }
            .help(title)
            .accessibilityLabel(title)
            .readFrame($frame)
            Spacer()
        }
        .padding(.leading, 2)
    }
}
