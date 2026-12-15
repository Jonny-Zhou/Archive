//
//  HomeZoomPresentedView.swift
//  LiveContainerSwiftUI
//

import SwiftUI
import UIKit

/// The one open/close zoom every screen and app in zContainer
/// shares (2.0.0.45), modeled on MimicStore's iOS-style zoom,
/// which Jonny picked as the reference: the card's frame — not a
/// scale — interpolates from the tapped icon's frame to the full
/// screen, its corner radius interpolating from the icon's to the
/// display's, the content laid out at its final size inside and
/// revealed by the growing card as it fades in, the icon itself
/// morphing toward the middle and fading out. Closing plays the
/// same numbers backward, back into the icon it came from: from
/// where it came, back to where it came. The frame leads the
/// spring (an exponent curve), so the edges arrive early and
/// never crawl the last points; a settle snap then pins the card
/// exactly to the screen. The Home Screen behind only dims, by
/// the same progress — it never scales (2.0.0.44). Guest apps
/// open through HomeLaunchZoomView and multitask windows through
/// their dock flyer, both on these same parameters.
enum HomeZoomAnimation {
    static let openSpring = Animation.spring(response: 0.42, dampingFraction: 0.86)
    static let closeSpring = Animation.spring(response: 0.40, dampingFraction: 0.88)
    /// When the settle snap pins the card to the screen; the
    /// backstop snap follows this much later if the first missed.
    static let settleDelay: TimeInterval = 0.30
    static let settleBackstopDelay: TimeInterval = 0.45
    /// How far the settled card's painting extends past the
    /// screen's edges, so a missed snap's last points of
    /// residual never show the dimmed desktop through; the
    /// physical screen corners clip the excess away.
    static let settlePaintExpansion: CGFloat = 3
    /// The icon morphs to this size at the middle of the screen,
    /// a little above center, as it fades out.
    static let windowIconSize: CGFloat = 88
    static let settingsIconSize: CGFloat = 120
    static let iconCenterYOffset: CGFloat = -45
    /// The content fades in over this stretch of the progress.
    static let contentFadeStart: CGFloat = 0.35
    static let contentFadeEnd: CGFloat = 0.70
    /// The morphing icon fades out over this stretch.
    static let iconFadeStart: CGFloat = 0.40
    static let iconFadeEnd: CGFloat = 0.75
    /// The frame's lead over the spring: q = 1-(1-p)^6, so at
    /// p=0.5 the frame is within 0.6pt of full screen and the
    /// edges never linger.
    static let frameProgressExponent: CGFloat = 6.0

    static func frameProgress(_ p: CGFloat) -> CGFloat {
        let clamped = min(max(p, 0), 1)
        if clamped >= 0.999 { return 1 }
        return 1 - pow(1 - clamped, frameProgressExponent)
    }

    static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    static func lerpRect(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: lerp(a.minX, b.minX, t), y: lerp(a.minY, b.minY, t),
               width: lerp(a.width, b.width, t), height: lerp(a.height, b.height, t))
    }

    static func fade(_ p: CGFloat, from: CGFloat, to: CGFloat) -> Double {
        Double(min(max((p - from) / (to - from), 0), 1))
    }
}

/// A screen over the Home Screen, zooming out of its icon and back
/// into it on the shared zoom above: the card grows from the
/// icon's frame to fill the screen with the screen's content
/// revealed inside it, and a swipe in from the left edge pulls
/// it back toward the icon, letting go past a point to close it
/// (the edge swipe is zContainer's own, where it can't be
/// mistaken for scrolling a long page — 2.0.0.42). The cover
/// presenting this view doesn't animate and its background is
/// clear, so the Home Screen shows around the growing card the
/// whole way — no frame of window background, white in Light
/// Mode and black in Dark, ever shows, which the system's zoom
/// transition left. With Reduce Motion the screen simply fades
/// in place instead.
struct HomeZoomPresentedView: View {
    /// Which screen to show.
    let screen: HomePresentedScreen

    @Environment(HomeScreenModel.self) private var model
    @Environment(\.prefersDarkAppIcons) private var darkModeIcon
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How far the zoom has come, from 0 at the icon to 1 full screen.
    @State private var progress: CGFloat = 0
    /// The settle snap has pinned the card to the screen.
    @State private var settled = false
    /// The progress when an edge swipe began, or nil while none runs.
    @State private var dragStartProgress: CGFloat?
    @State private var settleSnapWork: DispatchWorkItem?
    @State private var settleBackstopWork: DispatchWorkItem?

    var body: some View {
        GeometryReader { geo in
            let target = CGRect(origin: .zero, size: geo.size)
            let source = sourceFrame(in: geo.size)
            let p = clampedProgress
            let q = reduceMotion ? 1 : HomeZoomAnimation.frameProgress(p)
            let frame = settled || reduceMotion ? target : HomeZoomAnimation.lerpRect(source, target, q)
            let radius = settled || reduceMotion
                ? displayRadius
                : HomeZoomAnimation.lerp(iconRadius(source), displayRadius, q)
            // Settled, the card paints a little past the screen's
            // edges so no residual ever shows; the screen's own
            // corners clip the excess.
            let paintFrame = settled
                ? frame.insetBy(dx: -HomeZoomAnimation.settlePaintExpansion,
                                dy: -HomeZoomAnimation.settlePaintExpansion)
                : frame
            // The content stands at its final size and place; the
            // card reveals it. Its offset keeps it aligned with
            // the screen while the card is still growing.
            let contentOffset = CGSize(width: target.midX - paintFrame.midX,
                                       height: target.midY - paintFrame.midY)

            ZStack {
                ZStack {
                    // The card's opaque floor: the screen's own
                    // wallpaper background at its final size,
                    // never fading, so the growing card is
                    // opaque in every frame and the Home
                    // Screen's icons never ghost through it
                    // (2.0.0.43).
                    PresentedWallpaperBackground()
                        .frame(width: target.width, height: target.height)
                        .offset(contentOffset)
                        .allowsHitTesting(false)

                    HomePresentedScreenView(screen: screen)
                        .frame(width: target.width, height: target.height)
                        .offset(contentOffset)
                        .opacity(contentOpacity)
                        .allowsHitTesting(p > 0.85)
                }
                .frame(width: paintFrame.width, height: paintFrame.height)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .position(x: paintFrame.midX, y: paintFrame.midY)

                if !reduceMotion && iconOpacity > 0 {
                    artwork(side: iconSize(source, q: q), radius: iconMorphRadius(source, q: q))
                        .position(x: iconCenter(source, target: target, q: q).x,
                                  y: iconCenter(source, target: target, q: q).y)
                        .opacity(iconOpacity)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .background {
            HomeZoomEdgeDismissPan(
                onChanged: { translationX in dragChanged(translationX) },
                onEnded: { translationX, velocityX, cancelled in
                    dragEnded(translationX, velocityX, cancelled: cancelled)
                }
            )
        }
        .onAppear {
            animateIn()
            // The floating Home button floats over built-in screens
            // too while its setting is on: wire its actions to this
            // model and mark a built-in as presented, now that the
            // cover is in the window and the button can come above it.
            let homeModel = model
            MultitaskDockManager.shared.wireFloatingHomeButton(
                home: { [weak homeModel] in homeModel?.goHome() },
                switcher: { [weak homeModel] in homeModel?.openTaskSwitcher() ?? false }
            )
            MultitaskDockManager.shared.setBuiltInScreenPresented(true)
        }
        .onChange(of: model.isDismissingPresentedScreen) { _, dismissing in
            if dismissing {
                animateOut()
            }
        }
        .onDisappear {
            settleSnapWork?.cancel()
            settleBackstopWork?.cancel()
        }
    }

    // MARK: - The zoom's shape

    /// The icon's frame the zoom comes from, or a square in the
    /// screen's middle when the icon isn't showing.
    private func sourceFrame(in size: CGSize) -> CGRect {
        let frame = model.presentedSourceFrame
        guard frame.width > 0, frame.height > 0 else {
            let side = model.metrics?.iconSize ?? 60
            return CGRect(x: size.width / 2 - side / 2, y: size.height / 2 - side / 2,
                          width: side, height: side)
        }
        return frame
    }

    /// The progress the geometry reads, held inside 0...1: a
    /// spring's overshoot past either end must not stretch the
    /// card past full screen or shrink it inside the icon.
    private var clampedProgress: CGFloat {
        min(max(progress, 0), 1)
    }

    private var displayRadius: CGFloat {
        model.metrics?.displayCornerRadius ?? 0
    }

    private func iconRadius(_ source: CGRect) -> CGFloat {
        model.metrics?.iconCornerRadius ?? source.width * HomeDesign.iconCornerFraction
    }

    /// The screen's content fades in as the card arrives, over
    /// the card's opaque floor. With Reduce Motion the fade is
    /// the whole transition, spread over all of it — over the
    /// same floor, so the Home Screen never shows through the
    /// card itself.
    private var contentOpacity: Double {
        if reduceMotion {
            return Double(clampedProgress)
        }
        return HomeZoomAnimation.fade(clampedProgress,
                                      from: HomeZoomAnimation.contentFadeStart,
                                      to: HomeZoomAnimation.contentFadeEnd)
    }

    /// The morphing icon fades out as the content arrives;
    /// closing plays the same numbers backward, so the icon
    /// returns only as the card shrinks back toward it.
    private var iconOpacity: Double {
        1 - HomeZoomAnimation.fade(clampedProgress,
                                   from: HomeZoomAnimation.iconFadeStart,
                                   to: HomeZoomAnimation.iconFadeEnd)
    }

    private var isSettings: Bool {
        if case .settings = screen { return true }
        return false
    }

    /// Where the morphing icon ends: the middle of the screen, a
    /// little above center (Settings' icon sits centered).
    private func iconFinalCenter(_ target: CGRect) -> CGPoint {
        CGPoint(x: target.midX,
                y: isSettings ? target.midY : target.midY + HomeZoomAnimation.iconCenterYOffset)
    }

    private func iconCenter(_ source: CGRect, target: CGRect, q: CGFloat) -> CGPoint {
        let end = iconFinalCenter(target)
        return CGPoint(x: HomeZoomAnimation.lerp(source.midX, end.x, q),
                       y: HomeZoomAnimation.lerp(source.midY, end.y, q))
    }

    private func iconSize(_ source: CGRect, q: CGFloat) -> CGFloat {
        let end = isSettings ? HomeZoomAnimation.settingsIconSize : HomeZoomAnimation.windowIconSize
        return HomeZoomAnimation.lerp(source.width, end, q)
    }

    private func iconMorphRadius(_ source: CGRect, q: CGFloat) -> CGFloat {
        iconSize(source, q: q) * HomeDesign.iconCornerFraction
    }

    /// The icon's artwork, morphing toward the middle of the
    /// screen as the card grows.
    @ViewBuilder
    private func artwork(side: CGFloat, radius: CGFloat) -> some View {
        switch screen {
        case .settings:
            HomeSettingsArtwork(size: side, cornerRadius: radius)
        case .sources:
            HomeSourcesArtwork(size: side, cornerRadius: radius)
        case .appSettings(let app):
            HomeAppIconImage(app: app, isDark: darkModeIcon)
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }

    // MARK: - Playing the zoom

    private func animateIn() {
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.2)) {
                progress = 1
                model.presentedZoomProgress = 1
            }
            settled = true
        } else {
            withAnimation(HomeZoomAnimation.openSpring) {
                progress = 1
                model.presentedZoomProgress = 1
            }
            scheduleSettleSnap()
        }
    }

    private func animateOut() {
        settleSnapWork?.cancel()
        settleBackstopWork?.cancel()
        settled = false
        let finish = { model.finishDismissingPresentedScreen() }
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.18), completionCriteria: .logicallyComplete) {
                progress = 0
                model.presentedZoomProgress = 0
            } completion: {
                finish()
            }
        } else {
            withAnimation(HomeZoomAnimation.closeSpring, completionCriteria: .logicallyComplete) {
                progress = 0
                model.presentedZoomProgress = 0
            } completion: {
                finish()
            }
        }
    }

    /// Pins the card exactly to the screen once the spring has
    /// nearly arrived: the frame jumps the last fraction of a
    /// point, invisibly, and the spring's long tail can never
    /// leave an edge short. A backstop snap follows in case the
    /// first was overtaken by an interruption.
    private func scheduleSettleSnap() {
        settleSnapWork?.cancel()
        settleBackstopWork?.cancel()
        let snap = DispatchWorkItem {
            guard !model.isDismissingPresentedScreen, dragStartProgress == nil else { return }
            withTransaction(.noAnimation) {
                progress = 1
                model.presentedZoomProgress = 1
                settled = true
            }
        }
        settleSnapWork = snap
        DispatchQueue.main.asyncAfter(deadline: .now() + HomeZoomAnimation.settleDelay, execute: snap)
        let backstop = DispatchWorkItem {
            guard !model.isDismissingPresentedScreen, dragStartProgress == nil, progress > 0.9 else { return }
            withTransaction(.noAnimation) {
                progress = 1
                model.presentedZoomProgress = 1
                settled = true
            }
        }
        settleBackstopWork = backstop
        DispatchQueue.main.asyncAfter(
            deadline: .now() + HomeZoomAnimation.settleDelay + HomeZoomAnimation.settleBackstopDelay,
            execute: backstop
        )
    }

    // MARK: - Swiping it closed from the left edge

    private func dragChanged(_ translationX: CGFloat) {
        let start = dragStartProgress ?? progress
        if dragStartProgress == nil {
            settleSnapWork?.cancel()
            settleBackstopWork?.cancel()
            settled = false
        }
        dragStartProgress = start
        let width = model.metrics?.size.width ?? 400
        // Dragging right shrinks the screen back toward its icon;
        // dragging left of where the swipe began does nothing.
        let dragged = min(max(start - translationX / (width * 0.7), 0), start)
        withTransaction(.noAnimation) {
            progress = dragged
            model.presentedZoomProgress = dragged
        }
    }

    private func dragEnded(_ translationX: CGFloat, _ velocityX: CGFloat, cancelled: Bool) {
        dragStartProgress = nil
        if !cancelled, progress < 0.55 || velocityX > 700 {
            model.dismissPresentedScreen()
        } else {
            withAnimation(HomeZoomAnimation.openSpring) {
                progress = 1
                model.presentedZoomProgress = 1
            }
            scheduleSettleSnap()
        }
    }
}

/// The swipe in from the left edge that closes a zoomed screen, as a
/// pan over the whole screen: it begins only on a rightward,
/// sideways-dominant drag that starts within a finger's width of
/// the left edge, and only while no page is pushed over the
/// screen's root — deeper in, the same swipe is the navigation
/// back gesture and keeps its job. While it runs the screen's
/// scroll views rest, so the swipe moves the screen and not its
/// content, and a long page's vertical scrolling can never be
/// mistaken for it.
private struct HomeZoomEdgeDismissPan: UIViewRepresentable {
    var onChanged: (CGFloat) -> Void
    var onEnded: (CGFloat, CGFloat, Bool) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.onChanged = onChanged
        context.coordinator.onEnded = onEnded
        DispatchQueue.main.async {
            context.coordinator.attach(to: view)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onChanged: (CGFloat) -> Void = { _ in }
        var onEnded: (CGFloat, CGFloat, Bool) -> Void = { _, _, _ in }
        private var pan: UIPanGestureRecognizer?
        private var restedScrollPans: [UIPanGestureRecognizer] = []

        /// How close to the left edge a swipe must start, in points,
        /// to count as an edge swipe.
        private static let edgeWidth: CGFloat = 24

        /// Puts the pan on the presented screen's root view, where
        /// touches anywhere on the screen reach it.
        func attach(to view: UIView) {
            guard pan == nil, view.window != nil else {
                return
            }
            var top = view
            while let superview = top.superview, !(superview is UIWindow) {
                top = superview
            }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            top.addGestureRecognizer(pan)
            self.pan = pan
        }

        @objc private func handle(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else {
                return
            }
            switch pan.state {
            case .began:
                restScrollViews(in: view)
            case .changed:
                onChanged(pan.translation(in: view).x)
            case .ended:
                onEnded(pan.translation(in: view).x, pan.velocity(in: view).x, false)
                wakeScrollViews()
            case .cancelled, .failed:
                onEnded(0, 0, true)
                wakeScrollViews()
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else {
                return false
            }
            let velocity = pan.velocity(in: view)
            guard velocity.x > 0, abs(velocity.x) > abs(velocity.y) * 1.2 else {
                return false
            }
            // Where the finger landed, not where it has reached by
            // the time the pan is asked: the edge is judged at the
            // touch's start.
            let translation = pan.translation(in: view)
            let location = pan.location(in: view)
            let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            guard start.x <= Self.edgeWidth else {
                return false
            }
            // A page pushed over the root keeps the edge swipe for
            // going back; only at the root does it close the screen.
            return !hasPushedPage(at: start, in: view)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        /// Whether a navigation page is pushed over its root under
        /// the touch: the responder chain from the touched view
        /// passes through its view controllers, navigation ones
        /// included.
        private func hasPushedPage(at point: CGPoint, in view: UIView) -> Bool {
            var responder: UIResponder? = view.hitTest(point, with: nil)
            while let current = responder {
                if let navigation = current as? UINavigationController,
                   navigation.viewControllers.count > 1 {
                    return true
                }
                responder = current.next
            }
            return false
        }

        /// Rests every scroll view's pan while the swipe runs, so the
        /// screen moves and its content doesn't slide with it.
        private func restScrollViews(in view: UIView) {
            restedScrollPans = []
            collectScrollViews(in: view) { scrollView in
                if scrollView.panGestureRecognizer.isEnabled {
                    scrollView.panGestureRecognizer.isEnabled = false
                    restedScrollPans.append(scrollView.panGestureRecognizer)
                }
            }
        }

        private func wakeScrollViews() {
            for pan in restedScrollPans {
                pan.isEnabled = true
            }
            restedScrollPans = []
        }

        private func collectScrollViews(in view: UIView, _ visit: (UIScrollView) -> Void) {
            if let scrollView = view as? UIScrollView {
                visit(scrollView)
            }
            for subview in view.subviews {
                collectScrollViews(in: subview, visit)
            }
        }
    }
}
