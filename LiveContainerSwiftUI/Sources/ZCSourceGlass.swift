//
//  ZCSourceGlass.swift
//  LiveContainerSwiftUI
//
//  Liquid Glass helpers ported from Jonny's LC fork
//  (Utilities/ViewExtensions.swift) for the 软件源
//  built-in app: frost overlays, glass capsule/rounded
//  backgrounds, glass form rows, search-bar glass and
//  the glass segmented control. The fork's global
//  navigation-title shadow installer is not ported —
//  zContainer manages its own bar appearance.
//

import SwiftUI
import UIKit

// One glass recipe for the chrome that used to sit
// opaque over the LCHome wallpaper: the search bars,
// the sources segment picker and filter chips, and
// the Form/List rows on the settings, tweaks and
// app-settings pages. iOS 26/27 wears real Liquid
// Glass (regular, the App cards' style) behind the
// same availability + isLiquidGlassEnabled gate the
// cards use; below that, a thin material stands in
// so the wallpaper still shows through, blurred —
// the closest pre-26 reading of the same surface.
// Tinted variants keep the cards' 0.18 tint unless
// a caller asks for a stronger selection tint.

/// The frost layer that rides on every glass
/// surface (Jonny 2026-12-13, #57 device feedback):
/// regular glass over a bright wallpaper washed
/// the light-mode text out — black type on clear
/// glass over a busy photo has almost no contrast
/// where the photo runs light, and the wallpaper's
/// own brightness does not follow the appearance.
/// A white frost in light mode (black, far
/// lighter, in dark — dark already read well and
/// stays near-untouched) gives the type a floor
/// to stand on while the wallpaper still shows
/// through the glass around it.
struct LCFrostOverlay<S: Shape>: View {
    let shape: S
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        shape.fill(colorScheme == .dark
            ? Color.black.opacity(0.10)
            : Color.white.opacity(0.30))
    }
}

/// The same frost as a dynamic UIColor, for the
/// UIKit glass surfaces (the two banner cards,
/// the search field).
func lcFrostUIColor() -> UIColor {
    UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.black.withAlphaComponent(0.10)
            : UIColor.white.withAlphaComponent(0.30)
    }
}

/// The card frost: the same idea as LCFrostOverlay
/// at roughly half strength (Jonny 2026-12-13,
/// #64 follow-up: the App/source/folder cards
/// read too milky over the wallpaper and should
/// let more of it through). Cards carry their
/// own type at full label strength, so a thinner
/// floor still keeps them readable; the settings
/// Form slabs keep the full-strength frost above,
/// whose headers and footers sit straight on the
/// wallpaper.
struct LCCardFrostOverlay<S: Shape>: View {
    let shape: S
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        shape.fill(colorScheme == .dark
            ? Color.black.opacity(0.05)
            : Color.white.opacity(0.16))
    }
}

/// The card frost as a dynamic UIColor, for the
/// UIKit card glass (the two banner cards).
func lcCardFrostUIColor() -> UIColor {
    UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.black.withAlphaComponent(0.05)
            : UIColor.white.withAlphaComponent(0.16)
    }
}

/// Installs the card frost view into a glass
/// effect view's content view, pinned to its
/// edges. Idempotent by tag, like lcInstallFrost.
func lcInstallCardFrost(in effectView: UIVisualEffectView) {
    let tag = 774413
    if effectView.contentView.subviews.contains(where: { $0.tag == tag }) { return }
    let frost = UIView()
    frost.tag = tag
    frost.isUserInteractionEnabled = false
    frost.backgroundColor = lcCardFrostUIColor()
    frost.translatesAutoresizingMaskIntoConstraints = false
    effectView.contentView.addSubview(frost)
    NSLayoutConstraint.activate([
        frost.leadingAnchor.constraint(equalTo: effectView.contentView.leadingAnchor),
        frost.trailingAnchor.constraint(equalTo: effectView.contentView.trailingAnchor),
        frost.topAnchor.constraint(equalTo: effectView.contentView.topAnchor),
        frost.bottomAnchor.constraint(equalTo: effectView.contentView.bottomAnchor),
    ])
}

/// Installs the frost view into a glass effect
/// view's content view, pinned to its edges.
/// Idempotent by tag, so update paths that run
/// per render can call it freely.
func lcInstallFrost(in effectView: UIVisualEffectView) {
    let tag = 774412
    if effectView.contentView.subviews.contains(where: { $0.tag == tag }) { return }
    let frost = UIView()
    frost.tag = tag
    frost.isUserInteractionEnabled = false
    frost.backgroundColor = lcFrostUIColor()
    frost.translatesAutoresizingMaskIntoConstraints = false
    effectView.contentView.addSubview(frost)
    NSLayoutConstraint.activate([
        frost.leadingAnchor.constraint(equalTo: effectView.contentView.leadingAnchor),
        frost.trailingAnchor.constraint(equalTo: effectView.contentView.trailingAnchor),
        frost.topAnchor.constraint(equalTo: effectView.contentView.topAnchor),
        frost.bottomAnchor.constraint(equalTo: effectView.contentView.bottomAnchor),
    ])
}

/// A soft halo for type that sits directly on the
/// wallpaper (grid names, section headers): white
/// behind black type in light mode, black behind
/// white type in dark — the wallpaper's local
/// brightness is unknowable, the halo is not.
struct LCWallpaperTextShadow: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.shadow(color: colorScheme == .dark
                ? Color.black.opacity(0.55)
                : Color.white.opacity(0.65),
            radius: 3, x: 0, y: 0.5)
    }
}

extension View {
    func lcWallpaperTextShadow() -> some View {
        modifier(LCWallpaperTextShadow())
    }
}

/// Capsule glass background (segmented control,
/// filter chips). `tint` nil = clear glass;
/// `fallbackFill` nil = thin material below iOS 26,
/// otherwise that solid fill (the accent selection
/// colour, as the old chips wore).
@ViewBuilder
func lcGlassCapsuleBackground(tint: Color? = nil,
                              tintOpacity: Double = 0.18,
                              fallbackFill: Color? = nil) -> some View {
    if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
        if let tint {
            Color.clear
                .glassEffect(.regular.tint(tint.opacity(tintOpacity)), in: .capsule)
                .overlay { LCFrostOverlay(shape: Capsule()) }
        } else {
            Color.clear
                .glassEffect(.regular, in: .capsule)
                .overlay { LCFrostOverlay(shape: Capsule()) }
        }
    } else if let fallbackFill {
        Capsule().fill(fallbackFill)
    } else {
        Capsule()
            .fill(.thinMaterial)
            .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}

/// Rounded-rectangle glass background for card-like
/// containers (the sources error card).
@ViewBuilder
func lcGlassRoundedBackground(cornerRadius: CGFloat, tint: Color? = nil) -> some View {
    if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
        if let tint {
            Color.clear
                .glassEffect(.regular.tint(tint.opacity(0.18)), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay { LCFrostOverlay(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)) }
        } else {
            Color.clear
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay { LCFrostOverlay(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)) }
        }
    } else {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(.thinMaterial)
    }
}

/// One Form/List row's share of its section's
/// glass block (Jonny 2026-12-13, #58 follow-up).
/// The section is ONE slab: every row paints the
/// same edgeless frosted material, so adjacent
/// rows tile invisibly — no per-row glass edge,
/// no hairline where rows meet. (The previous
/// per-row glassEffect drew a specular edge on
/// every row, and the stacked edges read as
/// bright lines across the section.) The grouped
/// list clips row backgrounds to the section's
/// rounded corners, which gives each block its
/// rounded ends, and the section spacing leaves
/// wallpaper showing between blocks. The frost
/// overlay keeps the light-mode contrast floor
/// the glass version had.
struct LCGlassRowBackground: View {
    var body: some View {
        // Ultra-thin, so a long run of rows (the modules
        // page's single section) still lets the wallpaper
        // read through instead of flattening it into a
        // solid slab; the frost keeps the contrast floor.
        Rectangle()
            .fill(.ultraThinMaterial)
            .overlay { LCFrostOverlay(shape: Rectangle()) }
    }
}

/// Lets the LCHome wallpaper through a Form/List:
/// hides the scroll content's own opaque grouped
/// background on iOS 16+, and below that clears the
/// backing table view's background in UIKit (the
/// pre-16 List/Form are UITableView-backed and have
/// no SwiftUI spelling for this). Pair with
/// .listRowBackground(LCGlassRowBackground()) on
/// each Section so the rows themselves turn glass.
struct LCGlassFormModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        // No hairlines between glass rows (Jonny
        // 2026-12-13, #57: the separators read as
        // bright scratches across the glass slab),
        // and a whisper of scrim behind the whole
        // form so section headers and footers —
        // type straight on the wallpaper — keep
        // their contrast in light mode. The rows'
        // own frost does the rest.
        let base = content
            .listRowSeparator(.hidden)
            .background(colorScheme == .dark
                ? Color.black.opacity(0.10)
                : Color.white.opacity(0.16))
            // The scroll-edge top (2.0.0.49): the first card
            // rests below the title row instead of half under
            // the bar, and scrolling carries it under the
            // gradient rather than into a solid blur wall.
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear.frame(height: ZCScrollEdgeTop.titleRowHeight - 8)
            }
            .zcScrollEdgeTop()
        if #available(iOS 16.0, *) {
            base.scrollContentBackground(.hidden)
        } else {
            base.background(LCScrollBackgroundClearer())
        }
    }
}

/// The scroll-edge top of a presented screen (2.0.0.49):
/// where the navigation bar's solid frosted slab stood —
/// tall, hard-edged, half-covering the first card at rest —
/// a backdrop blur masked by a vertical gradient stands
/// instead, as iOS 27's scroll edge does: full through the
/// status bar and title row, gone 24pt below it, with a
/// whisper of darkening behind the title so it stays
/// readable over bright wallpaper. It takes no touches, so
/// the bar's buttons work through it, and it sits inside
/// the page's content, under the bar itself.
struct ZCScrollEdgeTop: View {
    /// The title row's height below the status bar.
    static let titleRowHeight: CGFloat = 52
    /// How far below the title row the blur takes to fade.
    static let fadeHeight: CGFloat = 24

    var body: some View {
        let top = Self.windowSafeTop
        let height = top + Self.titleRowHeight + Self.fadeHeight
        let solidEnd = (top + Self.titleRowHeight) / height
        ZStack(alignment: .top) {
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: solidEnd),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom)
                }
            // The title's legibility: darkening that lives
            // only behind the title row and is gone with it.
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.16), location: 0),
                    .init(color: .clear, location: solidEnd),
                ],
                startPoint: .top, endPoint: .bottom)
        }
        .frame(height: height)
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static var windowSafeTop: CGFloat {
        UIApplication.shared.connectedScenes
            .lazy
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first?.safeAreaInsets.top ?? 54
    }
}

extension View {
    /// Puts the scroll-edge gradient over a page's top.
    func zcScrollEdgeTop() -> some View {
        overlay(alignment: .top) { ZCScrollEdgeTop() }
    }
}

extension View {
    func lcGlassForm() -> some View {
        modifier(LCGlassFormModifier())
    }
}

/// iOS 15 stand-in for scrollContentBackground:
/// finds the window's table/collection views and
/// clears their backgrounds so the wallpaper
/// behind the page shows through. Runs on window
/// attach and a few retries after, because the
/// table view is created as the List mounts.
/// Clearing every table in the window is safe
/// here: the only lists in the app are these
/// settings-style pages (sheets keep their own
/// opaque sheet background behind the cleared
/// table, so they look unchanged).
struct LCScrollBackgroundClearer: UIViewRepresentable {
    func makeUIView(context: Context) -> LCScrollBackgroundClearerView {
        let view = LCScrollBackgroundClearerView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: LCScrollBackgroundClearerView, context: Context) {
        uiView.scheduleClear()
    }
}

final class LCScrollBackgroundClearerView: UIView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        scheduleClear()
    }

    func scheduleClear() {
        for delay in [0.0, 0.15, 0.4, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.clearBackgrounds()
            }
        }
    }

    private func clearBackgrounds() {
        guard let window else { return }
        Self.clear(in: window)
    }

    private static func clear(in view: UIView) {
        if let tableView = view as? UITableView {
            tableView.backgroundColor = .clear
            tableView.backgroundView = nil
        } else if let collectionView = view as? UICollectionView {
            collectionView.backgroundColor = .clear
            collectionView.backgroundView = nil
        }
        for subview in view.subviews {
            clear(in: subview)
        }
    }
}

// MARK: - Search bar glass

/// Puts Liquid Glass behind the system search
/// field (Jonny 2026-12-13: over the wallpaper the
/// .searchable field rendered as a grey-blue slab).
///
/// The .searchable bar itself stays — its drawer
/// geometry, cancel button and keyboard behaviour
/// took four attempts to settle (see
/// LCSegmentShell) and a hand-drawn bar would have
/// to re-win all of that. Instead the field's own
/// fill is cleared and a glass effect view is
/// pinned behind the field inside the search bar,
/// tracking its frame through the cancel-button
/// animation by constraints. The effect view is a
/// sibling BELOW the field, never a subview of it:
/// a subview would sit over the field's drawn text
/// and blur it.
///
/// The styler is a zero-size background view on
/// the page: on window attach, on every SwiftUI
/// update, and on a short retry ladder (the
/// drawer bar is created as the page mounts), it
/// walks the window for UISearchBars and styles
/// any it finds. Styling is idempotent — an
/// already-styled bar is recognised by the glass
/// view's tag and left alone.
struct LCSearchBarGlassStyler: UIViewRepresentable {
    func makeUIView(context: Context) -> LCSearchBarGlassStylerView {
        let view = LCSearchBarGlassStylerView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: LCSearchBarGlassStylerView, context: Context) {
        uiView.scheduleStyle()
    }
}

final class LCSearchBarGlassStylerView: UIView {
    private var lastSchedule = Date.distantPast

    override func didMoveToWindow() {
        super.didMoveToWindow()
        scheduleStyle()
    }

    func scheduleStyle() {
        // updateUIView fires on every SwiftUI pass;
        // the ladder only needs re-arming a few
        // times a second at most.
        guard Date().timeIntervalSince(lastSchedule) > 0.3 else { return }
        lastSchedule = Date()
        for delay in [0.0, 0.15, 0.4, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.styleSearchBars()
            }
        }
    }

    private func styleSearchBars() {
        guard let window else { return }
        var searchBars: [UISearchBar] = []
        Self.collectSearchBars(in: window, into: &searchBars)
        for searchBar in searchBars {
            Self.style(searchBar)
        }
    }

    private static func collectSearchBars(in view: UIView, into searchBars: inout [UISearchBar]) {
        if let searchBar = view as? UISearchBar {
            searchBars.append(searchBar)
        }
        for subview in view.subviews {
            collectSearchBars(in: subview, into: &searchBars)
        }
    }

    private static let glassTag = 774411

    private static func style(_ searchBar: UISearchBar) {
        let field = searchBar.searchTextField
        field.backgroundColor = .clear
        // No bar backdrop of its own: the navigation
        // bar's glass (or the wallpaper) is the
        // backdrop, the field's glass is the surface.
        searchBar.backgroundImage = UIImage()
        // The field lives in a container view inside
        // the bar, so the glass goes into that same
        // container, directly below the field.
        guard let container = field.superview else { return }
        if container.subviews.contains(where: { $0.tag == glassTag }) {
            return
        }
        let glass = LCSearchFieldGlassView()
        glass.tag = glassTag
        glass.isUserInteractionEnabled = false
        glass.translatesAutoresizingMaskIntoConstraints = false
        container.insertSubview(glass, belowSubview: field)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            glass.topAnchor.constraint(equalTo: field.topAnchor),
            glass.bottomAnchor.constraint(equalTo: field.bottomAnchor),
        ])
    }
}

/// The glass behind the search field: real Liquid
/// Glass on iOS 26/27, ultra-thin material below.
/// Corner radius follows the field's own shape —
/// a capsule on iOS 26 (its search fields are
/// capsules), the classic 10pt field corner
/// before that.
final class LCSearchFieldGlassView: UIVisualEffectView {
    init() {
        let effect: UIVisualEffect
        if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
            effect = UIGlassEffect(style: .regular)
        } else {
            effect = UIBlurEffect(style: .systemUltraThinMaterial)
        }
        super.init(effect: effect)
        clipsToBounds = true
        layer.cornerCurve = .continuous
        // The field's text and placeholder ride on
        // this glass; the frost keeps them readable
        // in light mode (Jonny 2026-12-13, #57).
        lcInstallFrost(in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if #available(iOS 26.0, *) {
            layer.cornerRadius = bounds.height / 2
        } else {
            layer.cornerRadius = 10
        }
    }
}

// MARK: - Glass segmented control

/// The sources page's 软件/更新/下载 bar as glass
/// (Jonny 2026-12-13): the system segmented
/// Picker rendered as a flat grey track over the
/// wallpaper. A glass capsule track with a
/// sliding accent-glass selection pill — same
/// selection semantics as the Picker it replaces
/// (tap to select, counts in the labels), drawn
/// from the same glass helpers as the chips below
/// it so the two rows read as one family.
struct LCGlassSegmentedControl: View {
    struct Option: Identifiable {
        let tag: Int
        let title: String
        var id: Int { tag }
    }

    @Binding var selection: Int
    let options: [Option]

    @Namespace private var pillNamespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = selection == option.tag
                Button {
                    // No animation transaction around the
                    // switch: the segments replace each other
                    // instantly, and an animated transaction
                    // crossfaded the outgoing segment's
                    // content over the incoming one's
                    // (2.0.0.43).
                    selection = option.tag
                } label: {
                    Text(option.title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.85))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background {
                            if isSelected {
                                lcGlassCapsuleBackground(tint: Color.accentColor, tintOpacity: 0.6, fallbackFill: Color.accentColor)
                                    .matchedGeometryEffect(id: "lcGlassSegmentPill", in: pillNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background { lcGlassCapsuleBackground() }
    }
}
// MARK: - Ported fork helpers (Shared.swift / ViewExtensions.swift)

extension UIColor {
    /// This color alpha-composited over the system
    /// background, returned opaque (Ann 2026-12-12):
    /// long-press snapshots of the translucent cards
    /// must keep the card's pale on-screen color —
    /// forcing alpha to 1 made the card the button
    /// capsule's full color and the capsule vanished.
    func lcCompositedOverSystemBackground(traitCollection: UITraitCollection) -> UIColor {
        let foreground = resolvedColor(with: traitCollection)
        let background = UIColor.systemBackground.resolvedColor(with: traitCollection)
        var fr: CGFloat = 0, fg: CGFloat = 0, fb: CGFloat = 0, fa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        guard foreground.getRed(&fr, green: &fg, blue: &fb, alpha: &fa),
              background.getRed(&br, green: &bg, blue: &bb, alpha: &ba) else {
            return foreground.withAlphaComponent(1)
        }
        return UIColor(
            red: fr * fa + br * (1 - fa),
            green: fg * fa + bg * (1 - fa),
            blue: fb * fa + bb * (1 - fa),
            alpha: 1
        )
    }
}

extension Color {
    func readableTextColor() -> Color {
        let color = Color(.systemBackground)
        let percentage = 0.5

        // https://stackoverflow.com/a/78649412
        let components1 = UIColor(self).cgColor.components!
        var bgR: CGFloat = 0, bgG: CGFloat = 0, bgB: CGFloat = 0, bgA: CGFloat = 0
        UIColor(color).getRed(&bgR, green: &bgG, blue: &bgB, alpha: &bgA)
        var red = (1.0 - percentage) * components1[0] + percentage * bgR
        var green = (1.0 - percentage) * components1[1] + percentage * bgG
        var blue = (1.0 - percentage) * components1[2] + percentage * bgB

        let brightness = (0.2126*red + 0.7152*green + 0.0722*blue);
        let brightnessOffset = brightness < 0.5 ? 0.4 : -0.4
        red = min(Double(red) + brightnessOffset, 1.0)
        green = min(Double(green) + brightnessOffset, 1.0)
        blue = min(Double(blue) + brightnessOffset, 1.0)
        return Color(red: red, green: green, blue: blue)
    }
}

struct BasicButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

struct ActivityViewController: UIViewControllerRepresentable {
    var activityItems: [Any]
    var applicationActivities: [UIActivity]? = nil

    func makeUIViewController(context: UIViewControllerRepresentableContext<ActivityViewController>) -> UIActivityViewController {
        return UIActivityViewController(activityItems: activityItems, applicationActivities: applicationActivities)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: UIViewControllerRepresentableContext<ActivityViewController>) {}
}
