//
//  HomeZoomPresentedView.swift
//  LiveContainerSwiftUI
//

import SwiftUI
import UIKit

/// A screen over the Home Screen, zooming out of its icon and back
/// into it: the screen grows from the icon's frame to fill the screen
/// while its icon's artwork crossfades into it, and dragging it down
/// pulls it back toward the icon, letting go past a point to close
/// it. The Home Screen itself never shrinks — it only dims — so no
/// frame of window background ever shows around it, which the
/// system's zoom transition left white in Light Mode and black in
/// Dark. The cover presenting this view doesn't animate; the zoom
/// here is the whole transition.
struct HomeZoomPresentedView: View {
    /// Which screen to show.
    let screen: HomePresentedScreen

    @Environment(HomeScreenModel.self) private var model
    @Environment(\.prefersDarkAppIcons) private var darkModeIcon
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How far the zoom has come, from 0 at the icon to 1 full screen.
    @State private var progress: CGFloat = 0
    /// The progress when a drag down began, or nil while no drag runs.
    @State private var dragStartProgress: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let frame = sourceFrame(in: size)
            let scale = zoomScale(frame: frame, size: size)
            let offset = zoomOffset(frame: frame, size: size)
            let radius = zoomRadius(frame: frame, scale: scale)

            ZStack {
                HomePresentedScreenView(screen: screen)
                    .opacity(contentOpacity)
                    .clipShape(RoundedRectangle(cornerRadius: radius / max(scale, 0.01), style: .continuous))
                    .scaleEffect(scale, anchor: .center)
                    .offset(offset)

                artwork(side: size.width * scale, radius: radius)
                    .position(x: size.width / 2 + offset.width, y: size.height / 2 + offset.height)
                    .opacity(artworkOpacity)
                    .allowsHitTesting(false)
            }
            .frame(width: size.width, height: size.height)
        }
        .ignoresSafeArea()
        .background {
            HomeZoomDismissPan(
                onChanged: { translationY in dragChanged(translationY) },
                onEnded: { translationY, velocityY in dragEnded(translationY, velocityY) }
            )
        }
        .onAppear {
            animateIn()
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

    /// The screen's scale at the zoom's progress: the icon's width
    /// over the screen's at the start, full size at the end.
    private func zoomScale(frame: CGRect, size: CGSize) -> CGFloat {
        let start = frame.width / max(size.width, 1)
        return start + (1 - start) * progress
    }

    /// The screen's offset from the middle at the zoom's progress: at
    /// the icon's center at the start, centered at the end.
    private func zoomOffset(frame: CGRect, size: CGSize) -> CGSize {
        CGSize(width: (frame.midX - size.width / 2) * (1 - progress),
               height: (frame.midY - size.height / 2) * (1 - progress))
    }

    /// The screen's corner radius on screen: the icon's at the start,
    /// square once it fills the screen.
    private func zoomRadius(frame: CGRect, scale: CGFloat) -> CGFloat {
        let iconRadius = model.metrics?.iconCornerRadius ?? frame.width * HomeDesign.iconCornerFraction
        return iconRadius * (1 - progress)
    }

    /// The screen's own content fades in as it grows, over its icon.
    private var contentOpacity: Double {
        Double(min(max((progress - 0.10) / 0.45, 0), 1))
    }

    /// The icon's artwork fades out as the screen grows out of it.
    private var artworkOpacity: Double {
        Double(1 - min(max(progress / 0.45, 0), 1))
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
            withAnimation(.spring(response: 0.36, dampingFraction: 0.94), completionCriteria: .logicallyComplete) {
                progress = 0
                model.presentedZoomProgress = 0
            } completion: {
                finish()
            }
        }
    }

    // MARK: - Dragging it closed

    private func dragChanged(_ translationY: CGFloat) {
        let start = dragStartProgress ?? progress
        dragStartProgress = start
        let height = model.metrics?.size.height ?? 800
        let dragged = min(max(start - translationY / (height * 0.85), 0), 1)
        withTransaction(.noAnimation) {
            progress = dragged
            model.presentedZoomProgress = dragged
        }
    }

    private func dragEnded(_ translationY: CGFloat, _ velocityY: CGFloat) {
        dragStartProgress = nil
        if translationY > 110 || velocityY > 700 {
            model.dismissPresentedScreen()
        } else {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.9)) {
                progress = 1
                model.presentedZoomProgress = 1
            }
        }
    }
}

/// The drag down that closes a zoomed screen, as a pan over the whole
/// screen: it begins only on a downward drag that no scroll view
/// under the finger wants (one scrolled down keeps its scroll), and
/// while it runs the screen's scroll views rest, so the drag moves
/// the screen and not its content.
private struct HomeZoomDismissPan: UIViewRepresentable {
    var onChanged: (CGFloat) -> Void
    var onEnded: (CGFloat, CGFloat) -> Void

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
        var onEnded: (CGFloat, CGFloat) -> Void = { _, _ in }
        private var pan: UIPanGestureRecognizer?
        private var restedScrollPans: [UIPanGestureRecognizer] = []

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
                onChanged(pan.translation(in: view).y)
            case .ended:
                onEnded(pan.translation(in: view).y, pan.velocity(in: view).y)
                wakeScrollViews()
            case .cancelled, .failed:
                onEnded(0, 0)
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
            guard velocity.y > 0, abs(velocity.y) > abs(velocity.x) * 1.2 else {
                return false
            }
            let point = pan.location(in: view)
            if let scrollView = scrollView(at: point, in: view), scrollView.contentOffset.y > 0.5 {
                return false
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        /// The scroll view a touch at `point` lands in, if any.
        private func scrollView(at point: CGPoint, in view: UIView) -> UIScrollView? {
            var hit = view.hitTest(point, with: nil)
            while let current = hit {
                if let scrollView = current as? UIScrollView {
                    return scrollView
                }
                hit = current.superview
            }
            return nil
        }

        /// Rests every scroll view's pan while the drag runs, so the
        /// screen moves and its content doesn't bounce with it.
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
