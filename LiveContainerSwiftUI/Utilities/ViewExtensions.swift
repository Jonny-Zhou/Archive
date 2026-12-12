//
//  ViewExtensions.swift
//  LiveContainer
//
//  Created by s s on 2026/3/20.
//

import SwiftUI
import UniformTypeIdentifiers
import LocalAuthentication
import SafariServices
import Security
import Combine

struct SafariView: UIViewControllerRepresentable {
    let url: Binding<URL>
    func makeUIViewController(context: UIViewControllerRepresentableContext<Self>) -> SFSafariViewController {
        return SFSafariViewController(url: url.wrappedValue)
    }
    func updateUIViewController(_ uiViewController: SFSafariViewController, context: UIViewControllerRepresentableContext<SafariView>) {
        
    }
}

// https://stackoverflow.com/questions/56726663/how-to-add-a-textfield-to-alert-in-swiftui
extension View {

    public func textFieldAlert(
        isPresented: Binding<Bool>,
        title: String,
        text: Binding<String>,
        placeholder: String = "",
        action: @escaping (String?) -> Void,
        actionCancel: @escaping (String?) -> Void
    ) -> some View {
        self.modifier(TextFieldAlertModifier(isPresented: isPresented, title: title, text: text, placeholder: placeholder, action: action, actionCancel: actionCancel))
    }
    
    public func betterFileImporter(
        isPresented: Binding<Bool>,
        types : [UTType],
        multiple : Bool = false,
        callback: @escaping ([URL]) -> (),
        onDismiss: @escaping () -> Void
    ) -> some View {
        self.modifier(DocModifier(isPresented: isPresented, types: types, multiple: multiple, callback: callback, onDismiss: onDismiss))
    }
    
    func onBackground(_ f: @escaping () -> Void) -> some View {
        self.onReceive(
            NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification),
            perform: { _ in f() }
        )
    }
    
    func onForeground(_ f: @escaping () -> Void) -> some View {
        self.onReceive(
            NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification),
            perform: { _ in f() }
        )
    }
    
    func rainbow() -> some View {
        self.modifier(RainbowAnimation())
    }
    
    func modifier<ModifiedContent: View>(@ViewBuilder body: (_ content: Self) -> ModifiedContent
    ) -> ModifiedContent {
        body(self)
    }
}

public struct DocModifier: ViewModifier {
    @EnvironmentObject var sceneDelegate: SceneDelegate
    @State private var docController: UIDocumentPickerViewController?
    @State private var delegate : UIDocumentPickerDelegate
    
    @Binding var isPresented: Bool

    var callback: ([URL]) -> ()
    private let onDismiss: () -> Void
    private let types : [UTType]
    private let multiple : Bool
    
    init(isPresented : Binding<Bool>, types : [UTType], multiple : Bool, callback: @escaping ([URL]) -> (), onDismiss: @escaping () -> Void) {
        self.callback = callback
        self.onDismiss = onDismiss
        self.types = types
        self.multiple = multiple
        self.delegate = Coordinator(callback: callback, onDismiss: onDismiss)
        self._isPresented = isPresented
    }

    public func body(content: Content) -> some View {
        content.onChange(of: isPresented) { isPresented in
            if isPresented, docController == nil {
                let controller = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
                controller.allowsMultipleSelection = multiple
                controller.delegate = delegate
                self.docController = controller
                sceneDelegate.window?.rootViewController?.present(controller, animated: true)
            } else if !isPresented, let docController = docController {
                docController.dismiss(animated: true)
                self.docController = nil
            }
        }
    }

    private func shutdown() {
        isPresented = false
        docController = nil
    }
    
    class Coordinator: NSObject, UIDocumentPickerDelegate {
        var callback: ([URL]) -> ()
        private let onDismiss: () -> Void
        
        init(callback: @escaping ([URL]) -> Void, onDismiss: @escaping () -> Void) {
            self.callback = callback
            self.onDismiss = onDismiss
        }
        
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            callback(urls)
            onDismiss()
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onDismiss()
        }
    }

}

public struct TextFieldAlertModifier: ViewModifier {
    @EnvironmentObject var sceneDelegate: SceneDelegate
    @State private var alertController: UIAlertController?

    @Binding var isPresented: Bool

    let title: String
    let text: Binding<String>
    let placeholder: String
    let action: (String?) -> Void
    let actionCancel: (String?) -> Void

    public func body(content: Content) -> some View {
        content.onChange(of: isPresented) { isPresented in
            if isPresented, alertController == nil {
                let alertController = makeAlertController()
                self.alertController = alertController
                sceneDelegate.window?.rootViewController?.present(alertController, animated: true)
            } else if !isPresented, let alertController = alertController {
                alertController.dismiss(animated: true)
                self.alertController = nil
            }
        }
    }

    private func makeAlertController() -> UIAlertController {
        let controller = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        controller.addTextField {
            $0.placeholder = self.placeholder
            $0.text = self.text.wrappedValue
            $0.clearButtonMode = .always
        }
        controller.addAction(UIAlertAction(title: "lc.common.cancel".loc, style: .cancel) { _ in
            self.actionCancel(nil)
            shutdown()
        })
        controller.addAction(UIAlertAction(title: "lc.common.ok".loc, style: .default) { _ in
            self.action(controller.textFields?.first?.text)
            shutdown()
        })
        return controller
    }

    private func shutdown() {
        isPresented = false
        alertController = nil
    }

}

// https://kieranb662.github.io/blog/2020/04/15/Rainbow
struct RainbowAnimation: ViewModifier {
    // 1
    @State var isOn: Bool = false
    let hueColors = stride(from: 0, to: 1, by: 0.01).map {
        Color(hue: $0, saturation: 1, brightness: 1)
    }
    // 2
    var duration: Double = 4
    var animation: Animation {
        Animation
            .linear(duration: duration)
            .repeatForever(autoreverses: false)
    }

    func body(content: Content) -> some View {
    // 3
        let gradient = LinearGradient(gradient: Gradient(colors: hueColors+hueColors), startPoint: .leading, endPoint: .trailing)
        return content.overlay(GeometryReader { proxy in
            ZStack {
                gradient
    // 4
                    .frame(width: 2*proxy.size.width)
    // 5
                    .offset(x: self.isOn ? -proxy.size.width : 0)
            }
        })
    // 6
        .onAppear {
            withAnimation(self.animation) {
                self.isOn = true
            }
        }
        .mask(content)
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

private class SizedHostingController<Content: View>: UIHostingController<Content> {
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        let size = sizeThatFits(in: UIView.layoutFittingCompressedSize)
        if preferredContentSize != size {
            preferredContentSize = size
        }
    }
}

struct IconImageView: View {
    var icon: UIImage
    
    var body: some View {
        GeometryReader { g in
            Image(uiImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: g.size.width*0.2667))
        }
    }
}


extension UIViewController {
    func presentConfirmation(
        title: String,
        message: String,
        confirmTitle: String,
        cancelTitle: String
    ) async -> Bool? {
        guard viewIfLoaded?.window != nil, presentedViewController == nil else {
            return nil
        }

        return await withUnsafeContinuation { continuation in
            let finishConfirmation =  { (result: Bool?, alert: UIAlertController?) in
                alert?.dismiss(animated: true) {
                    continuation.resume(returning: result)
                }
            }
            
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: confirmTitle, style: .destructive) { [weak alert] _ in
                finishConfirmation(true, alert)
            })
            alert.addAction(UIAlertAction(title: cancelTitle, style: .cancel) { [weak alert] _ in
                finishConfirmation(false, alert)
            })
            present(alert, animated: true)
        }
    }

    func showError(_ message: String) {
        guard viewIfLoaded?.window != nil else {
            return
        }

        let presentError = { [weak self] in
            guard let self else {
                return
            }
            let alert = UIAlertController(title: "lc.common.error".loc, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "lc.common.ok".loc, style: .default))
            alert.addAction(UIAlertAction(title: "lc.common.copy".loc, style: .default) { _ in
                UIPasteboard.general.string = message
            })
            self.present(alert, animated: true)
        }

        if let presentedViewController {
            presentedViewController.dismiss(animated: true, completion: presentError)
        } else {
            presentError()
        }
    }
}

// MARK: - Liquid Glass surfaces (Jonny 2026-12-13)
//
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

/// Navigation titles sit straight on the wallpaper
/// (the bar itself is transparent over it), so the
/// large titles take the same halo as grid type:
/// a dynamic shadow in the title attributes —
/// white in light mode, black in dark. Installed
/// once at launch; the bar's own glass (iOS 26
/// scroll-edge) is untouched.
func lcInstallNavigationTitleShadow() {
    let shadow = NSShadow()
    shadow.shadowColor = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.black.withAlphaComponent(0.55)
            : UIColor.white.withAlphaComponent(0.65)
    }
    shadow.shadowBlurRadius = 4
    shadow.shadowOffset = CGSize(width: 0, height: 0.5)
    let appearance = UINavigationBarAppearance()
    // Transparent, as the bar already reads over
    // the wallpaper; only the title halo is new.
    appearance.configureWithTransparentBackground()
    appearance.largeTitleTextAttributes = [.shadow: shadow]
    appearance.titleTextAttributes = [.shadow: shadow]
    UINavigationBar.appearance().standardAppearance = appearance
    UINavigationBar.appearance().scrollEdgeAppearance = appearance
    UINavigationBar.appearance().compactAppearance = appearance
    UINavigationBar.appearance().compactScrollEdgeAppearance = appearance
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
        Rectangle()
            .fill(.thinMaterial)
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
        if #available(iOS 16.0, *) {
            base.scrollContentBackground(.hidden)
        } else {
            base.background(LCScrollBackgroundClearer())
        }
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
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        selection = option.tag
                    }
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
