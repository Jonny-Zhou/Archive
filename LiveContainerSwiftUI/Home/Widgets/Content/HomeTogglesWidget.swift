//
//  HomeTogglesWidget.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The switches widget, on frosted glass: four of zContainer's own
/// switches — its theme between light and dark, its particle animation
/// on and off, its wallpaper picker, and its Sources with how many
/// updates wait there. The medium widget sets them in a row down its
/// middle; the small one in a two-by-two grid. Each is a glass circle,
/// lit while what it stands for is on, as the Home Screen's glass is.
struct HomeTogglesWidget: View {
    /// The widget's size, which picks its layout.
    let size: HomeWidgetSize
    /// The widget's size on screen.
    let frameSize: CGSize

    @Environment(HomeScreenModel.self) private var model
    @Environment(HomeAnimationStore.self) private var animation
    @Environment(SystemAppearance.self) private var system
    @AppStorage(AppAppearance.storageKey, store: LCUtils.appGroupUserDefault) private var appearance = AppAppearance.automatic
    @ObservedObject private var badge = SourcesBadgeModel.shared

    /// One switch: its name, its symbol, whether it's on, a count it
    /// carries, and what tapping it does.
    private struct Switch {
        let title: String
        let symbol: String
        let isOn: Bool
        var badge = 0
        let action: () -> Void
    }

    private var switches: [Switch] {
        [
            Switch(
                title: "zc.widget.toggles.darkMode".loc,
                symbol: system.isDark ? "moon.fill" : "sun.max.fill",
                isOn: system.isDark
            ) {
                let next: AppAppearance = system.isDark ? .light : .dark
                appearance = next
                system.choose(next)
            },
            Switch(
                title: "zc.widget.toggles.animation".loc,
                symbol: "sparkles",
                isOn: animation.isEnabled
            ) {
                animation.isEnabled.toggle()
            },
            Switch(
                title: "zc.widget.toggles.wallpaper".loc,
                symbol: "photo.on.rectangle.angled",
                isOn: false
            ) {
                model.isPickingWallpaper = true
            },
            Switch(
                title: "zc.widget.toggles.sources".loc,
                symbol: "arrow.down.circle.fill",
                isOn: badge.updateCount > 0,
                badge: badge.updateCount
            ) {
                model.present(.sources)
            },
        ]
    }

    var body: some View {
        Group {
            if size == .small {
                grid
            } else {
                row
            }
        }
        .frame(width: frameSize.width, height: frameSize.height, alignment: .center)
        .background { HomeWidgetGlassBackground() }
    }

    /// The four switches in a row, centered down the widget's middle,
    /// big enough to fill its height evenly: spacers above and
    /// below the row itself, so the circles — not just the
    /// block — sit at the widget's middle.
    private var row: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                ForEach(Array(switches.enumerated()), id: \.offset) { _, toggle in
                    self.toggle(toggle, circleSize: 72, symbolSize: 29, labelSize: 12.5)
                }
            }
            .offset(y: 4)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
    }

    /// The four switches in a two-by-two grid.
    private var grid: some View {
        VStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach(Array(switches.prefix(2).enumerated()), id: \.offset) { _, toggle in
                    self.toggle(toggle, circleSize: 48, symbolSize: 21, labelSize: 10.5)
                }
            }
            HStack(spacing: 0) {
                ForEach(Array(switches.dropFirst(2).enumerated()), id: \.offset) { _, toggle in
                    self.toggle(toggle, circleSize: 48, symbolSize: 21, labelSize: 10.5)
                }
            }
        }
        .padding(.horizontal, 12)
    }

    /// One switch: a glass circle with its symbol, its name under it, and
    /// a red count on its corner when it has one.
    private func toggle(_ toggle: Switch, circleSize: Double, symbolSize: Double, labelSize: Double) -> some View {
        Button(action: toggle.action) {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: toggle.symbol)
                        .font(.system(size: symbolSize, weight: .semibold))
                        .foregroundStyle(toggle.isOn ? Color.white : Color.primary)
                        .frame(width: circleSize, height: circleSize)
                        .background {
                            Circle()
                                .fill(toggle.isOn ? Color(uiColor: .systemBlue) : Color.primary.opacity(0.10))
                                .overlay {
                                    Circle()
                                        .strokeBorder(toggle.isOn ? Color.white.opacity(0.25) : Color.primary.opacity(0.12), lineWidth: 0.5)
                                }
                        }
                    if toggle.badge > 0 {
                        Text(verbatim: "\(toggle.badge)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(.red, in: .capsule)
                            .offset(x: 4, y: -3)
                    }
                }
                Text(toggle.title)
                    .font(.system(size: labelSize, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(toggle.title))
        .accessibilityAddTraits(toggle.isOn ? [.isButton, .isSelected] : .isButton)
    }
}
