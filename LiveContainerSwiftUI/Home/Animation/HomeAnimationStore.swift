//
//  HomeAnimationStore.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// Which particle animation the Home Screen shows over its wallpaper, and
/// whether it shows one at all, as chosen in Settings > Animation. It
/// starts off, so the Home Screen is unchanged until it's turned on.
@MainActor
@Observable
final class HomeAnimationStore {
    /// Whether the animation shows on the Home Screen.
    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
        }
    }

    /// The effect that shows, and that Settings previews.
    var effect: HomeAnimationEffect {
        didSet {
            UserDefaults.standard.set(effect.rawValue, forKey: Self.effectKey)
        }
    }

    private static let enabledKey = "ZCAnimationEnabled"
    private static let effectKey = "ZCAnimationEffect"

    init() {
        isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? false
        effect = UserDefaults.standard.string(forKey: Self.effectKey)
            .flatMap(HomeAnimationEffect.init(rawValue:)) ?? .meteorShower
    }
}
