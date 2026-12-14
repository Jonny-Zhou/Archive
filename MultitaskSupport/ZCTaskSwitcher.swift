//
//  ZCTaskSwitcher.swift
//  MultitaskSupport
//
//  The card switcher the dock's home button opens on a double tap, as
//  iOS's does: the running apps' windows become cards in a deck, a swipe
//  moves through them, a swipe up on a card closes its app, and a tap on
//  a card brings its app forward. The cards are the windows themselves,
//  borrowed where they stand: a window view never leaves the host view it
//  lives in, it is only scaled and moved by its center and transform, and
//  everything borrowed is saved first and put back in order — properties,
//  then stacking, then focus — when the switcher closes. That is the
//  discipline the LCFloatingMenu study found in a switcher whose cards
//  are live views, and the one zContainer's earlier switchers lacked when
//  they moved views between hierarchies and crashed. The layout numbers
//  live in ZCSwitcherGeometry; this file is the borrowing, the gestures
//  and the springs.
//

import UIKit

/// One borrowed window: what it looked like before the switcher took it,
/// and where its card is now.
private final class ZCSwitcherPlacement {
    let appUUID: String
    let appName: String
    let appInfo: LCAppInfo?
    let decoratedVC: DecoratedAppSceneViewController
    let view: UIView
    /// The window's identity, so a card can never close or switch to a
    /// different window that took its place.
    let token: ObjectIdentifier

    // What the window was before it was borrowed.
    var savedHidden = false
    var savedAlpha: CGFloat = 1
    var savedCenter = CGPoint.zero
    var savedTransform = CGAffineTransform.identity
    var savedClipsToBounds = false
    var savedCornerRadius: CGFloat = 0
    var savedCornerCurve: CALayerCornerCurve = .circular
    var savedMaskedCorners: CACornerMask = []
    var savedShadowOpacity: Float = 0
    var savedInteraction = true
    var savedAccessibilityHidden = false
    var savedSceneMasksToBounds = false
    var savedSceneCornerRadius: CGFloat = 0
    var savedSceneMaskedCorners: CACornerMask = []
    /// The hit-testing each layer allowed before the switcher silenced
    /// it: the window's own layer and every remote-scene layer under it,
    /// put back when the window is returned.
    var savedLayerHitTesting = NSMapTable<CALayer, NSNumber>.weakToStrongObjects()
    /// The window's decorations the switcher hid (its controls capsule,
    /// resize handle, border and the like), with the hidden state each
    /// had, to put back as they were.
    var decorations: [(view: UIView, wasHidden: Bool)] = []

    /// The card's shadow, a view of its own under the window, so the
    /// window's own shadow can rest while it is borrowed.
    var shadowView: UIView?
    /// The card's title in the overlay: its app's icon and name.
    var titleIconView: UIImageView?
    var titleLabel: UILabel?
    /// The name's width at the title's font, measured once.
    var titleNameWidth: CGFloat = 0
    /// The card's place in the deck, most recent first.
    var index = 0
    /// The card's preview rect on screen as last laid out.
    var previewRect = CGRect.zero
    /// How far the card is pulled from its place by a drag, after the
    /// downward resistance.
    var dragOffsetY: CGFloat = 0
    /// The drag's travel when it was grabbed, for the close projection.
    var dragStartOffset: CGFloat = 0
    /// The spring bringing the card back from a drag, while it runs.
    var reboundAnimator: UIViewPropertyAnimator?
    /// Whether the card is on its way out after a closing swipe.
    var isClosing = false

    init(app: DockAppModel, decoratedVC: DecoratedAppSceneViewController, view: UIView) {
        appUUID = app.appUUID
        appName = app.appName
        appInfo = app.appInfo
        self.decoratedVC = decoratedVC
        self.view = view
        token = ObjectIdentifier(view)
    }

    /// Whether this placement still names the window it borrowed.
    var isStillValid: Bool {
        view.superview != nil && ObjectIdentifier(view) == token
            && (view._viewDelegate() as? DecoratedAppSceneViewController) === decoratedVC
    }
}

/// The switcher: presents the deck over the windows' host view, borrows
/// the windows into cards, and gives them back untouched.
@available(iOS 16.0, *)
final class ZCTaskSwitcherController: NSObject {
    /// The dock manager the switcher reads its windows from and switches
    /// through.
    weak var dockManager: MultitaskDockManager?

    /// Whether the switcher is up.
    private(set) var isOpen = false

    private var placements: [ZCSwitcherPlacement] = []
    private var layout: ZCSwitcherLayout?
    private var backdrop: UIVisualEffectView?
    private var overlay: UIView?
    private var scrollView: UIScrollView?
    private var titleContainer: UIView?
    private var presentedBounds = CGRect.zero
    private var originalSubviewOrder: [UIView] = []
    private var savedFirstResponder: UIResponder?
    private var startPage = 0
    private var isTransitioning = false
    private var watchdog: Timer?
    private var draggedPlacement: ZCSwitcherPlacement?
    private var panStartPoint = CGPoint.zero

    /// The springs, as the study measured them: large surfaces heavily
    /// damped, the rebound a little looser so it can overshoot.
    private enum Spring {
        static let entrance = (duration: 0.38, damping: 0.91)
        static let expand = (duration: 0.34, damping: 0.92)
        static let dismiss = (duration: 0.28, damping: 1.0)
        static let close = (duration: 0.30, damping: 1.0)
        static let reflow = (duration: 0.28, damping: 0.88)
        static let rebound = (duration: 0.32, damping: 0.84)
    }

    // MARK: - Presenting

    /// Opens the switcher over the running windows. Returns false when
    /// there is nothing to switch between, so the home button can fall
    /// back to going home.
    @discardableResult
    func present() -> Bool {
        guard !isOpen, let dockManager,
              let window = dockManager.keyWindow else {
            return false
        }
        let hostView = dockManager.windowHostingView
        let tasks = dockManager.switcherTasks()
        guard !tasks.isEmpty else {
            ZCSwitcherLog.write("present: no tasks, falling back home")
            return false
        }
        ZCSwitcherLog.beginSession(tasks: tasks.count, hostBounds: hostView.bounds)

        isOpen = true
        isTransitioning = true
        dockManager.isDockInUse = true
        dockManager.cancelAutoTuck()
        // The home button stays reachable while the deck is up — its
        // long press closes every app, the deck included — so the dock
        // comes out of its side if it was tucked away or hidden.
        if !dockManager.isVisible {
            dockManager.showDock()
        }
        if dockManager.isDockHidden {
            dockManager.showDockFromHidden()
        }
        presentedBounds = hostView.bounds
        originalSubviewOrder = hostView.subviews
        savedFirstResponder = window.firstResponder(in: hostView)

        let layout = ZCSwitcherLayout(screenSize: hostView.bounds.size,
                                      safeTop: window.safeAreaInsets.top,
                                      safeBottom: window.safeAreaInsets.bottom,
                                      cardCount: tasks.count)
        self.layout = layout

        // The blurred backdrop goes under every window, in the host view,
        // so it blurs the Home Screen behind the cards and never the
        // cards themselves.
        let backdrop = UIVisualEffectView(effect: nil)
        backdrop.frame = hostView.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdrop.isUserInteractionEnabled = false
        // A light dim over the blur, so the Home Screen reads as behind
        // frosted glass even over a bright wallpaper.
        backdrop.contentView.backgroundColor = UIColor.black.withAlphaComponent(0.18)
        hostView.insertSubview(backdrop, at: 0)
        self.backdrop = backdrop
        ZCSwitcherLog.write("backdrop inserted frame=\(backdrop.frame) hostSubviews=\(hostView.subviews.count)")

        // Borrow the windows, most recent first.
        placements = tasks.enumerated().map { index, task in
            let placement = ZCSwitcherPlacement(app: task.app, decoratedVC: task.decoratedVC, view: task.view)
            placement.index = index
            borrow(placement)
            ZCSwitcherLog.write("borrow[\(index)] \(placement.appName) bounds=\(task.view.bounds) center=\(placement.savedCenter) hidden=\(placement.savedHidden) maximized=\(task.decoratedVC.isMaximized)")
            return placement
        }
        // Stack the cards as the deck wants them: later cards over
        // earlier ones, each over its own shadow.
        var below: UIView = backdrop
        for placement in placements {
            let shadow = makeShadowView()
            placement.shadowView = shadow
            hostView.insertSubview(shadow, aboveSubview: below)
            hostView.insertSubview(placement.view, aboveSubview: shadow)
            below = placement.view
        }

        buildOverlay(in: window)
        layoutDeck(pageFloat: 0, animated: false)
        scrollView?.contentOffset = .zero
        startPage = 0

        // The window in front shrinks from where it stands into its card;
        // the rest fade in around it, a step later the further they are.
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let front = placements.first { !$0.savedHidden }
        if let front, !reduceMotion {
            front.view.center = front.savedCenter
            front.view.transform = front.savedTransform
            front.shadowView?.alpha = 0
        }
        for placement in placements where placement !== front {
            placement.view.alpha = reduceMotion ? 1 : 0
            placement.shadowView?.alpha = reduceMotion ? 1 : 0
        }
        titleContainer?.alpha = reduceMotion ? 1 : 0
        scrollView?.isScrollEnabled = false

        let entrance = UIViewPropertyAnimator(duration: Spring.entrance.duration,
                                              dampingRatio: Spring.entrance.damping) { [weak self] in
            guard let self, isOpen else { return }
            backdrop.effect = UIBlurEffect(style: .systemMaterialDark)
            if let front {
                place(front, pageFloat: 0)
                front.shadowView?.alpha = 1
            }
            titleContainer?.alpha = 1
        }
        entrance.addCompletion { [weak self] position in
            guard let self else { return }
            // Place the deck once more at rest, so the cards stand where
            // the layout says even if a window's own machinery moved
            // during the entrance.
            layoutDeck(pageFloat: currentPageFloat, animated: false)
            scrollView?.isScrollEnabled = true
            isTransitioning = false
            ZCSwitcherLog.write("entrance done position=\(position.rawValue) frontFrame=\(placements.first?.view.frame ?? .zero) frontTransform=\(placements.first?.view.transform ?? .identity)")
            for placement in placements {
                let sceneFrame = placement.decoratedVC.appSceneVC.view?.frame ?? .zero
                ZCSwitcherLog.write("card[\(placement.index)] \(placement.appName) alpha=\(placement.view.alpha) hidden=\(placement.view.isHidden) sceneFrame=\(sceneFrame) bounds=\(placement.view.bounds) preview=\(placement.previewRect)")
            }
        }
        entrance.startAnimation()
        if !reduceMotion {
            for placement in placements where placement !== front {
                let delay = min(0.045 * CGFloat(placement.index), 0.2)
                UIView.animate(withDuration: 0.25, delay: delay, options: [.curveEaseOut]) { [weak self] in
                    guard let self, isOpen else { return }
                    placement.view.alpha = 1
                    placement.shadowView?.alpha = 1
                }
            }
        }

        watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.validate()
        }
        return true
    }

    /// Saves a window's state and takes it over as a card: shown, still
    /// to touches, clipped to the card's corners, its decorations put
    /// away. The window itself never moves to another hierarchy.
    private func borrow(_ placement: ZCSwitcherPlacement) {
        let view = placement.view
        // The window's frame is the switcher's to place while borrowed:
        // its scene settings must not re-frame it to full screen under
        // the card's scaling (the fight that left .23's cards full
        // screen and still).
        placement.decoratedVC.switcherBorrowed = true
        placement.savedHidden = view.isHidden
        placement.savedAlpha = view.alpha
        placement.savedCenter = view.center
        placement.savedTransform = view.transform
        placement.savedClipsToBounds = view.clipsToBounds
        placement.savedCornerRadius = view.layer.cornerRadius
        placement.savedCornerCurve = view.layer.cornerCurve
        placement.savedMaskedCorners = view.layer.maskedCorners
        placement.savedShadowOpacity = view.layer.shadowOpacity
        placement.savedInteraction = view.isUserInteractionEnabled
        placement.savedAccessibilityHidden = view.accessibilityElementsHidden
        let sceneView = placement.decoratedVC.appSceneVC.view
        placement.savedSceneMasksToBounds = sceneView?.layer.masksToBounds ?? false
        placement.savedSceneCornerRadius = sceneView?.layer.cornerRadius ?? 0
        placement.savedSceneMaskedCorners = sceneView?.layer.maskedCorners ?? []

        view.layer.removeAllAnimations()
        view.isHidden = false
        view.alpha = 1
        view.isUserInteractionEnabled = false
        // A hosted scene can still receive touches at its Core Animation
        // context even with interaction off and the switcher's overlay
        // above it — the guest scrolled under the finger in 2.0.0.24
        // while the deck stood still. Silence the layers themselves:
        // the window's layer and every remote-scene (CALayerHost) layer
        // under it stop hit-testing until the window is given back.
        suppressLayerInput(placement)
        view.accessibilityElementsHidden = true
        view.clipsToBounds = true
        view.layer.cornerCurve = .continuous
        view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner,
                                    .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        view.layer.shadowOpacity = 0
        sceneView?.layer.masksToBounds = true
        sceneView?.layer.cornerCurve = .continuous
        sceneView?.layer.maskedCorners = view.layer.maskedCorners

        // The window's decorations — its controls capsule, resize handle,
        // border, drag strip, stash tab, window bar — rest while the
        // window is a card: every subview but the app's scene and the
        // views holding it. The scene's holders are spared by identity,
        // not by position: a scene wrapped in a container must not lose
        // its container to the hiding, or the card goes blank. Arranged
        // subviews are hidden too, so a window bar's strip collapses and
        // the scene fills the card instead of leaving a clear band the
        // app behind shows through.
        var sceneHolders = Set<ObjectIdentifier>()
        var holder = sceneView
        while let current = holder, current !== view {
            sceneHolders.insert(ObjectIdentifier(current))
            holder = current.superview
        }
        for subview in view.subviews where !sceneHolders.contains(ObjectIdentifier(subview)) {
            placement.decorations.append((subview, subview.isHidden))
            subview.isHidden = true
        }
        let arrangedCount = (view as? UIStackView)?.arrangedSubviews.count ?? 0
        ZCSwitcherLog.write("borrow structure \(placement.appName): subviews=\(view.subviews.count) arranged=\(arrangedCount) sceneDepth=\(sceneHolders.count) sceneFrame=\(sceneView?.frame ?? .zero) bounds=\(view.bounds)")
    }

    // MARK: - Silencing the borrowed windows' layers

    /// Stops the borrowed window's layers from taking touches: its own
    /// layer, and every remote-scene layer beneath it. The scene's
    /// touches are delivered at the Core Animation context, under
    /// UIKit's hit testing, so only the layers' own hit-testing switch
    /// closes that door. What each layer allowed is saved for the
    /// restore.
    private func suppressLayerInput(_ placement: ZCSwitcherPlacement) {
        var silenced = 0
        var remote = 0
        if zcSetLayerAllowsHitTesting(placement.view.layer, false,
                                      savingInto: placement.savedLayerHitTesting) {
            silenced += 1
        }
        let hostClass: AnyClass? = NSClassFromString("CALayerHost")
        func walk(_ layer: CALayer) {
            for child in layer.sublayers ?? [] {
                if let hostClass, child.isKind(of: hostClass) {
                    if zcSetLayerAllowsHitTesting(child, false,
                                                  savingInto: placement.savedLayerHitTesting) {
                        silenced += 1
                        remote += 1
                    }
                }
                walk(child)
            }
        }
        walk(placement.view.layer)
        ZCSwitcherLog.write("suppress \(placement.appName): layers=\(silenced) remote=\(remote)")
    }

    /// Gives the borrowed window's layers their hit-testing back.
    private func restoreLayerInput(_ placement: ZCSwitcherPlacement) {
        let saved = placement.savedLayerHitTesting
        let keys = saved.keyEnumerator()
        while let layer = keys.nextObject() as? CALayer {
            guard let was = saved.object(forKey: layer) else { continue }
            zcSetLayerAllowsHitTesting(layer, was.boolValue, savingInto: nil)
        }
        placement.savedLayerHitTesting.removeAllObjects()
    }

    private func makeShadowView() -> UIView {
        let shadow = UIView()
        shadow.backgroundColor = .clear
        shadow.isUserInteractionEnabled = false
        shadow.layer.shadowColor = UIColor.black.cgColor
        shadow.layer.shadowOpacity = 0.3
        shadow.layer.shadowRadius = 16
        shadow.layer.shadowOffset = CGSize(width: 0, height: 8)
        return shadow
    }

    // MARK: - Overlay

    /// The transparent layer over the cards that takes the touches: a
    /// scroll view for the deck's sideways travel, the titles above it,
    /// and the tap and card-drag gestures.
    private func buildOverlay(in window: UIWindow) {
        let overlay = ZCSwitcherOverlayView(frame: window.bounds)
        overlay.backgroundColor = .clear
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // Over the cards, under the dock: the deck takes the touches,
        // and the home button keeps its own — its long press closes
        // every app from inside the deck too. In 2.0.0.24 the overlay
        // went over the dock as well, and the long press never landed.
        var dockIndex = -1
        if let dockView = dockManager?.hostingController?.view, dockView.superview === window {
            window.insertSubview(overlay, belowSubview: dockView)
            dockIndex = window.subviews.firstIndex(of: dockView) ?? -1
        } else {
            window.addSubview(overlay)
        }
        ZCSwitcherLog.write("overlay placed index=\(window.subviews.firstIndex(of: overlay) ?? -1) dockIndex=\(dockIndex) windowSubviews=\(window.subviews.count)")
        self.overlay = overlay

        let scrollView = UIScrollView(frame: overlay.bounds)
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.backgroundColor = .clear
        scrollView.delegate = self
        scrollView.decelerationRate = .fast
        scrollView.isDirectionalLockEnabled = true
        scrollView.bounces = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        if let layout {
            scrollView.contentSize = CGSize(width: layout.contentWidth, height: overlay.bounds.height)
        }
        overlay.addSubview(scrollView)
        self.scrollView = scrollView

        let titles = UIView(frame: overlay.bounds)
        titles.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        titles.isUserInteractionEnabled = false
        overlay.addSubview(titles)
        titleContainer = titles
        for placement in placements {
            let icon = UIImageView()
            icon.contentMode = .scaleAspectFill
            icon.clipsToBounds = true
            icon.layer.cornerRadius = ZCSwitcherMetrics.titleIconCornerRadius
            icon.layer.cornerCurve = .continuous
            titles.addSubview(icon)
            placement.titleIconView = icon
            loadIcon(for: placement)

            let label = UILabel()
            label.text = placement.appName
            label.font = .systemFont(ofSize: 15, weight: .semibold)
            label.textColor = .white
            label.lineBreakMode = .byTruncatingTail
            label.numberOfLines = 1
            titles.addSubview(label)
            placement.titleLabel = label
            placement.titleNameWidth = (placement.appName as NSString)
                .size(withAttributes: [.font: label.font as Any]).width
        }

        let cardPan = UIPanGestureRecognizer(target: self, action: #selector(cardPanned(_:)))
        cardPan.delegate = self
        overlay.addGestureRecognizer(cardPan)
        scrollView.panGestureRecognizer.require(toFail: cardPan)

        let tap = UITapGestureRecognizer(target: self, action: #selector(overlayTapped(_:)))
        tap.require(toFail: cardPan)
        overlay.addGestureRecognizer(tap)
    }

    private func loadIcon(for placement: ZCSwitcherPlacement) {
        let dark = LCUtils.appGroupUserDefault.bool(forKey: "darkModeIcon")
        if let appInfo = placement.appInfo {
            if let icon = appInfo.cachedHomeScreenIconIsDarkIcon(dark) {
                placement.titleIconView?.image = icon
                return
            }
            appInfo.drawHomeScreenIconIsDarkIcon(dark) { [weak placement] in
                placement?.titleIconView?.image = appInfo.cachedHomeScreenIconIsDarkIcon(dark)
            }
            return
        }
        let name = placement.appName
        let uuid = placement.appUUID
        DispatchQueue.global(qos: .userInitiated).async { [weak placement] in
            let found = AppInfoProvider.shared.findAppInfo(appName: name, dataUUID: uuid)
            DispatchQueue.main.async {
                guard let placement, let found else { return }
                if let icon = found.cachedHomeScreenIconIsDarkIcon(dark) {
                    placement.titleIconView?.image = icon
                } else {
                    found.drawHomeScreenIconIsDarkIcon(dark) { [weak placement] in
                        placement?.titleIconView?.image = found.cachedHomeScreenIconIsDarkIcon(dark)
                    }
                }
            }
        }
    }

    // MARK: - Layout

    /// Puts every card where the deck's scroll position says, and its
    /// title with it. Every card is placed on every pass, on screen or
    /// not: a card left at a stale place, or with its scene drifted
    /// inside its window, shows as a see-through or empty card when it
    /// scrolls in, and with more than a few cards some always had.
    private func layoutDeck(pageFloat: CGFloat, animated: Bool) {
        guard let layout else { return }
        let frames = placements.map { placement in
            layout.cardFrame(index: placement.index, pageFloat: pageFloat,
                             aspect: aspect(of: placement))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        for (placement, frame) in zip(placements, frames) {
            placement.previewRect = frame.rect
            // A card on its way out, or springing back from a drag, is
            // placed by its own animation until it settles.
            if !placement.isClosing && placement.reboundAnimator == nil {
                place(placement, frame: frame)
            }
            let nextLeft = placement.index + 1 < frames.count ? frames[placement.index + 1].rect.minX : nil
            let title = layout.titleFrame(cardRect: frame.rect, scale: frame.scale,
                                          nextCardLeft: nextLeft, nameWidth: placement.titleNameWidth)
            placement.titleIconView?.frame = title.iconFrame
            placement.titleIconView?.alpha = title.iconAlpha
            placement.titleLabel?.frame = title.nameFrame
            placement.titleLabel?.alpha = title.nameAlpha
        }
        assertStackOrder()
        CATransaction.commit()
    }

    /// Keeps the cards stacked as the deck wants them — each card over
    /// its shadow, later cards over earlier ones — putting the order
    /// back if anything disturbed it.
    private func assertStackOrder() {
        guard let hostView = dockManager?.windowHostingView, let backdrop else { return }
        var expected: [UIView] = [backdrop]
        for placement in placements {
            if let shadow = placement.shadowView {
                expected.append(shadow)
            }
            expected.append(placement.view)
        }
        let present = hostView.subviews.filter { expected.contains($0) }
        guard present != expected else { return }
        ZCSwitcherLog.write("stack order repaired: was \(present.count) of \(expected.count) in place")
        var below: UIView = backdrop
        for placement in placements {
            if let shadow = placement.shadowView {
                hostView.insertSubview(shadow, aboveSubview: below)
                below = shadow
            }
            hostView.insertSubview(placement.view, aboveSubview: below)
            below = placement.view
        }
    }

    /// Sets one card's window and shadow at a laid-out frame, and holds
    /// the card to what a card is: shown, opaque, its scene filling it.
    /// A hosted scene's rendering can lapse or its frame drift while
    /// many cards stand; re-asserting on every pass keeps every card
    /// whole without waiting for the next scroll to repair it.
    private func place(_ placement: ZCSwitcherPlacement,
                       frame: (rect: CGRect, scale: CGFloat, zIndex: Int)) {
        let view = placement.view
        let bounds = view.bounds.size
        guard bounds.width > 0, bounds.height > 0 else { return }
        if view.isHidden {
            view.isHidden = false
            ZCSwitcherLog.write("repair \(placement.appName): window was hidden")
        }
        if view.alpha != 1 {
            view.alpha = 1
        }
        assertSceneFills(placement)
        let fitScale = frame.rect.width / bounds.width * frame.scale
        view.center = CGPoint(x: frame.rect.midX, y: frame.rect.midY + placement.dragOffsetY)
        view.transform = CGAffineTransform(scaleX: fitScale, y: fitScale)
        // The radius in the window's own coordinates: on screen it is
        // the layout's share of the card's width, whatever the window's
        // size or the card's scale.
        let radius = ZCSwitcherMetrics.previewCornerShare * bounds.width
        view.layer.cornerRadius = radius
        placement.decoratedVC.appSceneVC.view?.layer.cornerRadius = radius
        if let shadow = placement.shadowView {
            let scaled = frame.rect.insetBy(dx: -frame.rect.width * (frame.scale - 1) / 2,
                                            dy: -frame.rect.height * (frame.scale - 1) / 2)
            shadow.frame = scaled.offsetBy(dx: 0, dy: placement.dragOffsetY)
            shadow.alpha = 1
            shadow.layer.shadowPath = UIBezierPath(
                roundedRect: shadow.bounds,
                cornerRadius: ZCSwitcherMetrics.previewCornerShare * scaled.width).cgPath
        }
    }

    /// Holds the scene to filling its window, level by level from the
    /// scene up to the window: a scene left inset by a window bar's
    /// strip, or drifted by its own layout while borrowed, leaves part
    /// of the card clear for the app behind to show through.
    private func assertSceneFills(_ placement: ZCSwitcherPlacement) {
        guard let sceneView = placement.decoratedVC.appSceneVC.view else { return }
        var child: UIView = sceneView
        while let parent = child.superview, parent !== placement.view.superview {
            if child.frame != parent.bounds {
                ZCSwitcherLog.write("repair \(placement.appName): scene level frame \(child.frame) -> \(parent.bounds)")
                child.frame = parent.bounds
            }
            if parent === placement.view {
                break
            }
            child = parent
        }
        if !sceneView.layer.masksToBounds {
            sceneView.layer.masksToBounds = true
        }
    }

    private func place(_ placement: ZCSwitcherPlacement, pageFloat: CGFloat) {
        guard let layout else { return }
        place(placement, frame: layout.cardFrame(index: placement.index,
                                                 pageFloat: pageFloat,
                                                 aspect: aspect(of: placement)))
    }

    private func aspect(of placement: ZCSwitcherPlacement) -> CGFloat {
        let size = placement.view.bounds.size
        return size.height > 0 ? size.width / size.height : 1
    }

    private var currentPageFloat: CGFloat {
        guard let layout, let scrollView else { return 0 }
        return layout.pageFloat(forOffset: scrollView.contentOffset.x)
    }

    // MARK: - Gestures

    @objc private func overlayTapped(_ tap: UITapGestureRecognizer) {
        guard isOpen, !isTransitioning, let overlay else { return }
        let point = tap.location(in: overlay)
        if let placement = placement(at: point) {
            ZCSwitcherLog.write("tap card \(placement.appName)")
            switchTo(placement)
        } else {
            ZCSwitcherLog.write("tap empty -> home")
            dismiss(goHome: true)
        }
    }

    @objc private func cardPanned(_ pan: UIPanGestureRecognizer) {
        guard isOpen, !isTransitioning, let overlay else { return }
        switch pan.state {
        case .began:
            let point = pan.location(in: overlay)
            guard let placement = placement(at: point), !placement.isClosing else {
                // No card under the finger: fail, so the scroll view's
                // pan (waiting on this one) can take the touch.
                ZCSwitcherLog.write("card pan began: no card at \(point), failing to scroll")
                pan.isEnabled = false
                pan.isEnabled = true
                return
            }
            // A grab mid-rebound takes the card where it visually is.
            if let animator = placement.reboundAnimator {
                let restingY = placement.previewRect.midY
                let visualY = placement.view.layer.presentation()?.position.y ?? placement.view.center.y
                placement.dragStartOffset = visualY - restingY
                animator.stopAnimation(true)
                placement.reboundAnimator = nil
            } else {
                placement.dragStartOffset = placement.dragOffsetY
            }
            draggedPlacement = placement
            panStartPoint = point
            ZCSwitcherLog.write("card pan began \(placement.appName)")
        case .changed:
            guard let placement = draggedPlacement else { return }
            let travel = pan.translation(in: overlay)
            let raw = placement.dragStartOffset + travel.y
            placement.dragOffsetY = raw > 0
                ? zcSwitcherResistedTravel(raw, previewHeight: placement.previewRect.height)
                : raw
            place(placement, pageFloat: currentPageFloat)
        case .ended, .cancelled:
            guard let placement = draggedPlacement else { return }
            draggedPlacement = nil
            let travel = pan.translation(in: overlay)
            let velocityY = pan.velocity(in: overlay).y
            if pan.state == .ended,
               zcSwitcherShouldClose(travel: travel, startOffset: placement.dragStartOffset,
                                     velocityY: velocityY, previewHeight: placement.previewRect.height) {
                ZCSwitcherLog.write("card pan ended -> close \(placement.appName) travel=\(travel) v=\(velocityY)")
                close(placement, velocityY: velocityY)
            } else {
                ZCSwitcherLog.write("card pan ended -> rebound \(placement.appName) travel=\(travel) v=\(velocityY)")
                rebound(placement, velocityY: velocityY)
            }
        default:
            break
        }
    }

    /// The card under a point, topmost first, its title bar included.
    private func placement(at point: CGPoint) -> ZCSwitcherPlacement? {
        guard let overlay, let dockManager else { return nil }
        let hostPoint = overlay.convert(point, to: dockManager.windowHostingView)
        return placements
            .filter { !$0.isClosing }
            .sorted { $0.index > $1.index }
            .first { placement in
                let preview = placement.previewRect.offsetBy(dx: 0, dy: placement.dragOffsetY)
                let rect = CGRect(x: preview.minX,
                                  y: preview.minY - ZCSwitcherMetrics.titleBarHeight,
                                  width: preview.width,
                                  height: preview.height + ZCSwitcherMetrics.titleBarHeight)
                return rect.contains(hostPoint)
            }
    }

    private func rebound(_ placement: ZCSwitcherPlacement, velocityY: CGFloat) {
        let remaining = -placement.dragOffsetY
        guard abs(remaining) > 0.5, !UIAccessibility.isReduceMotionEnabled else {
            placement.dragOffsetY = 0
            place(placement, pageFloat: currentPageFloat)
            return
        }
        let initialVelocity = min(max(velocityY / remaining, -4), 4)
        let timing = UISpringTimingParameters(dampingRatio: Spring.rebound.damping,
                                              initialVelocity: CGVector(dx: 0, dy: initialVelocity))
        let animator = UIViewPropertyAnimator(duration: Spring.rebound.duration, timingParameters: timing)
        let pageFloat = currentPageFloat
        animator.addAnimations { [weak self, weak placement] in
            guard let self, let placement else { return }
            placement.dragOffsetY = 0
            self.place(placement, pageFloat: pageFloat)
        }
        animator.addCompletion { [weak placement] _ in
            placement?.reboundAnimator = nil
        }
        placement.reboundAnimator = animator
        animator.startAnimation()
    }

    // MARK: - Switching, closing, dismissing

    /// Brings a card's app forward: the card grows back into its window,
    /// the rest fade, and the window is given back exactly as it was
    /// before the dock brings it forward.
    private func switchTo(_ placement: ZCSwitcherPlacement) {
        guard !isTransitioning else { return }
        isTransitioning = true
        scrollView?.isScrollEnabled = false
        let uuid = placement.appUUID
        let animator = UIViewPropertyAnimator(duration: Spring.expand.duration,
                                              dampingRatio: Spring.expand.damping) { [self] in
            backdrop?.effect = nil
            titleContainer?.alpha = 0
            for other in placements where other !== placement {
                other.view.alpha = 0
                other.shadowView?.alpha = 0
            }
            placement.view.center = placement.savedCenter
            placement.view.transform = placement.savedTransform
            placement.view.layer.cornerRadius = placement.savedCornerRadius
            placement.decoratedVC.appSceneVC.view?.layer.cornerRadius = placement.savedSceneCornerRadius
            placement.shadowView?.alpha = 0
        }
        animator.addCompletion { [weak self] _ in
            guard let self else { return }
            let valid = placement.isStillValid
                && dockManager?.apps.contains { $0.appUUID == uuid && $0.view === placement.view } == true
            teardown()
            if valid {
                dockManager?.bringMultitaskViewToFront(uuid: uuid)
            }
        }
        animator.startAnimation()
    }

    /// Closes a card's app after its upward swipe, then settles the deck
    /// around the gap.
    private func close(_ placement: ZCSwitcherPlacement, velocityY: CGFloat) {
        placement.isClosing = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let travel = placement.previewRect.maxY + 60
        let initialVelocity = min(max(-velocityY / max(travel, 30), 0), 5)
        let timing = UISpringTimingParameters(dampingRatio: Spring.close.damping,
                                              initialVelocity: CGVector(dx: 0, dy: initialVelocity))
        let animator = UIViewPropertyAnimator(duration: Spring.close.duration, timingParameters: timing)
        animator.addAnimations {
            placement.view.center.y -= travel
            placement.view.alpha = 0
            placement.shadowView?.center.y -= travel
            placement.shadowView?.alpha = 0
            placement.titleIconView?.alpha = 0
            placement.titleLabel?.alpha = 0
        }
        animator.addCompletion { [weak self] _ in
            guard let self else { return }
            let valid = placement.isStillValid
                && dockManager?.apps.contains { $0.appUUID == placement.appUUID && $0.view === placement.view } == true
            restore(placement)
            placements.removeAll { $0 === placement }
            placement.shadowView?.removeFromSuperview()
            placement.titleIconView?.removeFromSuperview()
            placement.titleLabel?.removeFromSuperview()
            if valid {
                placement.decoratedVC.closeWindow()
            }
            reflow()
        }
        animator.startAnimation()
    }

    /// Settles the deck after a card leaves: the rest slide into their
    /// new places, or the switcher closes when none are left.
    private func reflow() {
        guard let dockManager else { return }
        if placements.isEmpty {
            dismiss(goHome: true)
            return
        }
        for (index, placement) in placements.enumerated() {
            placement.index = index
        }
        let hostView = dockManager.windowHostingView
        layout = ZCSwitcherLayout(screenSize: hostView.bounds.size,
                                  safeTop: dockManager.keyWindow?.safeAreaInsets.top ?? 0,
                                  safeBottom: dockManager.keyWindow?.safeAreaInsets.bottom ?? 0,
                                  cardCount: placements.count)
        let page = min(startPage, placements.count - 1)
        startPage = page
        scrollView?.contentSize = CGSize(width: layout?.contentWidth ?? 0,
                                         height: hostView.bounds.height)
        let animator = UIViewPropertyAnimator(duration: Spring.reflow.duration,
                                              dampingRatio: Spring.reflow.damping) { [self] in
            scrollView?.contentOffset.x = layout?.offset(forPage: page) ?? 0
            layoutDeck(pageFloat: CGFloat(page), animated: true)
        }
        animator.startAnimation()
    }

    /// Closes the switcher. With `goHome`, the windows then go into the
    /// dock and the Home Screen shows, as tapping outside iOS's switcher
    /// does; without it, the windows stand as they did before.
    func dismiss(goHome: Bool) {
        guard isOpen else { return }
        if isTransitioning {
            teardown()
            if goHome {
                dockManager?.minimizeAllWindows()
            }
            return
        }
        isTransitioning = true
        scrollView?.isScrollEnabled = false
        let animator = UIViewPropertyAnimator(duration: Spring.dismiss.duration,
                                              dampingRatio: Spring.dismiss.damping) { [self] in
            backdrop?.effect = nil
            titleContainer?.alpha = 0
            for placement in placements {
                placement.view.alpha = 0
                placement.view.transform = placement.view.transform.scaledBy(x: 0.86, y: 0.86)
                placement.shadowView?.alpha = 0
            }
        }
        animator.addCompletion { [weak self] _ in
            guard let self else { return }
            teardown()
            if goHome {
                dockManager?.minimizeAllWindows()
            }
        }
        animator.startAnimation()
    }

    /// Closes the switcher at once, windows restored in the same breath:
    /// for the paths that act on the windows right after, like bringing
    /// one forward or closing them all.
    func dismissImmediately() {
        guard isOpen else { return }
        teardown()
    }

    // MARK: - Giving the windows back

    /// Restores one window to exactly what it was before it was borrowed.
    private func restore(_ placement: ZCSwitcherPlacement) {
        placement.reboundAnimator?.stopAnimation(true)
        placement.reboundAnimator = nil
        let view = placement.view
        view.layer.removeAllAnimations()
        view.transform = placement.savedTransform
        view.center = placement.savedCenter
        view.alpha = placement.savedAlpha
        view.isHidden = placement.savedHidden
        view.clipsToBounds = placement.savedClipsToBounds
        view.layer.cornerRadius = placement.savedCornerRadius
        view.layer.cornerCurve = placement.savedCornerCurve
        view.layer.maskedCorners = placement.savedMaskedCorners
        view.layer.shadowOpacity = placement.savedShadowOpacity
        view.isUserInteractionEnabled = placement.savedInteraction
        restoreLayerInput(placement)
        view.accessibilityElementsHidden = placement.savedAccessibilityHidden
        let sceneView = placement.decoratedVC.appSceneVC.view
        sceneView?.layer.masksToBounds = placement.savedSceneMasksToBounds
        sceneView?.layer.cornerRadius = placement.savedSceneCornerRadius
        sceneView?.layer.maskedCorners = placement.savedSceneMaskedCorners
        for (decoration, wasHidden) in placement.decorations {
            decoration.isHidden = wasHidden
        }
        placement.decorations = []
        placement.dragOffsetY = 0
        // Frame management resumes: the window settles at its own place.
        placement.decoratedVC.switcherDidRestore()
        ZCSwitcherLog.write("restore \(placement.appName)")
    }

    /// Ends the switcher: every window restored, the stacking as it was,
    /// focus given back, and the switcher's own views gone.
    private func teardown() {
        watchdog?.invalidate()
        watchdog = nil
        for placement in placements {
            restore(placement)
        }
        // The stacking as it was: the original subviews that are still
        // there, in their original order. Rebuilt by insertion, not by
        // bringing to front, which would unstash tucked-away windows.
        if let hostView = dockManager?.windowHostingView {
            var index = 0
            for view in originalSubviewOrder where view.superview === hostView {
                hostView.insertSubview(view, at: index)
                index += 1
            }
        }
        for placement in placements {
            placement.shadowView?.removeFromSuperview()
        }
        backdrop?.removeFromSuperview()
        overlay?.removeFromSuperview()
        backdrop = nil
        overlay = nil
        scrollView = nil
        titleContainer = nil
        placements = []
        layout = nil
        draggedPlacement = nil
        isOpen = false
        isTransitioning = false
        dockManager?.isDockInUse = false
        dockManager?.scheduleAutoTuck()
        if let responder = savedFirstResponder, (responder as? UIView)?.window != nil {
            responder.becomeFirstResponder()
        }
        savedFirstResponder = nil
    }

    // MARK: - Watching

    /// Once a second, as the study's switcher does: a window that left,
    /// went to Picture in Picture, or a screen that changed size ends or
    /// reshapes the deck before anything can go stale.
    private func validate() {
        guard isOpen, let dockManager else { return }
        let hostView = dockManager.windowHostingView
        if hostView.bounds != presentedBounds || hostView.window == nil {
            ZCSwitcherLog.write("validate: host bounds changed \(presentedBounds) -> \(hostView.bounds), teardown")
            teardown()
            return
        }
        guard !isTransitioning else { return }
        // Hold every card to its place once a second as well: a scene
        // whose rendering lapsed or whose frame drifted between scrolls
        // is put back before it can be seen wrong.
        layoutDeck(pageFloat: currentPageFloat, animated: false)
        let gone = placements.filter { placement in
            !placement.isStillValid
                || dockManager.apps.contains { $0.appUUID == placement.appUUID && $0.view === placement.view } == false
                || PiPManager.shared?.isPiP(withDecoratedVC: placement.decoratedVC) == true
        }
        guard !gone.isEmpty else { return }
        for placement in gone {
            restore(placement)
            placement.shadowView?.removeFromSuperview()
            placement.titleIconView?.removeFromSuperview()
            placement.titleLabel?.removeFromSuperview()
        }
        placements.removeAll { placement in gone.contains { $0 === placement } }
        reflow()
    }

    /// A window left the dock: the deck settles at once rather than at
    /// the next watch.
    func taskDidLeave() {
        validate()
    }
}

// MARK: - Scrolling

extension ZCTaskSwitcherController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isOpen, !isTransitioning else { return }
        layoutDeck(pageFloat: currentPageFloat, animated: false)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        ZCSwitcherLog.write("scroll began page=\(currentPageFloat)")
        startPage = Int(currentPageFloat.rounded())
        // A scroll takes over from any card springing back.
        for placement in placements {
            placement.reboundAnimator?.stopAnimation(true)
            placement.reboundAnimator = nil
            placement.dragOffsetY = 0
        }
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard let layout else { return }
        let page = layout.snapPage(pageFloat: currentPageFloat, velocity: velocity.x, startPage: startPage)
        startPage = page
        targetContentOffset.pointee.x = layout.offset(forPage: page)
    }
}

// MARK: - Card drag direction

extension ZCTaskSwitcherController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let overlay else {
            return true
        }
        let velocity = pan.velocity(in: overlay)
        let isCardDrag = zcSwitcherIsCardDrag(velocity: velocity)
        ZCSwitcherLog.write("cardPan shouldBegin=\(isCardDrag) velocity=\(velocity)")
        return isCardDrag
    }
}

private extension UIWindow {
    /// The first responder inside a view, found by walking it: the focus
    /// the switcher gives back when it closes.
    func firstResponder(in view: UIView) -> UIResponder? {
        if view.isFirstResponder {
            return view
        }
        for subview in view.subviews {
            if let responder = firstResponder(in: subview) {
                return responder
            }
        }
        return nil
    }
}

/// Sets a layer's own hit-testing switch (`allowsHitTesting`, the
/// switch Core Animation consults when it delivers touches to a hosted
/// scene's context), saving what it was first when asked. Returns
/// whether the layer had the switch to set.
@discardableResult
private func zcSetLayerAllowsHitTesting(_ layer: CALayer, _ allows: Bool,
                                        savingInto saved: NSMapTable<CALayer, NSNumber>?) -> Bool {
    typealias GetIMP = @convention(c) (AnyObject, Selector) -> Bool
    typealias SetIMP = @convention(c) (AnyObject, Selector, Bool) -> Void
    let get = Selector("allowsHitTesting")
    let set = Selector("setAllowsHitTesting:")
    guard layer.responds(to: get), layer.responds(to: set),
          let getIMP = layer.method(for: get),
          let setIMP = layer.method(for: set) else {
        return false
    }
    if let saved, saved.object(forKey: layer) == nil {
        saved.setObject(NSNumber(value: unsafeBitCast(getIMP, to: GetIMP.self)(layer, get)),
                        forKey: layer)
    }
    unsafeBitCast(setIMP, to: SetIMP.self)(layer, set, allows)
    return true
}

/// The switcher's touch surface. It notes where each touch lands, so
/// the log can say whether the deck or something under it took a touch
/// the deck should have had.
private final class ZCSwitcherOverlayView: UIView {
    private var lastHitName = ""

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        let name = hit.map { String(describing: type(of: $0)) } ?? "nil"
        if name != lastHitName {
            lastHitName = name
            ZCSwitcherLog.write("overlay hitTest -> \(name) at \(point)")
        }
        return hit
    }
}

/// The switcher's diagnostic log, in the app's Documents as
/// ZCSwitcher.log: what it borrowed, where it placed the cards, and what
/// the gestures did, so a switcher that misbehaves on a device can say
/// why. One session per presentation, the file kept small.
enum ZCSwitcherLog {
    private static let url: URL = {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ZCSwitcher.log")
    }()
    private static let queue = DispatchQueue(label: "zc.switcher.log")

    static func beginSession(tasks: Int, hostBounds: CGRect) {
        queue.async {
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
               size > 256 * 1024 {
                try? FileManager.default.removeItem(at: url)
            }
        }
        write("=== present tasks=\(tasks) hostBounds=\(hostBounds)")
    }

    static func write(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        queue.async {
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                try? handle.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}
