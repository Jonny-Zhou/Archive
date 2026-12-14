//
//  LCSourceAppBanner.swift
//  LiveContainerSwiftUI
//
//  Split out of LCAltStoreSourcesView.swift (2026-11-26 refactor,
//  stage 4: pure move). The old per-source section header that
//  shared this file was deleted the same evening, when the
//  sources segment switched to filter chips + flat cards
//  (Ann 2026-11-26, second redesign round).
//
//  The card itself is UIKit (Ann 2026-12-11), written the
//  same way as the app-list card (LCAppBanner): one root
//  view owns the background, icon, labels and buttons, and
//  UIContextMenuInteraction sits on that same root view —
//  so a long press anywhere on the card, buttons included,
//  opens the menu, while the buttons keep their own taps.
//  The SwiftUI struct below is only the bridge: it observes
//  the download helper / downloads store and hands the
//  view controller a fresh configuration on every render.
//

import Foundation
import SwiftUI
import UIKit

/// WCAG relative luminance of a color, from its
/// sRGB components linearized per the WCAG 2.x
/// formula. Grayscale colors report through
/// getWhite when getRed declines.
private func lcRelativeLuminance(of color: UIColor) -> CGFloat {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    if !color.getRed(&r, green: &g, blue: &b, alpha: &a) {
        var white: CGFloat = 0
        color.getWhite(&white, alpha: &a)
        r = white; g = white; b = white
    }
    func linearize(_ component: CGFloat) -> CGFloat {
        component <= 0.03928 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
}

/// Black or white text for a solid fill, whichever
/// yields the higher WCAG contrast ratio. The
/// weaker of the two ratios is minimized at
/// luminance ≈ 0.183, where both are ≈ 4.6:1 — so
/// the pick always clears the 4.5:1 bar.
func lcContrastingUIColor(on fill: UIColor) -> UIColor {
    let luminance = lcRelativeLuminance(of: fill)
    let contrastWithWhite = 1.05 / (luminance + 0.05)
    let contrastWithBlack = (luminance + 0.05) / 0.05
    return contrastWithWhite >= contrastWithBlack ? .white : .black
}

func lcContrastingTextColor(on fill: Color) -> Color {
    Color(lcContrastingUIColor(on: UIColor(fill)))
}

/// MM-dd for card metadata (Jonny 2026-12-13: month
/// and day are enough on a card), shared by the list
/// card's date under the icon and the native card's
/// date · size line. Main-thread use only (view
/// rendering), like the per-card formatter it
/// replaces.
private let lcSourceDisplayDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "MM-dd"
    return formatter
}()

/// One source's offer of an app, for merged cards
/// (Jonny 2026-12-13): the same app in several sources
/// shows one card; the detail page switches between
/// these offers.
struct LCSourceAppSourceOption: Identifiable {
    let app: AltStoreSourceApp
    let source: AltStoreSource
    var id: String { "\(source.name)#\(app.id.uuidString)" }
}

/// Detail page for a merged card: a source switcher
/// header over the ordinary detail view, rebuilt per
/// selection so install actions target the chosen
/// source's offer.
struct LCSourceAppDetailSwitcherView: View {
    let options: [LCSourceAppSourceOption]
    let factory: (AltStoreSourceApp, AltStoreSource) -> LCSourceAppDetailView
    @State private var selectedID: String = ""

    private var selected: LCSourceAppSourceOption {
        options.first { $0.id == selectedID } ?? options[0]
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("来源")
                    .font(.subheadline.weight(.semibold))
                Menu {
                    ForEach(options) { option in
                        Button {
                            selectedID = option.id
                        } label: {
                            if option.id == selected.id {
                                Label(optionLabel(option), systemImage: "checkmark")
                            } else {
                                Text(optionLabel(option))
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(optionLabel(selected))
                            .font(.subheadline)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                }
                Spacer()
                Text("\(options.count) 个源")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            factory(selected.app, selected.source)
                .id(selected.id)
        }
        .presentedPageBacking()
    }

    private func optionLabel(_ option: LCSourceAppSourceOption) -> String {
        let version = option.app.latestVersion?.version ?? ""
        return version.isEmpty ? option.source.name : "\(option.source.name) · \(version)"
    }
}

struct LCSourceAppBanner: View {
    let app: AltStoreSourceApp
    let source: AltStoreSource
    /// List mode (Jonny 2026-12-13, revised): true
    /// shows the 2-column list card below; false shows
    /// the native UIKit banner card, upstream's form
    /// unchanged (its own source badge included — the
    /// list card's source capsule is a list-mode
    /// element).
    var listMode: Bool = true
    /// The source's name rides on its own badge line
    /// under the app name — in EVERY list, single-source
    /// browsing included (Ann 2026-11-27: the badge used
    /// to be flat-lists-only because the chip already
    /// named the source, but the chip selection persists
    /// across visits and scrolls away with the content,
    /// leaving badgeless cards that read as a bug; one
    /// rule, no exceptions, won).
    let buttonState: LCSourceAppButtonState
    /// Re-asks for the button state whenever the detail
    /// page renders: the row's own button uses the value
    /// above (the list re-renders often enough), but the
    /// pushed detail page would otherwise keep the state
    /// from the moment it was opened.
    let liveState: () -> LCSourceAppButtonState
    /// The installed copy's version, for the card's
    /// "installed→latest" version line.
    var installedVersion: String? = nil
    let action: () -> Void
    let copyAction: () -> Void
    /// Long-press "SideStore 签名安装" (Ann 2026-12-12):
    /// nil when the latest version has no download URL,
    /// same condition as the copy button.
    let sideStoreInstallAction: (() -> Void)?
    let ignoreAction: (() -> Void)?
    /// Lifts this version's ignore (Ann 2026-11-27);
    /// offered exactly when ignoreAction is not.
    let unignoreAction: (() -> Void)?
    let installVersionAction: (AltStoreSourceAppVersion) -> Void
    /// Merged-card plumbing (Jonny 2026-12-13): every
    /// source offering this app, representative first,
    /// plus a factory rebuilding the detail page per
    /// offer. Card layout does not read these.
    var sourceOptions: [LCSourceAppSourceOption] = []
    var detailFactory: ((AltStoreSourceApp, AltStoreSource) -> LCSourceAppDetailView)? = nil

    @AppStorage("dynamicColors") private var dynamicColors = true
    @EnvironmentObject private var downloadHelper: DownloadHelper
    @ObservedObject private var store = LCDownloadStore.shared
    @ObservedObject private var iconCache = SourceIconCache.shared
    @State private var showDetail = false
    /// The icon main-hue color once this card's icon
    /// has loaded, tagged with the URL it came from
    /// so a recycled card never wears the previous
    /// app's tint.
    @State private var loadedIconColor: Color?
    @State private var loadedIconColorURL: URL?

    /// The card's tint family (Jonny 2026-12-13
    /// color unification): the icon's main-hue color,
    /// extracted with the App page card's recipe (see
    /// LCSourceIconColor), so source cards and App
    /// cards tint their glass from the same source.
    /// Until the icon arrives — or when it fails —
    /// the old MD5 card color stands in, so the card
    /// always has a tint and never waits on the
    /// network. The glass tint reads this even with
    /// dynamic colors off, matching the App card,
    /// whose glass tint ignores that toggle too.
    private var iconTintColor: Color {
        if loadedIconColorURL == app.iconURL, let loadedIconColor {
            return loadedIconColor
        }
        if let cached = LCSourceIconColor.cachedColor(for: app.iconURL) {
            return Color(cached)
        }
        return app.lcCardColor
    }

    private var primaryColor: Color {
        guard dynamicColors else { return Color("FontColor") }
        return iconTintColor
    }

    /// The kept package for the version this button would
    /// install (cloud button). The Ignored button is a
    /// toggle, not an install path: it must not be
    /// pre-empted by the cloud button (Ann 2026-11-27).
    private var storedPackageURL: URL? {
        guard buttonState == .get || buttonState == .update,
              let version = app.latestVersion?.version,
              let package = store.packages.first(where: {
                  $0.isComplete && $0.bundleID == app.bundleIdentifier && $0.version == version
              }) else { return nil }
        return store.fileURL(for: package)
    }

    private var configuration: LCSourceBannerConfiguration {
        let phase = downloadHelper.sourceInstallStates[app.bundleIdentifier]
        return LCSourceBannerConfiguration(
            app: app,
            source: source,
            buttonState: buttonState,
            installedVersion: installedVersion,
            dynamicColors: dynamicColors,
            primaryColor: UIColor(primaryColor),
            iconColor: UIColor(iconTintColor),
            textColor: UIColor.label.withAlphaComponent(0.85),
            phase: phase,
            statusText: phase.map {
                lcSourceInstallStatusText(phase: $0, bundleID: app.bundleIdentifier, helper: downloadHelper)
            },
            downloadProgress: downloadHelper.downloadProgress,
            isPaused: downloadHelper.isPaused,
            isActiveHere: phase == .downloading && downloadHelper.activeSourceBundleID == app.bundleIdentifier,
            storedPackageURL: storedPackageURL,
            iconRetryGeneration: iconCache.retryGeneration,
            downloadHelper: downloadHelper,
            action: action,
            copyAction: copyAction,
            sideStoreInstallAction: sideStoreInstallAction,
            ignoreAction: ignoreAction,
            unignoreAction: unignoreAction,
            onTap: { showDetail = true }
        )
    }

    var body: some View {
        // List mode shows the 2-column grid card;
        // native mode shows the original UIKit banner
        // card below, upstream's form (Jonny
        // 2026-12-13, revised).
        Group {
            if listMode {
                listCard
            } else {
                LCSourceAppBannerRepresentable(configuration: configuration)
            }
        }
        .background {
            NavigationLink(isActive: $showDetail) {
                if sourceOptions.count > 1, let detailFactory {
                    LCSourceAppDetailSwitcherView(options: sourceOptions, factory: detailFactory)
                } else {
                    LCSourceAppDetailView(
                        app: app,
                        source: source,
                        stateProvider: liveState,
                        action: action,
                        copyAction: copyAction,
                        installVersionAction: installVersionAction
                    )
                }
            } label: {
                EmptyView()
            }
            .hidden()
        }
        // Extract the icon tint through the same load
        // the icon view runs (shared in-flight task,
        // retry generation included): the color lands
        // with the icon instead of a beat behind it.
        .task(id: SourceIconView.LoadID(url: app.iconURL, generation: iconCache.retryGeneration)) {
            if let color = await LCSourceIconColor.color(for: app.iconURL) {
                loadedIconColor = Color(color)
                loadedIconColorURL = app.iconURL
            }
        }
    }

    // MARK: - List-mode card

    /// The 2-column grid card (Jonny 2026-12-13).
    ///
    /// Outer frame copied from the App page's
    /// 2-column list card (LCAppBannerRootView), so
    /// the two card families match on screen: 22pt
    /// continuous corner, 14pt horizontal padding,
    /// 52pt icon with a 16pt continuous corner,
    /// 10pt between the icon column and the text
    /// column, regular glass tinted 0.12 with the
    /// icon's main-hue color. The grids outside
    /// already match too (12pt column and row
    /// spacing, 16pt page padding on both pages).
    ///
    /// The information hierarchy (Jonny
    /// 2026-12-13, #64 follow-up): the left column
    /// is the icon with the version under it; the
    /// right column is name with the beta badge
    /// after it, the date · size line (the install
    /// status while a job runs), the source
    /// capsule under that, left-aligned with the
    /// name, and the install capsule resting in
    /// the bottom-right corner. No copy-link
    /// button on the card any more (the long-press
    /// menu keeps the action). Every type size is
    /// fixed across cards — nothing shrink-fits
    /// (Jonny's baseline: same sizes on every
    /// card, long versions core-trimmed instead).
    /// The card is 114pt tall and fixed, so the
    /// lazy grid still computes row offsets
    /// arithmetically instead of measuring cards,
    /// which is what keeps a 23k-card mode swap
    /// fast. The install control is the same
    /// LCSourceInstallButton the detail page
    /// uses, so ring / cloud / capsule behavior
    /// is unchanged.
    /// The list card's fixed-size metrics, chosen
    /// by the width the grid actually gave the
    /// card (Jonny 2026-12-13, #60 follow-up).
    /// The card's row is built from fixed widths
    /// (icon column, install pill), and a frame
    /// cannot shrink below its content's minimum
    /// — at the old fixed sizes the row's minimum
    /// beat the column width and cards drew wider
    /// than their cells, overlapping their
    /// neighbours. Each tier's sizes sum to less
    /// than the column widths it serves, so the
    /// content always fits its cell. The #65
    /// follow-up loosened the card (Jonny: the
    /// contents sat cramped and top-heavy):
    /// every tier's icon grew 4pt, the card
    /// gained height, the icon column rests a
    /// little below centre, and the install
    /// pill lifted off the bottom edge so the
    /// two columns end on roughly one line.
    /// The text column's width is carried too:
    /// the source capsule may grow to fill it
    /// (full source names show whole) and
    /// truncates only past it.
    private struct ListCardMetrics {
        let hPadding: CGFloat
        let iconSize: CGFloat
        let columnWidth: CGFloat
        let columnSpacing: CGFloat
        let installWidth: CGFloat
        let iconTopOffset: CGFloat
        let textColumnWidth: CGFloat
        /// How wide the version line under the
        /// icon may draw. It stays centred on
        /// the icon's centre line but may reach
        /// past the icon column — right up to
        /// the install pill's left edge (minus
        /// a gap), left to near the card edge —
        /// so an arrow version (旧→新) shows
        /// whole instead of truncating inside
        /// the column (Jonny 2026-12-13, #66
        /// follow-up: "3.1.3→3…" hid the new
        /// version). The version line's row is
        /// empty space on the right below the
        /// source capsule, so the wider line
        /// never collides with other content.
        let versionWidth: CGFloat

        init(cardWidth: CGFloat) {
            if cardWidth >= 194 {
                hPadding = 14; iconSize = 56; columnWidth = 68
                columnSpacing = 10; installWidth = 72
                iconTopOffset = 12
            } else if cardWidth >= 150 {
                hPadding = 10; iconSize = 48; columnWidth = 56
                columnSpacing = 8; installWidth = 62
                iconTopOffset = 16
            } else {
                hPadding = 8; iconSize = 40; columnWidth = 48
                columnSpacing = 6; installWidth = 54
                iconTopOffset = 20
            }
            textColumnWidth = max(cardWidth - 2 * hPadding - columnWidth - columnSpacing, installWidth)
            let iconCentre = hPadding + columnWidth / 2
            // The install pill is centred in the
            // text column (Jonny 2026-12-13, #67
            // follow-up: red-ellipse target under
            // the source capsule), so its left
            // edge sits at the column's centre
            // minus half the pill width.
            let textColumnLeft = hPadding + columnWidth + columnSpacing
            // −2: pill nudged 2pt left of column
            // centre (Jonny 2026-12-13, #73
            // follow-up; small enough not to
            // crowd the version line).
            let pillLeft = textColumnLeft + (textColumnWidth - installWidth) / 2 - 2
            let rightHalf = pillLeft - iconCentre - 6
            let leftHalf = iconCentre - 4
            versionWidth = max(columnWidth, 2 * min(leftHalf, rightHalf))
        }

        var iconCorner: CGFloat { iconSize * 0.3 }
    }

    private var listCard: some View {
        GeometryReader { proxy in
            let metrics = ListCardMetrics(cardWidth: proxy.size.width)
            HStack(alignment: .top, spacing: metrics.columnSpacing) {
                // Fixed-width column: the icon and
                // the version under it share one
                // centre line on every card. The
                // version line is an overlay on the
                // column's reserved bottom row, so
                // it may draw wider than the column
                // (metrics.versionWidth) without
                // pushing the text column: an arrow
                // version (旧→新) shows whole,
                // reaching right toward the install
                // pill over the empty space below
                // the source capsule. Arrow versions
                // set one size smaller and may
                // shrink a little further rather
                // than truncate — the new version
                // must stay readable (Jonny
                // 2026-12-13, #66 follow-up).
                VStack(spacing: 6) {
                    SourceIconView(url: app.iconURL)
                        .frame(width: metrics.iconSize, height: metrics.iconSize)
                        .clipShape(RoundedRectangle(cornerRadius: metrics.iconCorner, style: .continuous))
                    Color.clear.frame(height: 13)
                }
                .frame(width: metrics.columnWidth)
                .overlay(alignment: .bottom) {
                    if let version = versionUnderIconText {
                        let isArrow = version.contains("→")
                        Text(version)
                            .font(.system(size: isArrow ? 10 : 11, weight: .semibold))
                            .foregroundStyle(Color.primary.opacity(0.85))
                            .lineLimit(1)
                            .minimumScaleFactor(isArrow ? 0.75 : 1)
                            .frame(width: metrics.versionWidth, alignment: .center)
                            .frame(height: 13)
                    }
                }
                // The icon column rests a little
                // below centre instead of hugging
                // the top edge (Jonny 2026-12-13,
                // #65 follow-up); the version
                // rides down with the icon.
                .padding(.top, metrics.iconTopOffset)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        nameText
                        if app.isBeta {
                            betaBadge
                        }
                    }
                    dateSizeLine
                    sourceCapsule(maxWidth: metrics.textColumnWidth)
                        .padding(.top, 3)
                    Spacer(minLength: 6)
                }
                // The install capsule is centred in
                // the text column, under the source
                // capsule (Jonny 2026-12-13, #67
                // follow-up: red-ellipse target).
                // It is an overlay rather than a
                // stack item with bottom padding:
                // the column's content is taller
                // than the card, so stack padding
                // was squeezed out and the pill
                // stayed glued to the bottom edge
                // no matter the padding (#68/#69
                // follow-up). Card height is back
                // to 114 (Jonny 2026-12-13, #70
                // follow-up: the taller card looked
                // wrong); the 3pt overlay inset
                // puts the pill 13pt above the
                // card's bottom edge — 3pt lower
                // than the #70 position he saw.
                .overlay(alignment: .bottom) {
                    LCSourceInstallButton(app: app, buttonState: buttonState, tint: primaryColor, compact: true, compactWidth: metrics.installWidth, action: action)
                        .padding(.bottom, 3)
                        // Jonny 2026-12-13, #71/#73
                        // follow-ups: 5pt down, 2pt
                        // left from the #71 spot.
                        .offset(x: -2, y: 5)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, metrics.hPadding)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .frame(height: 114)
        .background { listCardBackground }
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onTapGesture { showDetail = true }
        .contextMenu { listCardMenuItems }
    }

    /// The native card's beta badge, SwiftUI form:
    /// same judgement (app.isBeta), same orange
    /// heavy-caps treatment as LCSourceBannerRootView.
    private var betaBadge: some View {
        Text("lc.sources.badge.beta".loc.uppercased())
            .font(.system(size: 9, weight: .heavy))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.orange))
            .layoutPriority(1)
    }

    /// Date · size, or the install status while a
    /// job for this app is in the pipeline — the
    /// native card's status line, same text source.
    @ViewBuilder
    private var dateSizeLine: some View {
        let text = dateSizeLineText
        if !text.isEmpty {
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.85))
                .lineLimit(1)
        }
    }

    private var dateSizeLineText: String {
        if let phase = downloadHelper.sourceInstallStates[app.bundleIdentifier] {
            return lcSourceInstallStatusText(phase: phase, bundleID: app.bundleIdentifier, helper: downloadHelper)
        }
        return LCSourceBannerRootView.dateSizeText(app: app)
    }

    /// The version under the icon (Jonny
    /// 2026-12-13, #64 follow-up: it moved from
    /// under the install button to the icon
    /// column): "installed→latest" while an
    /// update waits, otherwise the latest
    /// version the source states — both
    /// core-trimmed (#57). The arrow keys off
    /// the button state, the same judgement
    /// that shows 更新， so the two can never
    /// disagree (the old lcIsVersion re-check
    /// could hide the arrow under a visible
    /// 更新 button).
    private var versionUnderIconText: String? {
        if let installedVersion, let latest = app.latestVersion,
           buttonState == .update || buttonState == .ignored
               || lcIsVersion(latest.version, newerThan: installedVersion) {
            return "\(lcCoreVersion(installedVersion))→\(lcCoreVersion(latest.version))"
        }
        return app.displayVersion.map(lcCoreVersion)
    }

    /// The source capsule: the source's own badge
    /// color as a solid fill (the UIKit banner badge's
    /// treatment), width following the text. The
    /// name is lcShortName — the source's fuller
    /// name （热门软件合集 / 91Sign官方源 /
    /// 聚合自签源， Jonny 2026-12-13, #65
    /// follow-up) — and the capsule may grow
    /// to the text column's full width to show
    /// it whole, truncating only on cards too
    /// narrow for it.
    ///
    /// Text color (Jonny 2026-12-13, device feedback:
    /// unreadable): black or white, whichever gives
    /// the higher WCAG contrast ratio against the
    /// fill. The first cut used Shared's
    /// readableTextColor(), which does not return
    /// black or white at all — it mixes the fill 50%
    /// toward the system background and shifts its
    /// brightness by 0.4, so saturated badge colors
    /// produced washed-out same-hue text at roughly
    /// 2:1 contrast. The WCAG pick guarantees at
    /// least ~4.6:1 on any fill. No stroke around
    /// the capsule (Jonny 2026-12-13: the hairline
    /// added against busy wallpaper read as an ugly
    /// outline on device).
    private func sourceCapsule(maxWidth: CGFloat) -> some View {
        let fill = source.badgeColor ?? Color.primary
        let textColor = lcContrastingTextColor(on: fill)
        return Text(source.lcShortName)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(textColor)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(fill))
            .frame(maxWidth: maxWidth, alignment: .leading)
    }

    /// The App card's name size (14 semibold).
    /// Fixed, never shrink-fitted (Jonny
    /// 2026-12-13, #57 baseline: every card's
    /// type the same size; long names truncate).
    private var nameText: some View {
        Text(app.name)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
    }

    /// Icon-tinted Liquid Glass, the App page list
    /// cards' treatment: regular glass, 0.12 tint
    /// of the icon main-hue color (the tint ignores
    /// the dynamic-colors toggle, as the App card's
    /// does) under the thinner card frost — cards
    /// let more wallpaper through than the settings
    /// slabs do (Jonny 2026-12-13, #64 follow-up).
    /// Below iOS 26 (or with glass switched off)
    /// the App card's fallback stands in: a
    /// lighter tint fill, or the flat banner color
    /// with dynamic colors off.
    @ViewBuilder
    private var listCardBackground: some View {
        if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
            Color.clear
                .glassEffect(.regular.tint(iconTintColor.opacity(0.12)), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay { LCCardFrostOverlay(shape: RoundedRectangle(cornerRadius: 22, style: .continuous)) }
        } else {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(dynamicColors ? primaryColor.opacity(0.35) : Color("AppBannerBG"))
        }
    }

    /// The banner card's long-press menu, SwiftUI form:
    /// same items, plus the copy-link action the banner
    /// carries as its own button.
    @ViewBuilder
    private var listCardMenuItems: some View {
        Button {
            showDetail = true
        } label: {
            Label("lc.sources.detail".loc, systemImage: "info.circle")
        }
        if app.latestVersion?.downloadURL != nil {
            Button {
                copyAction()
            } label: {
                Label("lc.sources.detail.copyDownloadURL".loc, systemImage: "doc.on.doc")
            }
        }
        if let sideStoreInstallAction {
            Button {
                sideStoreInstallAction()
            } label: {
                Label("lc.sources.action.sideStoreInstall".loc, systemImage: "square.and.arrow.down")
            }
        }
        if let phase = downloadHelper.sourceInstallStates[app.bundleIdentifier] {
            if phase == .queued {
                Button {
                    NotificationCenter.default.post(name: NSNotification.InstallPrioritizeJobNotification, object: app.bundleIdentifier)
                } label: {
                    Label("lc.sources.action.prioritize".loc, systemImage: "arrow.up.to.line")
                }
            }
            if phase == .queued || phase == .downloading {
                Button(role: .destructive) {
                    let bundleID = app.bundleIdentifier
                    lcConfirmCancelDownload {
                        NotificationCenter.default.post(name: NSNotification.InstallCancelJobNotification, object: bundleID)
                    }
                } label: {
                    Label("lc.sources.action.cancelDownload".loc, systemImage: "xmark.circle")
                }
            }
        }
        if let ignoreAction {
            Button {
                ignoreAction()
            } label: {
                Label("lc.sources.ignoreVersion".loc, systemImage: "bell.slash")
            }
        }
        if let unignoreAction {
            Button {
                unignoreAction()
            } label: {
                Label("lc.sources.action.unignore".loc, systemImage: "bell")
            }
        }
    }
}

private struct LCSourceAppBannerRepresentable: UIViewControllerRepresentable {
    let configuration: LCSourceBannerConfiguration

    func makeUIViewController(context: Context) -> LCSourceBannerViewController {
        LCSourceBannerViewController(configuration: configuration)
    }

    func updateUIViewController(_ uiViewController: LCSourceBannerViewController, context: Context) {
        uiViewController.update(configuration: configuration)
    }

    @available(iOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: LCSourceBannerViewController, context: Context) -> CGSize? {
        guard let width = proposal.width else {
            return nil
        }
        return CGSize(width: width, height: LCSourceBannerRootView.bannerHeight(app: configuration.app))
    }
}

struct LCSourceBannerConfiguration {
    let app: AltStoreSourceApp
    let source: AltStoreSource
    let buttonState: LCSourceAppButtonState
    /// The installed copy's version, for the
    /// "installed→latest" version label while an
    /// update waits (the list card's rule).
    var installedVersion: String? = nil
    let dynamicColors: Bool
    var primaryColor: UIColor
    /// The icon main-hue tint (MD5 fallback until
    /// the icon lands): the glass wears this even
    /// with dynamic colors off, matching the App
    /// card, whose glass tint ignores that toggle.
    var iconColor: UIColor
    var textColor: UIColor
    let phase: LCSourceInstallPhase?
    let statusText: String?
    let downloadProgress: Float
    let isPaused: Bool
    let isActiveHere: Bool
    let storedPackageURL: URL?
    let iconRetryGeneration: Int
    let downloadHelper: DownloadHelper
    let action: () -> Void
    let copyAction: () -> Void
    let sideStoreInstallAction: (() -> Void)?
    let ignoreAction: (() -> Void)?
    let unignoreAction: (() -> Void)?
    let onTap: () -> Void

    /// The same configuration wearing a freshly
    /// extracted icon color: the glass tint always
    /// follows the icon, and with dynamic colors on
    /// the primary (fills, button) follows too.
    /// Text color no longer derives from the tint
    /// (Jonny 2026-12-13, #57): the shifted
    /// readable color washed out over glass, so
    /// the status and subtitle lines ride at label
    /// alphas over the frosted glass, like the
    /// list card's.
    func withIconColor(_ color: UIColor) -> LCSourceBannerConfiguration {
        var copy = self
        copy.iconColor = color
        if dynamicColors {
            copy.primaryColor = color
        }
        return copy
    }
}

final class LCSourceBannerViewController: UIViewController, UIContextMenuInteractionDelegate, UIGestureRecognizerDelegate {
    private let bannerView = LCSourceBannerRootView()
    private var configuration: LCSourceBannerConfiguration
    private var copied = false
    private var copiedResetWork: DispatchWorkItem?
    private var iconTask: Task<Void, Never>?
    private var loadedIconURL: URL?
    private var loadedIconGeneration = -1
    /// The icon main-hue color extracted from the
    /// icon this controller loaded itself, tagged
    /// with its URL. The SwiftUI side extracts too
    /// (same cache), but the card must not depend on
    /// a SwiftUI render landing after the icon does.
    private var extractedIconColor: UIColor?
    private var extractedIconColorURL: URL?

    /// The configuration the card actually wears:
    /// the SwiftUI-supplied one, re-tinted with the
    /// extracted icon color when this controller has
    /// one for the current icon.
    private var effectiveConfiguration: LCSourceBannerConfiguration {
        guard extractedIconColorURL == configuration.app.iconURL,
              let extractedIconColor else { return configuration }
        return configuration.withIconColor(extractedIconColor)
    }

    init(configuration: LCSourceBannerConfiguration) {
        self.configuration = configuration
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = bannerView
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        bannerView.copyButton.addTarget(self, action: #selector(copyButtonTapped), for: .touchUpInside)
        bannerView.installControl.addTarget(self, action: #selector(installControlTapped), for: .touchUpInside)
        // Same writing as the app-list card: the interaction
        // sits on the card root, above the buttons in the
        // same layer — long-press anywhere opens the menu,
        // buttons still take their taps.
        bannerView.addInteraction(UIContextMenuInteraction(delegate: self))

        let tap = UITapGestureRecognizer(target: self, action: #selector(cardTapped))
        tap.delegate = self
        bannerView.addGestureRecognizer(tap)

        refreshView()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection == nil || traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            refreshView()
        }
    }

    deinit {
        iconTask?.cancel()
        copiedResetWork?.cancel()
    }

    func update(configuration: LCSourceBannerConfiguration) {
        loadViewIfNeeded()
        self.configuration = configuration
        refreshView()
    }

    private func refreshView() {
        preferredContentSize = CGSize(width: 0, height: LCSourceBannerRootView.bannerHeight(app: configuration.app))
        // Pick up a tint another card already
        // extracted for this icon (same app listed
        // by two sources) instead of waiting for
        // this card's own load to finish.
        if extractedIconColorURL != configuration.app.iconURL {
            extractedIconColor = LCSourceIconColor.cachedColor(for: configuration.app.iconURL)
            extractedIconColorURL = configuration.app.iconURL
        }
        bannerView.update(configuration: effectiveConfiguration, copied: copied)
        loadIconIfNeeded()
    }

    /// Icon through the same cache the SwiftUI icon view
    /// used; a retry-generation bump re-runs the load for
    /// the same URL, keeping the old image up until the
    /// new one lands so manual refresh does not blink
    /// every visible icon to the placeholder.
    private func loadIconIfNeeded() {
        let url = configuration.app.iconURL
        guard url != loadedIconURL || configuration.iconRetryGeneration != loadedIconGeneration else { return }
        let urlChanged = url != loadedIconURL
        loadedIconURL = url
        loadedIconGeneration = configuration.iconRetryGeneration
        iconTask?.cancel()
        if urlChanged {
            bannerView.iconImageView.image = UIImage(named: "DefaultIcon")
        }
        guard let url else { return }
        iconTask = Task { [weak self] in
            let image = await SourceIconCache.shared.image(for: url, maxPixelSize: 192)
            guard !Task.isCancelled, let self, self.loadedIconURL == url else { return }
            await MainActor.run {
                self.bannerView.iconImageView.image = image ?? UIImage(named: "DefaultIcon")
                // The tint lands with the icon: extract
                // from the image just set and re-wear
                // the card in its color.
                if let image, let color = LCSourceIconColor.extract(from: image, for: url) {
                    self.extractedIconColor = color
                    self.extractedIconColorURL = url
                    self.bannerView.update(configuration: self.effectiveConfiguration, copied: self.copied)
                }
            }
        }
    }

    @objc private func cardTapped() {
        configuration.onTap()
    }

    /// Taps on the buttons belong to the buttons; taps
    /// anywhere else on the card open the detail page.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var touchedView = touch.view
        while let current = touchedView {
            if current is UIControl {
                return false
            }
            touchedView = current.superview
        }
        return true
    }

    @objc private func copyButtonTapped() {
        configuration.copyAction()
        copied = true
        bannerView.update(configuration: effectiveConfiguration, copied: copied)
        copiedResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.copied = false
            self.bannerView.update(configuration: self.effectiveConfiguration, copied: false)
        }
        copiedResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    @objc private func installControlTapped() {
        if let phase = configuration.phase {
            // Only the active download's ring is tappable:
            // pause / resume, App Store style.
            guard phase == .downloading, configuration.isActiveHere else { return }
            if configuration.downloadHelper.isPaused {
                configuration.downloadHelper.resumePausedDownload()
            } else {
                configuration.downloadHelper.pauseDownload()
            }
        } else if let storedPackageURL = configuration.storedPackageURL {
            NotificationCenter.default.post(name: NSNotification.InstallLocalFileNotification, object: storedPackageURL)
        } else {
            configuration.action()
        }
    }

    // MARK: - Context menu

    /// The long-press menu, same items in the same order
    /// as the old SwiftUI contextMenu, built fresh at
    /// long-press time from the current configuration.
    private func makeContextMenu() -> UIMenu {
        let app = configuration.app
        var children: [UIMenuElement] = [
            UIAction(title: "lc.sources.detail".loc,
                     image: UIImage(systemName: "info.circle")) { [weak self] _ in
                self?.configuration.onTap()
            }
        ]
        if let sideStoreInstallAction = configuration.sideStoreInstallAction {
            children.append(UIAction(title: "lc.sources.action.sideStoreInstall".loc,
                                     image: UIImage(systemName: "square.and.arrow.down")) { _ in
                sideStoreInstallAction()
            })
        }
        if let phase = configuration.phase {
            if phase == .queued {
                children.append(UIAction(title: "lc.sources.action.prioritize".loc,
                                         image: UIImage(systemName: "arrow.up.to.line")) { _ in
                    NotificationCenter.default.post(name: NSNotification.InstallPrioritizeJobNotification, object: app.bundleIdentifier)
                })
            }
            if phase == .queued || phase == .downloading {
                children.append(UIAction(title: "lc.sources.action.cancelDownload".loc,
                                         image: UIImage(systemName: "xmark.circle"),
                                         attributes: .destructive) { _ in
                    let bundleID = app.bundleIdentifier
                    lcConfirmCancelDownload {
                        NotificationCenter.default.post(name: NSNotification.InstallCancelJobNotification, object: bundleID)
                    }
                })
            }
        }
        if let ignoreAction = configuration.ignoreAction {
            children.append(UIAction(title: "lc.sources.ignoreVersion".loc,
                                     image: UIImage(systemName: "bell.slash")) { _ in
                ignoreAction()
            })
        }
        if let unignoreAction = configuration.unignoreAction {
            children.append(UIAction(title: "lc.sources.action.unignore".loc,
                                     image: UIImage(systemName: "bell")) { _ in
                unignoreAction()
            })
        }
        return UIMenu(title: "", children: children)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.makeContextMenu()
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        // The card may already be off screen (removed
        // in the same instant the hold began); the
        // targeted preview's container must be in a
        // window or UIKit throws (Ann 2026-12-13).
        guard (view.superview ?? view).window != nil else { return nil }
        // Opaque snapshot preview, same writing as the
        // app-list card (b5d5856 with 5pt added on each
        // side, Ann 2026-12-11): the translucent card lets
        // the system dimming show through.
        let parameters = UIPreviewParameters()
        // Blended, not full color: composite the
        // translucent card background over the system
        // background, same as the app-list card, so
        // the install capsule stays visible
        // (Ann 2026-12-12).
        let cardColor = bannerView.snapshotBackgroundColor
            .lcCompositedOverSystemBackground(traitCollection: traitCollection)
        parameters.backgroundColor = cardColor
        parameters.visiblePath = UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: bannerView.bounds.width + 10, height: bannerView.bounds.height), cornerRadius: 22)
        let renderer = UIGraphicsImageRenderer(bounds: bannerView.bounds)
        let snapshot = renderer.image { _ in
            // System background fill: the translucent
            // card background drawn over it composites
            // to cardColor exactly once.
            UIColor.systemBackground.setFill()
            UIRectFill(bannerView.bounds)
            bannerView.drawHierarchy(in: bannerView.bounds, afterScreenUpdates: false)
        }
        let snapshotView = UIImageView(image: snapshot)
        snapshotView.frame = CGRect(x: 0, y: 0, width: bannerView.bounds.width + 10, height: bannerView.bounds.height)
        let target = UIPreviewTarget(container: view.superview ?? view, center: view.center)
        return UITargetedPreview(view: snapshotView, parameters: parameters, target: target)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        // The card may already be off screen (download
        // finished and the row was removed while the menu
        // was open); UITargetedPreview(view:) throws then.
        guard bannerView.window != nil else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: bannerView.bounds, cornerRadius: 22)
        return UITargetedPreview(view: bannerView, parameters: parameters)
    }
}

/// The whole source card as one UIKit view, mirroring
/// LCAppBannerRootView: visual background, icon, text
/// stack and the trailing buttons are all subviews of
/// this root, so the context-menu interaction and the
/// buttons live in the same layer.
final class LCSourceBannerRootView: UIView {
    let visualBackgroundView = UIView()
    let glassBackgroundView = UIVisualEffectView(effect: nil)
    private var lastGlassTint: UIColor?
    /// The card's on-screen background color for the
    /// long-press snapshot: the glass tint at 0.12
    /// while glass is up (the visual background is
    /// clear then), otherwise the flat fill. The
    /// preview composites it over the system
    /// background, as before.
    private(set) var snapshotBackgroundColor: UIColor = .systemBackground
    let iconImageView = UIImageView()
    let copyButton = UIButton(type: .system)
    let installControl = LCSourceInstallControl()

    private let nameLabel = UILabel()
    private let betaBadge = LCSourcePaddedLabel()
    private let sourceBadge = LCSourcePaddedLabel()
    private let statusLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let versionLabel = UILabel()
    private let textStack = UIStackView()
    private let nameRow = UIStackView()
    private let columnView = UIView()

    private var copyWidthConstraint: NSLayoutConstraint?
    private var copySpacingConstraint: NSLayoutConstraint?
    private var columnWidthConstraint: NSLayoutConstraint?

    /// Full-strength card color for the opaque long-press
    /// snapshot; the live card wears it at half alpha.
    private(set) var opaqueBackgroundColor: UIColor = .secondarySystemBackground

    private var currentApp: AltStoreSourceApp?

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric,
               height: currentApp.map { Self.bannerHeight(app: $0) } ?? 80)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        initialize()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        initialize()
    }

    /// Card height from the text stack (Ann 2026-11-26
    /// four-line layout): name / source badge / date ·
    /// size or install status / intro, squeezed spacing
    /// 3 to sit with the fixed 56pt icon; the version
    /// under the install button extends 32pt below the
    /// card centre, so it floors the height too.
    static func bannerHeight(app: AltStoreSourceApp) -> CGFloat {
        var textHeight = UIFont.systemFont(ofSize: 15, weight: .bold).lineHeight
        textHeight += 3 + UIFont.systemFont(ofSize: 9, weight: .semibold).lineHeight + 6
        textHeight += 3 + UIFont.systemFont(ofSize: 12).lineHeight
        if !subtitleText(app: app).isEmpty {
            textHeight += 3 + UIFont.systemFont(ofSize: 11).lineHeight
        }
        let versionFloor: CGFloat = app.displayVersion != nil ? 64 : 32
        return max(56, textHeight, versionFloor) + 24
    }

    /// Internal (not private) so the list card
    /// reads the same subtitle and date · size
    /// lines as this native card (Jonny
    /// 2026-12-13: one information hierarchy).
    static func subtitleText(app: AltStoreSourceApp) -> String {
        if let subtitle = app.subtitle, !subtitle.isEmpty {
            return subtitle
        }
        if let developer = app.developerName, !developer.isEmpty {
            return developer
        }
        return ""
    }

    // 第二行起 = 更新日期 · 大小（Ann 2026-11-26）：只读
    // versions 的 date 标准字段；两样都没有时回退
    // bundle ID。
    static func dateSizeText(app: AltStoreSourceApp) -> String {
        var parts: [String] = []
        if let date = app.displayReleaseDate {
            parts.append(lcSourceDisplayDateFormatter.string(from: date))
        }
        if let size = app.displaySize, size > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        if parts.isEmpty {
            // A synthesized compat ID is plumbing, not
            // something to print on the card.
            return app.hasSynthesizedBundleIdentifier ? "" : app.bundleIdentifier
        }
        return parts.joined(separator: " · ")
    }

    private func initialize() {
        visualBackgroundView.layer.cornerRadius = 22
        visualBackgroundView.layer.cornerCurve = .continuous
        visualBackgroundView.layer.masksToBounds = true
        visualBackgroundView.isUserInteractionEnabled = false
        addSubview(visualBackgroundView)

        // The App page card's glass layer (Jonny
        // 2026-12-13): the native card wore a flat
        // half-alpha fill while App cards wore
        // tinted glass, so the two card families
        // never matched. Same construction as
        // LCAppBannerRootView.
        glassBackgroundView.layer.cornerRadius = 22
        glassBackgroundView.layer.cornerCurve = .continuous
        glassBackgroundView.clipsToBounds = true
        glassBackgroundView.isUserInteractionEnabled = false
        addSubview(glassBackgroundView)
        // Card frost over the glass (Jonny
        // 2026-12-13, #57; thinned #64 follow-up),
        // the App card's layer.
        lcInstallCardFrost(in: glassBackgroundView)

        iconImageView.contentMode = .scaleAspectFill
        iconImageView.layer.cornerRadius = 56 * 0.2
        iconImageView.layer.masksToBounds = true
        iconImageView.image = UIImage(named: "DefaultIcon")
        addSubview(iconImageView)

        nameLabel.font = .systemFont(ofSize: 15, weight: .bold)
        nameLabel.textColor = .label
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        betaBadge.font = .systemFont(ofSize: 9, weight: .heavy)
        betaBadge.textColor = .white
        betaBadge.backgroundColor = .systemOrange
        betaBadge.textInsets = UIEdgeInsets(top: 3, left: 6, bottom: 3, right: 6)
        betaBadge.setContentHuggingPriority(.required, for: .horizontal)
        betaBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        nameRow.axis = .horizontal
        nameRow.alignment = .center
        nameRow.spacing = 6
        nameRow.addArrangedSubview(nameLabel)
        nameRow.addArrangedSubview(betaBadge)

        sourceBadge.font = .systemFont(ofSize: 9, weight: .semibold)
        sourceBadge.textInsets = UIEdgeInsets(top: 3, left: 6, bottom: 3, right: 6)
        sourceBadge.lineBreakMode = .byTruncatingTail

        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.lineBreakMode = .byTruncatingTail

        textStack.axis = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        textStack.addArrangedSubview(nameRow)
        textStack.addArrangedSubview(sourceBadge)
        textStack.addArrangedSubview(statusLabel)
        textStack.addArrangedSubview(subtitleLabel)
        addSubview(textStack)

        copyButton.setContentHuggingPriority(.required, for: .horizontal)
        addSubview(copyButton)

        versionLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        versionLabel.textAlignment = .center
        versionLabel.lineBreakMode = .byTruncatingTail

        columnView.addSubview(installControl)
        columnView.addSubview(versionLabel)
        addSubview(columnView)

        for subview in [visualBackgroundView, glassBackgroundView, iconImageView, textStack, copyButton, columnView, installControl, versionLabel] {
            subview.translatesAutoresizingMaskIntoConstraints = false
        }

        let copyWidth = copyButton.widthAnchor.constraint(equalToConstant: 28)
        let copySpacing = columnView.leadingAnchor.constraint(equalTo: copyButton.trailingAnchor, constant: 8)
        let columnWidth = columnView.widthAnchor.constraint(equalToConstant: 70)
        copyWidthConstraint = copyWidth
        copySpacingConstraint = copySpacing
        columnWidthConstraint = columnWidth

        NSLayoutConstraint.activate([
            visualBackgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            visualBackgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
            visualBackgroundView.topAnchor.constraint(equalTo: topAnchor),
            visualBackgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),

            glassBackgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassBackgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassBackgroundView.topAnchor.constraint(equalTo: topAnchor),
            glassBackgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),

            iconImageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            iconImageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconImageView.widthAnchor.constraint(equalToConstant: 56),
            iconImageView.heightAnchor.constraint(equalToConstant: 56),

            textStack.leadingAnchor.constraint(equalTo: iconImageView.trailingAnchor, constant: 12),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: copyButton.leadingAnchor, constant: -8),

            copyButton.heightAnchor.constraint(equalToConstant: 32),
            copyButton.centerYAnchor.constraint(equalTo: installControl.centerYAnchor),
            copyWidth,
            copySpacing,

            columnView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            columnView.topAnchor.constraint(equalTo: topAnchor),
            columnView.bottomAnchor.constraint(equalTo: bottomAnchor),
            columnWidth,

            // The column hangs from the BUTTON's centre
            // (Ann 2026-11-26): the button sits on the card
            // centre line, level with the copy button, and
            // the version drops below it.
            installControl.centerXAnchor.constraint(equalTo: columnView.centerXAnchor),
            installControl.centerYAnchor.constraint(equalTo: centerYAnchor),
            installControl.heightAnchor.constraint(equalToConstant: 32),

            versionLabel.topAnchor.constraint(equalTo: installControl.bottomAnchor, constant: 4),
            versionLabel.centerXAnchor.constraint(equalTo: columnView.centerXAnchor),
            versionLabel.widthAnchor.constraint(equalToConstant: 70),
        ])
    }

    func update(configuration: LCSourceBannerConfiguration, copied: Bool) {
        let app = configuration.app
        currentApp = app
        invalidateIntrinsicContentSize()
        let textColor = configuration.textColor

        opaqueBackgroundColor = configuration.dynamicColors
            ? configuration.primaryColor
            : (UIColor(named: "AppBannerBG") ?? .secondarySystemBackground)
        if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
            // Icon-tinted Liquid Glass, the App page
            // card's treatment (Jonny 2026-12-13):
            // regular glass, 0.12 tint of the icon
            // main-hue color (thinned #64 follow-up
            // so more wallpaper shows through). The
            // effect is rebuilt only when the tint
            // changes — update() runs on every
            // SwiftUI render, and the App card
            // learned the rebuild-every-time stutter
            // the hard way.
            if lastGlassTint != configuration.iconColor {
                lastGlassTint = configuration.iconColor
                let glass = UIGlassEffect(style: .regular)
                glass.tintColor = configuration.iconColor.withAlphaComponent(0.12)
                glassBackgroundView.effect = glass
            }
            visualBackgroundView.backgroundColor = .clear
            snapshotBackgroundColor = configuration.iconColor.withAlphaComponent(0.12)
        } else {
            glassBackgroundView.effect = nil
            lastGlassTint = nil
            visualBackgroundView.backgroundColor = configuration.dynamicColors
                ? configuration.primaryColor.withAlphaComponent(0.35)
                : opaqueBackgroundColor
            snapshotBackgroundColor = visualBackgroundView.backgroundColor ?? .systemBackground
        }

        nameLabel.text = app.name
        betaBadge.text = "lc.sources.badge.beta".loc.uppercased()
        betaBadge.isHidden = !app.isBeta

        // The badge wears the source's own assigned color
        // as a SOLID fill (Ann 2026-11-27): a solid fill
        // carries its own contrast — black or white text
        // by the fill's own luminance — so it reads the
        // same on every card color.
        let badgeFill = configuration.source.badgeColor.map { UIColor($0) } ?? .label
        // The same name the list card's capsule
        // shows (Jonny 2026-12-13, #65 follow-up:
        // the fuller source names, one rule for
        // both card forms).
        sourceBadge.text = configuration.source.lcShortName
        sourceBadge.backgroundColor = badgeFill
        sourceBadge.textColor = Self.badgeTextColor(for: badgeFill)

        statusLabel.text = configuration.statusText ?? Self.dateSizeText(app: app)
        statusLabel.textColor = textColor

        let subtitle = Self.subtitleText(app: app)
        subtitleLabel.text = subtitle
        subtitleLabel.textColor = UIColor.label.withAlphaComponent(0.7)
        subtitleLabel.isHidden = subtitle.isEmpty

        // No download URL, no copy button (Ann 2026-11-27
        // audit): it used to flash its checkmark having
        // copied nothing.
        let hasCopyButton = app.latestVersion?.downloadURL != nil
        copyButton.isHidden = !hasCopyButton
        copyWidthConstraint?.constant = hasCopyButton ? 28 : 0
        copySpacingConstraint?.constant = hasCopyButton ? 8 : 0
        copyButton.tintColor = textColor
        copyButton.setImage(UIImage(systemName: copied ? "checkmark" : "doc.on.doc",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 14)),
                            for: .normal)

        installControl.update(configuration: configuration)
        columnWidthConstraint?.constant = max(70, installControl.intrinsicContentSize.width)

        // Core-trimmed, with the installed→latest
        // arrow while an update waits — the list
        // card's rule (Jonny 2026-12-13, #57).
        if let installedVersion = configuration.installedVersion,
           let latest = app.latestVersion,
           configuration.buttonState == .update || configuration.buttonState == .ignored
               || lcIsVersion(latest.version, newerThan: installedVersion) {
            versionLabel.text = "\(lcCoreVersion(installedVersion))→\(lcCoreVersion(latest.version))"
        } else {
            versionLabel.text = app.displayVersion.map(lcCoreVersion)
        }
        // Darkened (Jonny 2026-12-13): the shifted
        // readable color washed out at 10pt. The
        // version now rides at 85% label color,
        // semibold — readable on the half-alpha tint
        // and on glass in both modes.
        versionLabel.textColor = UIColor.label.withAlphaComponent(0.85)
        versionLabel.isHidden = versionLabel.text == nil
    }

    /// Black or white on a solid fill, by WCAG
    /// contrast ratio (Jonny 2026-12-13). The old
    /// cut used non-linearized luminance with a 0.45
    /// threshold, which misjudges mid hues (greens
    /// and oranges land near the line and can take
    /// the weaker side). Linearized relative
    /// luminance with a contrast-ratio pick
    /// guarantees at least ~4.6:1 either way.
    private static func badgeTextColor(for color: UIColor) -> UIColor {
        lcContrastingUIColor(on: color)
    }
}

/// Capsule label with text insets, for the beta and
/// source badges.
final class LCSourcePaddedLabel: UILabel {
    var textInsets: UIEdgeInsets = .zero {
        didSet { invalidateIntrinsicContentSize() }
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + textInsets.left + textInsets.right,
                      height: size.height + textInsets.top + textInsets.bottom)
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: textInsets))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        layer.masksToBounds = true
    }
}

/// The install action control, UIKit form of
/// LCSourceInstallButton's row variant (Ann 2026-11-25,
/// App Store model): progress ring while a job for this
/// app is in the pipeline, cloud button when the exact
/// version sits completed in the downloads library,
/// otherwise the GET / UPDATE / OPEN capsule. A UIControl
/// in the card root, so its taps and the card's
/// long-press menu share one layer.
final class LCSourceInstallControl: UIControl {
    private let capsuleLabel = UILabel()
    private let cloudImageView = UIImageView()
    private let ringTrackLayer = CAShapeLayer()
    private let ringProgressLayer = CAShapeLayer()
    private let ringCenterImageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)

    private var modeWidth: CGFloat = 70

    override var intrinsicContentSize: CGSize {
        CGSize(width: modeWidth, height: 32)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        initialize()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        initialize()
    }

    private func initialize() {
        // Same capsule text as the app page run button
        // (Ann 2026-12-13): 16pt bold, white on tint.
        capsuleLabel.font = .systemFont(ofSize: 16, weight: .bold)
        capsuleLabel.textAlignment = .center
        capsuleLabel.lineBreakMode = .byTruncatingTail
        capsuleLabel.adjustsFontSizeToFitWidth = true
        capsuleLabel.minimumScaleFactor = 0.1
        addSubview(capsuleLabel)

        cloudImageView.contentMode = .center
        addSubview(cloudImageView)

        ringTrackLayer.fillColor = UIColor.clear.cgColor
        ringTrackLayer.lineWidth = 2.5
        ringProgressLayer.fillColor = UIColor.clear.cgColor
        ringProgressLayer.lineWidth = 2.5
        ringProgressLayer.lineCap = .round
        layer.addSublayer(ringTrackLayer)
        layer.addSublayer(ringProgressLayer)

        ringCenterImageView.contentMode = .center
        addSubview(ringCenterImageView)

        spinner.hidesWhenStopped = true
        addSubview(spinner)

        for subview in [capsuleLabel, cloudImageView, ringCenterImageView, spinner] {
            subview.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            capsuleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            capsuleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            capsuleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            cloudImageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            cloudImageView.centerYAnchor.constraint(equalTo: centerYAnchor),

            ringCenterImageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            ringCenterImageView.centerYAnchor.constraint(equalTo: centerYAnchor),

            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        // Ring is 30pt centred in the 32pt control.
        let ringRect = CGRect(x: bounds.midX - 15, y: bounds.midY - 15, width: 30, height: 30)
        let path = UIBezierPath(arcCenter: CGPoint(x: ringRect.midX, y: ringRect.midY),
                                radius: 15 - 1.25,
                                startAngle: -CGFloat.pi / 2,
                                endAngle: CGFloat.pi * 1.5,
                                clockwise: true)
        ringTrackLayer.frame = bounds
        ringTrackLayer.path = path.cgPath
        ringProgressLayer.frame = bounds
        ringProgressLayer.path = path.cgPath
    }

    func update(configuration: LCSourceBannerConfiguration) {
        let tint = configuration.primaryColor
        capsuleLabel.isHidden = true
        cloudImageView.isHidden = true
        ringCenterImageView.isHidden = true
        ringTrackLayer.isHidden = true
        ringProgressLayer.isHidden = true
        spinner.stopAnimating()
        backgroundColor = .clear

        if let phase = configuration.phase {
            modeWidth = 30
            ringTrackLayer.isHidden = false
            ringTrackLayer.strokeColor = UIColor.secondaryLabel.withAlphaComponent(0.25).cgColor
            switch phase {
            case .queued:
                ringCenterImageView.isHidden = false
                ringCenterImageView.tintColor = .secondaryLabel
                ringCenterImageView.image = UIImage(systemName: "ellipsis",
                                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold))
                setRingProgress(0, animated: false)
            case .downloading:
                ringProgressLayer.isHidden = false
                ringProgressLayer.strokeColor = tint.cgColor
                setRingProgress(CGFloat(min(max(configuration.downloadProgress, 0), 1)), animated: true)
                ringCenterImageView.isHidden = false
                ringCenterImageView.tintColor = tint
                ringCenterImageView.image = UIImage(systemName: (configuration.isActiveHere && configuration.isPaused) ? "play.fill" : "pause.fill",
                                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .bold))
            case .installing:
                ringProgressLayer.isHidden = false
                ringProgressLayer.strokeColor = tint.cgColor
                setRingProgress(1, animated: false)
                spinner.startAnimating()
            }
            isEnabled = phase == .downloading
        } else if configuration.storedPackageURL != nil {
            modeWidth = 64
            backgroundColor = .tertiarySystemFill
            cloudImageView.isHidden = false
            cloudImageView.tintColor = UIColor.label.withAlphaComponent(0.8)
            cloudImageView.image = UIImage(systemName: "icloud.and.arrow.down",
                                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
            isEnabled = true
        } else {
            // The Ignored state rests grey (Ann 2026-11-27):
            // a toggle waiting to be lifted, not a call to
            // action, so it does not wear the tint.
            let ignored = configuration.buttonState == .ignored
            capsuleLabel.isHidden = false
            capsuleLabel.text = configuration.buttonState.title
            capsuleLabel.textColor = ignored ? .secondaryLabel : .white
            backgroundColor = ignored ? .tertiarySystemFill : tint
            // Same fixed 70x32 capsule as the app page
            // run button (Ann 2026-12-13); longer titles
            // shrink to fit like there.
            modeWidth = 70
            isEnabled = true
            // Fork overrides on the upstream capsule
            // above (Jonny 2026-12-13): the unavailable
            // (locked) state rests grey and disabled —
            // there is nothing to tap — and the title
            // wears black or white by WCAG contrast
            // against the tint, since a near-white
            // icon tint wore unreadable white text
            // (#57). Written as post-branch overrides
            // so upstream capsule changes keep merging
            // cleanly. The list card's pill keeps its
            // own three-character sizing in
            // LCSourceInstallButton; the fixed 70
            // above is the native card's.
            if configuration.buttonState == .unavailable {
                capsuleLabel.textColor = .secondaryLabel
                backgroundColor = .tertiarySystemFill
                isEnabled = false
            } else if !ignored {
                capsuleLabel.textColor = lcContrastingUIColor(on: tint)
            }
        }
        invalidateIntrinsicContentSize()
    }

    /// Glide to the new arc like the SwiftUI ring did
    /// (easeOut 0.3, retargeting from wherever the arc
    /// currently is).
    private func setRingProgress(_ progress: CGFloat, animated: Bool) {
        let current = ringProgressLayer.presentation()?.strokeEnd ?? ringProgressLayer.strokeEnd
        ringProgressLayer.strokeEnd = progress
        guard animated, abs(progress - current) > 0.001 else { return }
        let animation = CABasicAnimation(keyPath: "strokeEnd")
        animation.fromValue = current
        animation.toValue = progress
        animation.duration = 0.3
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ringProgressLayer.add(animation, forKey: "strokeEnd")
    }
}
