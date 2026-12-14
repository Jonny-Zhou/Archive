//
//  HomeSourcesArtwork.swift
//  LiveContainerSwiftUI
//

import SwiftUI
import UIKit

/// The Sources icon: the detailed tools "A" Jonny settled on
/// (2.0.0.40) — a pencil and a paintbrush crossed over a
/// ruler on a blueprint-blue tile, and on black with the
/// dark icons, the tools keeping their colors. It follows
/// the desktop's dark-icon appearance switch like the
/// Settings icon. The artwork ships as the
/// SourcesIconLight / SourcesIconDark imagesets; should an
/// image ever go missing, the plain drawn "A" below stands
/// in rather than a blank tile.
struct HomeSourcesArtwork: View {
    /// The icon's width and height.
    let size: Double
    /// The icon's corner radius.
    let cornerRadius: Double

    @Environment(\.prefersDarkAppIcons) private var isDark

    var body: some View {
        artwork
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: cornerRadius))
            .homeIconRim(cornerRadius: cornerRadius)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var artwork: some View {
        if let image = Self.image(dark: isDark) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            drawnIcon
        }
    }

    /// The settled artwork, decoded once. The imagesets are
    /// loose PNGs in the Linux build and catalog images in
    /// Xcode's; `UIImage(named:)` finds either.
    private static func image(dark: Bool) -> UIImage? {
        if dark {
            if darkImage == nil {
                darkImage = UIImage(named: "SourcesIconDark")?.preparingForDisplay()
            }
            return darkImage
        }
        if lightImage == nil {
            lightImage = UIImage(named: "SourcesIconLight")?.preparingForDisplay()
        }
        return lightImage
    }

    private static var lightImage: UIImage?
    private static var darkImage: UIImage?

    /// The fallback "A", stroked on its tile: white on App
    /// Store blue in the light, deep navy nearing black
    /// with the dark icons.
    private var drawnIcon: some View {
        Canvas { context, canvasSize in
            let side = canvasSize.width
            let stroke = StrokeStyle(lineWidth: side * 0.088, lineCap: .round, lineJoin: .round)
            let glyph = isDark
                ? Gradient(colors: [Color(white: 0.96), Color(white: 0.85)])
                : Gradient(colors: [Color(white: 1), Color(white: 0.92)])
            let shading = GraphicsContext.Shading.linearGradient(
                glyph,
                startPoint: CGPoint(x: side / 2, y: side * 0.28),
                endPoint: CGPoint(x: side / 2, y: side * 0.74)
            )
            context.stroke(Self.leftStroke(side: side), with: shading, style: stroke)
            context.stroke(Self.rightStroke(side: side), with: shading, style: stroke)
            context.stroke(Self.crossbar(side: side), with: shading, style: stroke)
        }
        .background(LinearGradient(colors: tile, startPoint: .top, endPoint: .bottom))
    }

    private var tile: [Color] {
        isDark
            ? [Color(red: 0.10, green: 0.14, blue: 0.24), Color(red: 0.03, green: 0.04, blue: 0.09)]
            : [Color(red: 0.12, green: 0.66, blue: 0.96), Color(red: 0.05, green: 0.41, blue: 0.90)]
    }

    /// The A's left stroke, from its foot up to the apex.
    private static func leftStroke(side: Double) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: side * 0.305, y: side * 0.73))
        path.addLine(to: CGPoint(x: side * 0.5, y: side * 0.28))
        return path
    }

    /// The A's right stroke, from the apex down to its foot.
    private static func rightStroke(side: Double) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: side * 0.5, y: side * 0.28))
        path.addLine(to: CGPoint(x: side * 0.695, y: side * 0.73))
        return path
    }

    /// The A's crossbar, joining the two strokes below the middle.
    private static func crossbar(side: Double) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: side * 0.385, y: side * 0.575))
        path.addLine(to: CGPoint(x: side * 0.615, y: side * 0.575))
        return path
    }
}
