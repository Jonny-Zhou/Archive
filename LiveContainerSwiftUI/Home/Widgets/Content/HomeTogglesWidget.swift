//
//  HomeTogglesWidget.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The switches widget: four of zContainer's own switches in a row — its
/// theme between light and dark, its particle animation on and off, its
/// wallpaper picker, and its Sources with how many updates wait there.
/// Each is a glass circle, lit while what it stands for is on, as the
/// Home Screen's glass is.
struct HomeTogglesWidget: View {
    /// The widget's size on screen.
    let frameSize: CGSize

    @Environment(HomeScreenModel.self) private var model
    @Environment(HomeAnimationStore.self) private var animation
    @Environment(SystemAppearance.self) private var system
    @AppStorage(AppAppearance.storageKey, store: LCUtils.appGroupUserDefault) private var appearance = AppAppearance.automatic
    @ObservedObject private var badge = SourcesBadgeModel.shared

    var body: some View {
        HStack(spacing: 0) {
            toggle(
                title: "zc.widget.toggles.darkMode".loc,
                symbol: system.isDark ? "moon.fill" : "sun.max.fill",
                isOn: system.isDark
            ) {
                let next: AppAppearance = system.isDark ? .light : .dark
                appearance = next
                system.choose(next)
            }
            toggle(
                title: "zc.widget.toggles.animation".loc,
                symbol: "sparkles",
                isOn: animation.isEnabled
            ) {
                animation.isEnabled.toggle()
            }
            toggle(
                title: "zc.widget.toggles.wallpaper".loc,
                symbol: "photo.on.rectangle.angled",
                isOn: false
            ) {
                model.isPickingWallpaper = true
            }
            toggle(
                title: "zc.widget.toggles.sources".loc,
                symbol: "arrow.down.circle.fill",
                isOn: badge.updateCount > 0,
                badge: badge.updateCount
            ) {
                model.present(.sources)
            }
        }
        .padding(.horizontal, 14)
        .frame(width: frameSize.width, height: frameSize.height)
        .background { HomeWidgetBackground() }
    }

    /// One switch: a glass circle with its symbol, its name under it, and
    /// a red count on its corner when it has one.
    private func toggle(title: String, symbol: String, isOn: Bool, badge: Int = 0, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: symbol)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(isOn ? Color.white : Color.primary)
                        .frame(width: 46, height: 46)
                        .background {
                            Circle()
                                .fill(isOn ? Color(uiColor: .systemBlue) : Color.primary.opacity(0.08))
                        }
                    if badge > 0 {
                        Text(verbatim: "\(badge)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(.red, in: .capsule)
                            .offset(x: 4, y: -3)
                    }
                }
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}
