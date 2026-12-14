//
//  HomeScreenModel+Widgets.swift
//  LiveContainerSwiftUI
//

import SwiftUI

extension HomeScreenModel {
    /// The widget an item stands for, as the Home Screen shows it now.
    func widget(for item: HomeItem) -> HomeWidget? {
        guard case .widget(let id) = item else {
            return nil
        }
        return displayedLayout.widgets[id]
    }

    /// Adds a widget at the top of the page showing, as iOS's widget gallery
    /// does, and ends editing's gallery.
    func addWidget(_ widget: HomeWidget) {
        let page = page ?? 0
        withAnimation(HomeDesign.reflow) {
            layout.addWidget(widget, toPage: page)
            isAddingWidget = false
        }
        HomeLayoutStorage.save(layout)
    }

    /// Gives a weather widget its city, or nil to follow where you are,
    /// and saves the layout with it.
    func setWeatherCity(_ city: HomeWeatherCity?, for item: HomeItem) {
        guard case .widget(let id) = item, layout.widgets[id] != nil else {
            return
        }
        layout.widgets[id]?.city = city
        HomeLayoutStorage.save(layout)
        if let city {
            HomeWeatherService.shared.refresh(latitude: city.latitude, longitude: city.longitude, placeName: city.name)
        }
    }

    /// Removes the widget the person asked to remove.
    func removePendingWidget() {        guard case .widget(let id) = pendingWidgetRemoval else {
            return
        }
        pendingWidgetRemoval = nil
        withAnimation(HomeDesign.reflow) {
            layout.removeWidget(id)
        }
        HomeLayoutStorage.save(layout)
    }

    // MARK: Resizing

    /// Follows a widget's handle as it's dragged, as SpringBoard does: the
    /// corner goes with the finger, at `finger` on the page, which first
    /// touched at `start`; see HomeWidgetResize. The widget follows with a
    /// quick spring, and when the size the other icons make room for
    /// changes, they move with a slower one. Nothing is saved until it's let
    /// go, and one widget is resized at a time.
    func widgetResizeChanged(_ item: HomeItem, finger: CGPoint, start: CGPoint) {
        guard isEditing, drag == nil, let metrics, case .widget(let id) = item else {
            return
        }
        if let resize = widgetResize, resize.item != item || resize.isSettling {
            return
        }
        if widgetResize == nil {
            guard let widget = layout.widgets[id], case .page(let page, let index)? = layout.slot(of: item),
                  let frame = layout.widgetFrame(ofPage: page, index: index, on: metrics),
                  let resize = HomeWidgetResize(item: item, id: id, widget: widget, frame: frame, start: start, metrics: metrics) else {
                return
            }
            widgetResize = resize
            widgetResizePreview = layout
        }
        guard var resize = widgetResize else {
            return
        }
        let roomFor = resize.size
        resize.follow(finger)
        // The frame follows the finger directly: a tracking
        // spring lagged behind it and kept the crossfade
        // alive after the finger stopped (2.0.0.43). Events
        // that change nothing visible are dropped.
        if let current = widgetResize,
           abs(current.frame.width - resize.frame.width) < 0.5,
           abs(current.frame.height - resize.frame.height) < 0.5,
           abs(current.progress - resize.progress) < 0.005,
           current.size == resize.size {
            return
        }
        widgetResize = resize
        if resize.size != roomFor {
            var preview = layout
            preview.widgets[id]?.size = resize.size
            preview.respill(keeping: item)
            withAnimation(HomeWidgetDesign.resizeReflow) {
                widgetResizePreview = preview
            }
        }
    }

    /// Lets go of a widget's handle: it settles at the size the other icons
    /// made room for, in its place there, its content coming into focus at
    /// that size, and once it has, the layout is saved if its size changed.
    func widgetResizeEnded(_ item: HomeItem) {
        guard var resize = widgetResize, resize.item == item, !resize.isSettling, let metrics else {
            return
        }
        let preview = widgetResizePreview ?? layout
        var place = resize.frame
        if case .page(let page, let index)? = preview.slot(of: item), let frame = preview.widgetFrame(ofPage: page, index: index, on: metrics) {
            place = frame
        }
        resize.settle(into: place)
        withAnimation(HomeWidgetDesign.resizeSettle) {
            widgetResize = resize
        } completion: { [weak self] in
            self?.finishWidgetResize(item)
        }
        // A lost settle completion must not leave the resize
        // standing forever (2.0.0.43).
        resizeWatchdog?.cancel()
        resizeWatchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, widgetResize?.item == item, widgetResize?.isSettling == true else {
                return
            }
            finishWidgetResize(item)
        }
    }

    /// Lands a settling resize: the preview becomes the
    /// layout, saved when the size changed. Safe to call
    /// twice — the second finds nothing settling.
    func finishWidgetResize(_ item: HomeItem) {
        guard let resize = widgetResize, resize.item == item, resize.isSettling else {
            return
        }
        resizeWatchdog?.cancel()
        resizeWatchdog = nil
        layout = widgetResizePreview ?? layout
        widgetResize = nil
        widgetResizePreview = nil
        if resize.size != resize.originalSize {
            HomeLayoutStorage.save(layout)
        }
    }

    /// Ends a resize at once, settling or not: what edit
    /// mode ending does when a settle is still in flight.
    func forceFinishWidgetResize() {
        guard let resize = widgetResize else {
            return
        }
        if resize.isSettling {
            finishWidgetResize(resize.item)
        } else {
            widgetResizeEnded(resize.item)
            finishWidgetResize(resize.item)
        }
    }
}
