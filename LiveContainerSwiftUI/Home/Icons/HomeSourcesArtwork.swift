//
//  HomeSourcesArtwork.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// zContainer's Sources icon, drawn in the style of a storefront: a white
/// shop with a scalloped awning on a blue tile, its door open dark and its
/// window lit, deepening with the dark icons as apps' icons do. It stands
/// in until Sources gets artwork of its own.
struct HomeSourcesArtwork: View {
    /// The icon's width and height.
    let size: Double
    /// The icon's corner radius.
    let cornerRadius: Double

    @Environment(\.prefersDarkAppIcons) private var isDark

    var body: some View {
        drawnIcon
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: cornerRadius))
            .homeIconRim(cornerRadius: cornerRadius)
            .accessibilityHidden(true)
    }

    /// The storefront, drawn on its tile.
    private var drawnIcon: some View {
        Canvas { context, canvasSize in
            let side = canvasSize.width
            let glyph = isDark
                ? Gradient(colors: [Color(white: 0.92), Color(white: 0.78)])
                : Gradient(colors: [Color(white: 1), Color(white: 0.88)])
            let top = CGPoint(x: side / 2, y: side * 0.2)
            let bottom = CGPoint(x: side / 2, y: side * 0.8)

            context.fill(Self.awning(side: side), with: .linearGradient(glyph, startPoint: top, endPoint: bottom))
            context.fill(Self.shop(side: side), with: .linearGradient(glyph, startPoint: top, endPoint: bottom))
            context.fill(Self.window(side: side), with: .color(windowColor))
            context.fill(Self.door(side: side), with: .color(doorColor))
            context.fill(Self.knob(side: side), with: .color(Color(white: isDark ? 0.85 : 1)))
        }
        .background(LinearGradient(colors: tile, startPoint: .top, endPoint: .bottom))
    }

    /// The tile's colors, from top to bottom.
    private var tile: [Color] {
        isDark
            ? [Color(red: 0.05, green: 0.24, blue: 0.57), Color(red: 0.02, green: 0.11, blue: 0.33)]
            : [Color(red: 0.11, green: 0.61, blue: 0.94), Color(red: 0.04, green: 0.36, blue: 0.86)]
    }

    /// The open door's color.
    private var doorColor: Color {
        isDark ? Color(red: 0.02, green: 0.09, blue: 0.26) : Color(red: 0.04, green: 0.23, blue: 0.55)
    }

    /// The window's color.
    private var windowColor: Color {
        isDark ? Color(red: 0.16, green: 0.42, blue: 0.78) : Color(red: 0.35, green: 0.65, blue: 0.95)
    }

    /// The awning: a band across the shop's top, wider than the shop, its
    /// lower edge a row of scallops.
    private static func awning(side: Double) -> Path {
        let left = side * 0.17
        let right = side * 0.83
        let top = side * 0.23
        let bottom = side * 0.36
        let corner = side * 0.045
        var path = Path()
        path.move(to: CGPoint(x: left + corner, y: top))
        path.addLine(to: CGPoint(x: right - corner, y: top))
        path.addQuadCurve(to: CGPoint(x: right, y: top + corner), control: CGPoint(x: right, y: top))
        path.addLine(to: CGPoint(x: right, y: bottom))
        let scallops = 4
        let radius = (right - left) / Double(scallops) / 2
        for scallop in 0..<scallops {
            let center = CGPoint(x: right - radius - Double(scallop) * radius * 2, y: bottom)
            path.addArc(center: center, radius: radius, startAngle: .zero, endAngle: .radians(.pi), clockwise: true)
        }
        path.addLine(to: CGPoint(x: left, y: top + corner))
        path.addQuadCurve(to: CGPoint(x: left + corner, y: top), control: CGPoint(x: left, y: top))
        path.closeSubpath()
        return path
    }

    /// The shop under the awning, its lower corners rounded.
    private static func shop(side: Double) -> Path {
        let left = side * 0.24
        let right = side * 0.76
        let top = side * 0.4
        let bottom = side * 0.77
        let corner = side * 0.03
        var path = Path()
        path.move(to: CGPoint(x: left, y: top))
        path.addLine(to: CGPoint(x: right, y: top))
        path.addLine(to: CGPoint(x: right, y: bottom - corner))
        path.addQuadCurve(to: CGPoint(x: right - corner, y: bottom), control: CGPoint(x: right, y: bottom))
        path.addLine(to: CGPoint(x: left + corner, y: bottom))
        path.addQuadCurve(to: CGPoint(x: left, y: bottom - corner), control: CGPoint(x: left, y: bottom))
        path.closeSubpath()
        return path
    }

    /// The shop's window, beside the door.
    private static func window(side: Double) -> Path {
        Path(roundedRect: CGRect(x: side * 0.29, y: side * 0.5, width: side * 0.11, height: side * 0.14),
             cornerRadius: side * 0.02)
    }

    /// The shop's door, arched at the top and open to the shop's floor.
    private static func door(side: Double) -> Path {
        let left = side * 0.455
        let right = side * 0.585
        let top = side * 0.55
        let bottom = side * 0.77
        let radius = (right - left) / 2
        var path = Path()
        path.move(to: CGPoint(x: left, y: bottom))
        path.addLine(to: CGPoint(x: left, y: top + radius))
        path.addArc(center: CGPoint(x: left + radius, y: top + radius), radius: radius,
                    startAngle: .radians(.pi), endAngle: .zero, clockwise: true)
        path.addLine(to: CGPoint(x: right, y: bottom))
        path.closeSubpath()
        return path
    }

    /// The door's knob.
    private static func knob(side: Double) -> Path {
        let radius = side * 0.013
        let center = CGPoint(x: side * 0.555, y: side * 0.665)
        return Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
}
