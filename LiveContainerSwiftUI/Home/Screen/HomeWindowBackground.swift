//
//  HomeWindowBackground.swift
//  LiveContainerSwiftUI
//

import SwiftUI
import UIKit

/// Puts the Home Screen's wallpaper behind the window's root view, and
/// black under it. When a screen zooms open over the Home Screen, UIKit
/// shrinks the Home Screen's view a little as the screen grows, and what
/// shows around it is the window's own background: white in Light Mode and
/// black in Dark Mode, a frame around the screen that matches nothing on
/// it. The wallpaper there instead makes the shrunken Home Screen sit in
/// its own picture, and black is what the Home Screen itself puts under
/// the wallpaper while it loads.
struct HomeWindowBackground: UIViewRepresentable {
    /// The wallpaper to show, or nil while it loads.
    let image: UIImage?
    /// Whether Dark Mode dims the wallpaper, as the Home Screen dims it.
    let isDimmed: Bool

    func makeUIView(context: Context) -> BackgroundView {
        let view = BackgroundView()
        view.isUserInteractionEnabled = false
        view.image = image
        view.isDimmed = isDimmed
        return view
    }

    func updateUIView(_ view: BackgroundView, context: Context) {
        view.image = image
        view.isDimmed = isDimmed
    }

    /// An empty view that keeps a wallpaper picture at the back of the
    /// window it's in.
    final class BackgroundView: UIView {
        var image: UIImage? {
            didSet {
                if image !== oldValue {
                    apply()
                }
            }
        }
        var isDimmed = false {
            didSet {
                if isDimmed != oldValue {
                    apply()
                }
            }
        }

        private var picture: UIImageView?
        private var dimming: UIView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        private func apply() {
            guard let window else {
                return
            }
            window.backgroundColor = .black
            let picture = self.picture ?? makePicture(in: window)
            picture.image = image
            let dimming = self.dimming ?? makeDimming(over: picture)
            dimming.alpha = isDimmed ? HomeDesign.wallpaperDimming : 0
        }

        /// The picture at the very back of the window, filling it, made
        /// once and kept there.
        private func makePicture(in window: UIWindow) -> UIImageView {
            let picture = UIImageView()
            picture.contentMode = .scaleAspectFill
            picture.clipsToBounds = true
            picture.backgroundColor = .black
            picture.frame = window.bounds
            picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            picture.isUserInteractionEnabled = false
            window.insertSubview(picture, at: 0)
            self.picture = picture
            return picture
        }

        /// The black over the picture that dims it in Dark Mode, as the
        /// Home Screen dims its wallpaper.
        private func makeDimming(over picture: UIImageView) -> UIView {
            let dimming = UIView()
            dimming.backgroundColor = .black
            dimming.frame = picture.bounds
            dimming.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            dimming.isUserInteractionEnabled = false
            picture.addSubview(dimming)
            self.dimming = dimming
            return dimming
        }
    }
}
