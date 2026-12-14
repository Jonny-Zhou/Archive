//
//  AnimationSettingsView.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// Settings > Animation: a particle effect over the Home Screen's
/// wallpaper. The preview shows the effect chosen on the wallpaper itself,
/// the switch turns it on for the Home Screen, and tapping an effect
/// switches both at once. The preview keeps playing while the switch is
/// off, so an effect can be picked before it's turned on.
struct AnimationSettingsView: View {
    @Environment(HomeAnimationStore.self) private var animation

    var body: some View {
        @Bindable var animation = animation

        List {
            Section {
                AnimationPreview()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }

            Section {
                Toggle("zc.settings.animation.enabled".loc, isOn: $animation.isEnabled)
            } footer: {
                Text("zc.settings.animation.footer".loc)
            }

            Section {
                ForEach(HomeAnimationEffect.allCases) { effect in
                    Button {
                        animation.effect = effect
                    } label: {
                        HStack {
                            Label {
                                Text(effect.title)
                                    .foregroundStyle(.primary)
                            } icon: {
                                Image(systemName: effect.symbol)
                                    .foregroundStyle(effect.accent)
                            }
                            Spacer()
                            if effect == animation.effect {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .accessibilityAddTraits(effect == animation.effect ? .isSelected : [])
                }
            }
        }
        .navigationTitle("zc.settings.animation".loc)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The chosen effect over the wallpaper, small and in the screen's shape,
/// as the wallpaper preview in Settings > Wallpaper is.
private struct AnimationPreview: View {
    @Environment(HomeAnimationStore.self) private var animation
    @Environment(HomeScreenModel.self) private var model
    @Environment(\.presentedScreenSize) private var presentedScreenSize
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let height = Self.height
        let screen = screenSize
        let width = screen.height > 0 ? height * screen.width / screen.height : height / 2

        ZStack {
            HomeWallpaperImage()
            HomeAnimationView(effect: animation.effect, isActive: scenePhase == .active)
                .frame(width: width, height: height)
        }
        .frame(width: width, height: height)
        .clipShape(.rect(cornerRadius: height * Self.cornerFraction))
        .overlay {
            RoundedRectangle(cornerRadius: height * Self.cornerFraction)
                .strokeBorder(.separator, lineWidth: 1)
        }
        .padding(.vertical, 8)
        .accessibilityElement()
        .accessibilityLabel("zc.settings.animation.preview".loc)
    }

    /// The size of the screen the preview copies, as the wallpaper
    /// preview works it out.
    private var screenSize: CGSize {
        if SharedModel.isPhone {
            (model.metrics ?? .reference).size
        } else {
            presentedScreenSize ?? (model.padMetrics ?? model.metrics ?? .reference).size
        }
    }

    private static let height = 300.0
    private static let cornerFraction = SharedModel.isPhone ? 0.058 : 0.025
}
