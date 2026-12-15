//
//  HomeZoomPresentedView.swift
//  LiveContainerSwiftUI
//

import SwiftUI
import UIKit

/// A screen over the Home Screen, zooming out of its icon and back
/// into it the way iOS opens an app: the screen grows from the icon's
/// frame to fill the screen while its icon's artwork crossfades into
/// it, the Home Screen receding a little behind it (HomeScreenView
/// scales it by the same progress), and a swipe in from the left edge
/// pulls it back toward the icon, letting go past a point to close
/// it. The cover presenting this view doesn't animate and its
/// background is clear, so the Home Screen shows around the growing
/// screen the whole way — no frame of window background, white in
/// Light Mode and black in Dark, ever shows, which the system's zoom
/// transition left. With Reduce Motion the screen simply fades in
/// place instead. (2.0.0.40 replaced the icon growth with a slight
/// scale-and-fade; Jonny asked for the icon zoom back in 2.0.0.42,
/// and for the close swipe to move to the left edge, where it can't
/// be mistaken for scrolling a long page.)
struct HomeZoomPresentedView: View {
    /// Which screen to show.
    let screen: HomePresentedScreen

    @Environment(HomeScreenModel.self) private var model
    @Environment(\.prefersDarkAppIcons) private var darkModeIcon
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How far the zoom has come, from 0 at the icon to 1 full screen.
    @State private var progress: CGFloat = 0
    /// The progress when an edge swipe began, or nil while none runs.
    @State private var dragStartProgress: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let frame = sourceFrame(in: size)
            let scale = zoomScale(frame: frame, size: size)
            let offset = zoomOffset(frame: frame, size: size)
            let radius = zoomRadius(frame: frame, scale: scale)

            ZStack {
                // The shape's opaque floor: the screen's own
                // wallpaper background, at the same place and
                // scale as the screen, never fading. The content
                // fades in over it, so the growing shape is
                // opaque in every frame and the Home Screen's
                // icons never ghost through it (2.0.0.43; the
                // content's own fade used to take the wallpaper
                // with it, and the square artwork only covered
                // the shape's middle band).
                PresentedWallpaperBackground()
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: radius / max(scale, 0.01), style: .continuous))
                    .scaleEffect(scale, anchor: .center)
                    .offset(offset)
                    .allowsHitTesting(false)

                HomePresentedScreenView(screen: screen)
                    .opacity(contentOpacity)
                    .clipShape(RoundedRectangle(cornerRadius: radius / max(scale, 0.01), style: .continuous))
                    .scaleEffect(scale, anchor: .center)
                    .offset(offset)

                if artworkOpacity > 0 {
                    artwork(side: size.width * scale, radius: radius)
                        .position(x: size.width / 2 + offset.width, y: size.height / 2 + offset.height)
                        .opacity(artworkOpacity)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height)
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
    /// shape past full screen or shrink it inside the icon.
    private var clampedProgress: CGFloat {
        min(max(progress, 0), 1)
    }

    /// The screen's scale at the zoom's progress: the icon's width
    /// over the screen's at the start, full size at the end. With
    /// Reduce Motion it stays full size and only the fade plays.
    private func zoomScale(frame: CGRect, size: CGSize) -> CGFloat {
        guard !reduceMotion else {
            return 1
        }
        let start = frame.width / max(size.width, 1)
        return start + (1 - start) * clampedProgress
    }

    /// The screen's offset from the middle at the zoom's progress: at
    /// the icon's center at the start, centered at the end.
    private func zoomOffset(frame: CGRect, size: CGSize) -> CGSize {
        guard !reduceMotion else {
            return .zero
        }
        return CGSize(width: (frame.midX - size.width / 2) * (1 - clampedProgress),
                      height: (frame.midY - size.height / 2) * (1 - clampedProgress))
    }

    /// The screen's corner radius on screen: the icon's at the start,
    /// the display's own once it fills the screen, so the card's
    /// corners coincide with the screen's and never read as a
    /// square cut across them (2.0.0.44; it used to run to 0).
    private func zoomRadius(frame: CGRect, scale: CGFloat) -> CGFloat {
        let screenRadius = model.metrics?.displayCornerRadius ?? 0
        guard !reduceMotion else {
            return screenRadius
        }
        let iconRadius = model.metrics?.iconCornerRadius ?? frame.width * HomeDesign.iconCornerFraction
        return iconRadius + (screenRadius - iconRadius) * clampedProgress
    }

    /// The screen's own content fades in as it grows, over the
    /// shape's opaque wallpaper floor: fully there a third of the
    /// way in. With Reduce Motion the fade is the whole
    /// transition, spread over all of it — over the same floor,
    /// so the Home Screen never shows through the shape itself.
    private var contentOpacity: Double {
        if reduceMotion {
            return Double(clampedProgress)
        }
        return Double(min(max((clampedProgress - 0.05) / 0.25, 0), 1))
    }

    /// The icon's artwork fades out early, while the shape is
    /// still near the icon's size: gone by a third of the way.
    /// Closing plays the same numbers backward, so the artwork
    /// only returns once the shape has shrunk back near the
    /// icon and slips into it — never as a large picture
    /// hanging mid-screen (2.0.0.43).
    private var artworkOpacity: Double {
        guard !reduceMotion else {
            return 0
        }
        return Double(1 - min(max((clampedProgress - 0.10) / 0.20, 0), 1))
    }

    /// The icon's artwork, growing with the screen until it fades.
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
        } else {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.92)) {
                progress = 1
                model.presentedZoomProgress = 1
            }
        }
    }

    private func animateOut() {
        let finish = { model.finishDismissingPresentedScreen() }
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.18), completionCriteria: .logicallyComplete) {
                progress = 0
                model.presentedZoomProgress = 0
            } completion: {
                finish()
            }
        } else {
            // Critically damped going back: no overshoot past the
            // icon, so the shape settles into it instead of
            // bouncing around it.
            withAnimation(.spring(response: 0.42, dampingFraction: 1.0), completionCriteria: .logicallyComplete) {
                progress = 0
                model.presentedZoomProgress = 0
            } completion: {
                finish()
            }
        }
    }

    // MARK: - Swiping it closed from the left edge

    private func dragChanged(_ translationX: CGFloat) {
        let start = dragStartProgress ?? progress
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
            withAnimation(.spring(response: 0.42, dampingFraction: 0.92)) {
                progress = 1
                model.presentedZoomProgress = 1
            }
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
