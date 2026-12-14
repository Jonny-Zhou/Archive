//
//  HomeDragPageSwipe.swift
//  LiveContainerSwiftUI
//

import SwiftUI
import UIKit

/// Turning pages with a second finger while an icon is being dragged:
/// the finger holding the icon stays where it is, another finger
/// swipes across the pages, and the deck turns under the held icon —
/// the same turn holding the icon at the screen's edge makes, without
/// the wait at the edge.
///
/// It is a UIKit gesture recognizer on the window, not a SwiftUI
/// gesture, because it must tell the fingers apart: the touch that
/// picked the icon up began before the drag did, so only touches
/// beginning while a drag is under way are followed, and the holding
/// finger's own travel never turns a page. The recognizer watches
/// without taking touches from anything else.
struct HomeDragPageSwipe: UIViewRepresentable {
    let model: HomeScreenModel

    func makeUIView(context: Context) -> HomeDragPageSwipeView {
        let view = HomeDragPageSwipeView()
        view.model = model
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: HomeDragPageSwipeView, context: Context) {
        view.model = model
    }
}

/// A zero-size view that puts the swipe recognizer on its window when
/// it arrives there, and takes it off again when it leaves.
final class HomeDragPageSwipeView: UIView {
    weak var model: HomeScreenModel?
    private var recognizer: HomeDragPageSwipeRecognizer?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window {
            let recognizer = HomeDragPageSwipeRecognizer()
            recognizer.model = model
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            window.addGestureRecognizer(recognizer)
            self.recognizer = recognizer
        } else if let recognizer {
            recognizer.view?.removeGestureRecognizer(recognizer)
            self.recognizer = nil
        }
    }
}

/// Follows touches that begin while an icon drag is under way and
/// turns a page for each swipe's worth of sideways travel, so one
/// long swipe can cross several pages and a short one turns one.
final class HomeDragPageSwipeRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    weak var model: HomeScreenModel?
    /// Where each followed touch last turned a page (or began).
    private var anchors: [ObjectIdentifier: CGFloat] = [:]

    /// Sideways travel that turns one page.
    private static let turnDistance: CGFloat = 70

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        delegate = self
    }

    convenience init() {
        self.init(target: nil, action: nil)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard let model, model.drag != nil, let view else {
            return
        }
        for touch in touches {
            anchors[ObjectIdentifier(touch)] = touch.location(in: view).x
        }
        if !anchors.isEmpty, state == .possible {
            state = .began
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let model, model.drag != nil, let view else {
            anchors = [:]
            if state == .began || state == .changed {
                state = .cancelled
            }
            return
        }
        if state == .began {
            state = .changed
        }
        for touch in touches {
            let key = ObjectIdentifier(touch)
            guard let anchor = anchors[key] else {
                continue
            }
            let x = touch.location(in: view).x
            if x - anchor <= -Self.turnDistance {
                model.swipePageWhileDragging(by: 1)
                anchors[key] = x
            } else if x - anchor >= Self.turnDistance {
                model.swipePageWhileDragging(by: -1)
                anchors[key] = x
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        for touch in touches {
            anchors[ObjectIdentifier(touch)] = nil
        }
        if anchors.isEmpty, state == .began || state == .changed {
            state = .ended
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        for touch in touches {
            anchors[ObjectIdentifier(touch)] = nil
        }
        if anchors.isEmpty, state == .began || state == .changed {
            state = .cancelled
        }
    }

    override func reset() {
        super.reset()
        anchors = [:]
    }
}
