//
//  LCDownloadsView.swift
//  LiveContainerSwiftUI
//
//  The downloads library page — third segment of the sources
//  page (Ann 2026-11-24). Every package LiveContainer downloads
//  or imports is kept here: a finished package installs again
//  from its button (any kept version — old versions are never
//  overwritten), a long press offers to share or delete it,
//  and an interrupted download resumes from its button.
//  The card body itself deliberately has no tap (Ann
//  2026-11-27), so install-via-button is unambiguous.
//
//  This segment rides the shared segment shell
//  (LCSegmentShell) — the picker as first row, so all
//  three segments share one geometry by construction
//  (until the 2026-11-26 stage-3 refactor this segment
//  was a List while the others were scroll views, which
//  put its picker lower and narrower than theirs). The
//  cards carried two-sided swipe actions for a day
//  (2026-11-27); Ann removed them on 2026-11-28 so the
//  three segments could page by swiping without a
//  gesture conflict, and the long-press menu — deleted
//  when the swipes arrived — came back to carry them.
//  Each
//  package is an individual card in the same form
//  the software / updates segments use (Jonny
//  2026-12-15): LCSourceListMode on → the 2-column
//  list card (114pt, icon column with the version
//  under it, date · size line, install capsule in
//  the bottom overlay); off → the full-width
//  native card. The .114 grouped-container rows
//  read as one panel instead of a list, so the
//  segment now shares the other segments' row
//  construction outright. Tapping
//  install asks first ("Install X?" — Ann 2026-11-26).
//  No search bar here: Ann removed the updates
//  and downloads bars on 2026-11-26 — little in those
//  lists worth searching; only the sources segment
//  searches.
//

import SwiftUI
import UIKit

/// File scope, not a static property of the view: static
/// stored properties are not supported in generic types,
/// and LCDownloadsView is generic over its picker row.
private let lcDownloadsDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .none
    return formatter
}()

/// MM-dd for the list card's date · size line, the
/// source cards' card metadata format (Jonny
/// 2026-12-13). File scope for the same generic-type
/// reason as above.
private let lcDownloadsShortDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "MM-dd"
    return formatter
}()

struct LCDownloadsView<SegmentPicker: View>: View {
    private let segmentPicker: SegmentPicker

    @ObservedObject private var store = LCDownloadStore.shared
    @EnvironmentObject private var sharedModel: SharedModel
    @EnvironmentObject private var downloadHelper: DownloadHelper
    @AppStorage("dynamicColors") private var dynamicColors = true
    /// The sources page's list/native form switch,
    /// shared with the software and updates segments
    /// so all three change shape together (Jonny
    /// 2026-12-15).
    @AppStorage("LCSourceListMode") private var sourceListMode = true
    @Environment(\.colorScheme) private var colorScheme
    @State private var showClearAllConfirm = false
    @State private var packageToShare: LCDownloadedPackage?
    /// The package whose install is waiting on the
    /// confirmation alert (Ann 2026-11-26).
    @State private var packageToInstall: LCDownloadedPackage?
    @State private var showInstallConfirm = false
    /// The package whose deletion is waiting on its
    /// confirmation alert — deleting asks too (Ann
    /// 2026-11-26, right after the install confirm).
    @State private var packageToDelete: LCDownloadedPackage?
    @State private var showDeleteConfirm = false

    init(@ViewBuilder segmentPicker: () -> SegmentPicker) {
        self.segmentPicker = segmentPicker()
    }

    /// The packages the page actually shows: the record the
    /// transfer slot is currently working on is hidden (Ann
    /// 2026-11-27 — she started it from a source row, its
    /// progress is on that row's ring and on the capsule, and
    /// its card here only wore a misleading resume button).
    /// It reappears the moment the session lets go of it:
    /// finished (as a complete package) or interrupted (as a
    /// resumable partial). Paused still counts as in-flight —
    /// isDownloading stays true while paused.
    private var visiblePackages: [LCDownloadedPackage] {
        store.packages.filter { record in
            !(downloadHelper.isDownloading && record.id == downloadHelper.activeRecordID)
        }
    }

    /// Total space the visible packages actually occupy:
    /// a complete package its full size, a partial one
    /// what has been downloaded of it — the same set the
    /// clear-all capsule deletes, so the number on the
    /// capsule is what tapping it frees (Ann 2026-11-29
    /// audit; it used to count complete packages only
    /// while the delete took the partials too).
    private var visibleTotalSize: Int64 {
        visiblePackages.reduce(0) { $0 + ($1.isComplete ? $1.size : $1.downloadedBytes) }
    }

    var body: some View {
        LCSegmentShell {
            segmentPicker
        } content: {
            if store.packages.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 48))
                        .foregroundColor(.secondary)
                    Text("lc.downloads.empty".loc)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .padding(.top, 48)
                .frame(maxWidth: .infinity, alignment: .center)
            } else if visiblePackages.isEmpty {
                // Everything in the library is in-flight
                // right now (hidden, see visiblePackages):
                // just the picker, no empty-state claim and
                // no clear-all capsule over zero cards.
                Color.clear
            } else {
                VStack(spacing: 12) {
                    // Total size and clear-all, merged
                    // into one full-width capsule in the
                    // updates segment's update-all style
                    // (Ann 2026-11-26): the size rides in
                    // the button's label, and the tap still
                    // lands on the clear-all confirmation.
                    Button {
                        showClearAllConfirm = true
                    } label: {
                        Text("lc.downloads.clearAll".loc + " · " + "lc.downloads.totalSize %@".localizeWithFormat(Self.formatSize(visibleTotalSize)))
                            .bold()
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .modifier { content in
                                if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
                                    content
                                        .glassEffect(.regular.interactive(true), in: .capsule)
                                } else {
                                    content
                                        .foregroundColor(.white)
                                        .background(Capsule().fill(Color("FontColor")))
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal)

                    // Individual cards in the other
                    // segments' form (Jonny 2026-12-15):
                    // the .114 grouped container read
                    // as one panel, not a list, so the
                    // downloads now share the software /
                    // updates row construction — list
                    // mode is the 2-column grid of
                    // 114pt cards, native mode the
                    // full-width card stack, both
                    // keyed off LCSourceListMode.
                    // Actions are unchanged: install /
                    // resume on the card's capsule,
                    // share / delete in the long-press
                    // menu.
                    downloadRows
                }
            }
        }
        .alert("lc.downloads.confirmInstall %@".localizeWithFormat(packageToInstall?.appName ?? ""), isPresented: $showInstallConfirm) {
            Button("lc.common.yes".loc) {
                if let record = packageToInstall {
                    performInstall(record)
                }
                packageToInstall = nil
            }
            Button("lc.common.no".loc, role: .cancel) {
                packageToInstall = nil
            }
        }
        .alert("lc.downloads.confirmDelete %@".localizeWithFormat(packageToDelete?.appName ?? ""), isPresented: $showDeleteConfirm) {
            Button("lc.common.yes".loc, role: .destructive) {
                if let record = packageToDelete {
                    store.remove(record)
                }
                packageToDelete = nil
            }
            Button("lc.common.no".loc, role: .cancel) {
                packageToDelete = nil
            }
        }
        .alert("lc.downloads.clearAll".loc, isPresented: $showClearAllConfirm) {
            Button("lc.common.cancel".loc, role: .cancel) { }
            Button("lc.downloads.clearAll".loc, role: .destructive) {
                // Clear-all spares the in-flight record
                // (Ann 2026-11-27): it is hidden from this
                // page while downloading and must not be
                // deleted under its running transfer.
                store.removeAll(exceptingID: downloadHelper.isDownloading ? downloadHelper.activeRecordID : nil)
            }
        } message: {
            Text("lc.downloads.clearAllMessage".loc)
        }
        .sheet(item: $packageToShare) { record in
            ActivityViewController(activityItems: [store.fileURL(for: record)])
        }
    }

    // MARK: - Cards

    /// Installing asks first (Ann 2026-11-26).
    private func requestInstall(_ record: LCDownloadedPackage) {
        packageToInstall = record
        showInstallConfirm = true
    }

    private func performInstall(_ record: LCDownloadedPackage) {
        NotificationCenter.default.post(name: NSNotification.InstallLocalFileNotification, object: store.fileURL(for: record))
    }

    /// Deleting a kept package asks first too (Ann
    /// 2026-11-26): the swipe's delete button lands
    /// here; "Clear all" already had its own
    /// confirmation.
    private func requestDelete(_ record: LCDownloadedPackage) {
        packageToDelete = record
        showDeleteConfirm = true
    }

    /// The sources cards' tint recipe, keyed by bundle id
    /// (name when a package somehow has none).
    private func cardTint(for record: LCDownloadedPackage) -> Color {
        lcCardColor(forKey: record.bundleID ?? record.appName)
    }

    /// One run of download cards in the current form,
    /// mirroring LCSourcesView.sourceAppRows: list
    /// mode is the 2-column grid (12pt spacing, page
    /// padding), native mode the full-width card
    /// stack. Both containers are lazy.
    @ViewBuilder
    private var downloadRows: some View {
        if sourceListMode {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(visiblePackages) { record in
                    downloadCard(record)
                }
            }
            .padding(.horizontal)
        } else {
            LazyVStack(spacing: 12) {
                ForEach(visiblePackages) { record in
                    downloadCard(record)
                        .padding(.horizontal)
                }
            }
        }
    }

    /// One package's card, hosted for the long-press
    /// snapshot preview the source / app cards use
    /// (Ann 2026-12-12): the SwiftUI card is hosted
    /// in a view controller whose root view carries
    /// the context-menu interaction, so the menu
    /// lifts an opaque snapshot of the card instead
    /// of the system default preview.
    private func downloadCard(_ record: LCDownloadedPackage) -> some View {
        LCDownloadCardHost(
            cardBackgroundColor: snapshotColor(for: record),
            preferredHeight: sourceListMode ? 114 : 80
        ) {
            var children: [UIMenuElement] = []
            if record.isComplete {
                children.append(UIAction(title: "lc.downloads.share".loc,
                                         image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    packageToShare = record
                })
            }
            children.append(UIAction(title: "lc.downloads.delete".loc,
                                     image: UIImage(systemName: "trash"),
                                     attributes: .destructive) { _ in
                requestDelete(record)
            })
            return UIMenu(title: "", children: children)
        } content: {
            if sourceListMode {
                listCard(for: record)
            } else {
                nativeCard(for: record)
            }
        }
    }

    /// The card background the long-press snapshot
    /// composites over the system background: the
    /// glass tint at 0.12 while glass is up,
    /// otherwise the flat fill — the source card's
    /// snapshotBackgroundColor recipe.
    private func snapshotColor(for record: LCDownloadedPackage) -> UIColor {
        if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
            return UIColor(cardTint(for: record).opacity(0.12))
        }
        return dynamicColors
            ? UIColor(cardTint(for: record).opacity(0.35))
            : (UIColor(named: "AppBannerBG") ?? .secondarySystemBackground)
    }

    /// Icon-tinted Liquid Glass, the source list
    /// card's treatment (LCSourceAppBanner
    /// .listCardBackground): regular glass tinted
    /// 0.12 with the card tint under the card
    /// frost; below iOS 26 (or glass off) the
    /// lighter tint fill, or the flat banner color
    /// with dynamic colors off.
    @ViewBuilder
    private func cardBackground(for record: LCDownloadedPackage) -> some View {
        if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
            Color.clear
                .glassEffect(.regular.tint(cardTint(for: record).opacity(0.12)), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay { LCCardFrostOverlay(shape: RoundedRectangle(cornerRadius: 22, style: .continuous)) }
        } else {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(dynamicColors ? cardTint(for: record).opacity(0.35) : Color("AppBannerBG"))
        }
    }

    /// The install / resume capsule. Only the
    /// capsule acts — the card body has no tap of
    /// its own (Ann 2026-11-27); share / delete
    /// ride the long-press menu.
    @ViewBuilder
    private func actionCapsule(for record: LCDownloadedPackage, width: CGFloat? = nil) -> some View {
        let tint = cardTint(for: record)
        if record.isComplete {
            Button {
                requestInstall(record)
            } label: {
                capsuleLabel("lc.downloads.install".loc, tint: tint, width: width)
            }
            .buttonStyle(.plain)
        } else {
            Button {
                downloadHelper.resumeDownload(record: record)
            } label: {
                capsuleLabel("lc.downloads.resume".loc, tint: tint, width: width)
            }
            .buttonStyle(.plain)
        }
    }

    private func capsuleLabel(_ title: String, tint: Color, width: CGFloat?) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .bold))
            .foregroundColor(.white)
            .lineLimit(1)
            .padding(.horizontal, width == nil ? 18 : 4)
            .frame(width: width, height: 28)
            .background(Capsule().fill(dynamicColors ? tint : Color("FontColor")))
            .clipShape(Capsule())
    }

    /// The list card's date · size line; a partial
    /// package shows its downloaded-of-total
    /// progress instead (the native card's detail
    /// line carries the same text).
    private func dateSizeText(for record: LCDownloadedPackage) -> String {
        if record.isComplete {
            return lcDownloadsShortDateFormatter.string(from: record.savedAt)
                + " · " + Self.formatSize(record.size)
        }
        if record.totalBytes > 0 {
            return "lc.downloads.progressOfTotal %@ %@".localizeWithFormat(Self.formatSize(record.downloadedBytes), Self.formatSize(record.totalBytes))
        }
        return "lc.downloads.incomplete".loc
    }

    // MARK: - List-mode card

    /// The list card's fixed-size metrics, tiered
    /// by card width exactly like the source list
    /// card's (LCSourceAppBanner.ListCardMetrics),
    /// so download cards and source cards share
    /// one geometry in the grid.
    private struct ListCardMetrics {
        let hPadding: CGFloat
        let iconSize: CGFloat
        let columnWidth: CGFloat
        let columnSpacing: CGFloat
        let installWidth: CGFloat
        let iconTopOffset: CGFloat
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
            let textColumnWidth = max(cardWidth - 2 * hPadding - columnWidth - columnSpacing, installWidth)
            let iconCentre = hPadding + columnWidth / 2
            let textColumnLeft = hPadding + columnWidth + columnSpacing
            let pillLeft = textColumnLeft + (textColumnWidth - installWidth) / 2 - 2
            let rightHalf = pillLeft - iconCentre - 6
            let leftHalf = iconCentre - 4
            versionWidth = max(columnWidth, 2 * min(leftHalf, rightHalf))
        }

        var iconCorner: CGFloat { iconSize * 0.3 }
    }

    /// The 2-column grid card (Jonny 2026-12-15):
    /// the source list card's construction — icon
    /// column with the version under it, name,
    /// date · size line, install capsule in the
    /// text column's bottom overlay, 114pt fixed
    /// height. A partial package swaps the
    /// date · size line's tail for its progress
    /// bar under the line.
    private func listCard(for record: LCDownloadedPackage) -> some View {
        GeometryReader { proxy in
            let metrics = ListCardMetrics(cardWidth: proxy.size.width)
            HStack(alignment: .top, spacing: metrics.columnSpacing) {
                VStack(spacing: 6) {
                    iconView(for: record)
                        .frame(width: metrics.iconSize, height: metrics.iconSize)
                        .clipShape(RoundedRectangle(cornerRadius: metrics.iconCorner, style: .continuous))
                    Color.clear.frame(height: 13)
                }
                .frame(width: metrics.columnWidth)
                .overlay(alignment: .bottom) {
                    if let version = record.version, !version.isEmpty {
                        Text(lcCoreVersion(version))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.primary.opacity(0.85))
                            .lineLimit(1)
                            .frame(width: metrics.versionWidth, alignment: .center)
                            .frame(height: 13)
                    }
                }
                .padding(.top, metrics.iconTopOffset)
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.appName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(dateSizeText(for: record))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.85))
                        .lineLimit(1)
                    if !record.isComplete && record.totalBytes > 0 {
                        ProgressView(value: Double(record.downloadedBytes), total: Double(record.totalBytes))
                            .progressViewStyle(.linear)
                            .tint(cardTint(for: record))
                    }
                    Spacer(minLength: 6)
                }
                .overlay(alignment: .bottom) {
                    actionCapsule(for: record, width: metrics.installWidth)
                        .padding(.bottom, 3)
                        .offset(x: -2, y: 5)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, metrics.hPadding)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .frame(height: 114)
        .background { cardBackground(for: record) }
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    // MARK: - Native-mode card

    /// The full-width card (native mode): 56pt
    /// icon, name, the version · size · date
    /// line, install capsule — one card per
    /// package, the pre-.114 card's content on
    /// the shared glass background.
    private func nativeCard(for record: LCDownloadedPackage) -> some View {
        HStack(spacing: 12) {
            iconView(for: record)
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 56 * 0.2))
            VStack(alignment: .leading, spacing: 3) {
                Text(record.appName)
                    .font(.system(size: 15)).bold()
                    .lineLimit(1)
                Text(detailText(for: record))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !record.isComplete && record.totalBytes > 0 {
                    ProgressView(value: Double(record.downloadedBytes), total: Double(record.totalBytes))
                        .progressViewStyle(.linear)
                        .tint(cardTint(for: record))
                }
            }
            Spacer()
            actionCapsule(for: record)
        }
        .padding(12)
        .background { cardBackground(for: record) }
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    @ViewBuilder
    private func iconView(for record: LCDownloadedPackage) -> some View {
        if let iconFile = store.iconURL(for: record),
           let image = UIImage(contentsOfFile: iconFile.path) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else if let bundleID = record.bundleID,
                  let app = (sharedModel.apps + sharedModel.hiddenApps).first(where: { $0.appInfo.bundleIdentifier() == bundleID }) {
            Image(uiImage: app.appInfo.iconIsDarkIcon(false) ?? UIImage())
                .resizable()
                .scaledToFill()
        } else if let iconURLString = record.iconURL, let url = URL(string: iconURLString) {
            SourceIconView(url: url)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(UIColor.tertiarySystemFill))
                Image(systemName: "app")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func detailText(for record: LCDownloadedPackage) -> String {
        if record.isComplete {
            var parts: [String] = []
            if let version = record.version, !version.isEmpty {
                parts.append("v\(version)")
            }
            parts.append(Self.formatSize(record.size))
            parts.append(lcDownloadsDateFormatter.string(from: record.savedAt))
            return parts.joined(separator: " · ")
        }
        if record.totalBytes > 0 {
            return "lc.downloads.progressOfTotal %@ %@".localizeWithFormat(Self.formatSize(record.downloadedBytes), Self.formatSize(record.totalBytes))
        }
        return "lc.downloads.incomplete".loc
    }

    // MARK: - Formatting

    static func formatSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Hosts one download card so its long press matches the
/// source / app cards (Ann 2026-12-12): a UIKit root view
/// carries the UIContextMenuInteraction and the highlight
/// preview is an opaque snapshot of the card, widened 5pt
/// on each side and re-centered, with the translucent card
/// color composited over the system background so the
/// install capsule stays visible — the same writing as
/// LCSourceBannerViewController / LCAppBannerViewController.
/// The card face itself stays the SwiftUI card above; only
/// the long-press layer is UIKit. Buttons inside keep
/// their own taps, as on the source card.
private struct LCDownloadCardHost<Content: View>: UIViewControllerRepresentable {
    let cardBackgroundColor: UIColor
    /// Pre-iOS 16 sizing fallback height: 114 for
    /// the list card, 80 for the native card
    /// (12pt padding + 56pt icon + 12pt padding).
    let preferredHeight: CGFloat
    let menuProvider: () -> UIMenu
    let content: Content

    init(cardBackgroundColor: UIColor,
         preferredHeight: CGFloat,
         menuProvider: @escaping () -> UIMenu,
         @ViewBuilder content: () -> Content) {
        self.cardBackgroundColor = cardBackgroundColor
        self.preferredHeight = preferredHeight
        self.menuProvider = menuProvider
        self.content = content()
    }

    func makeUIViewController(context: Context) -> LCDownloadCardViewController<Content> {
        LCDownloadCardViewController(content: content,
                                     cardBackgroundColor: cardBackgroundColor,
                                     preferredHeight: preferredHeight,
                                     menuProvider: menuProvider)
    }

    func updateUIViewController(_ uiViewController: LCDownloadCardViewController<Content>, context: Context) {
        uiViewController.update(content: content,
                                cardBackgroundColor: cardBackgroundColor,
                                preferredHeight: preferredHeight,
                                menuProvider: menuProvider)
    }

    @available(iOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: LCDownloadCardViewController<Content>, context: Context) -> CGSize? {
        guard let width = proposal.width else {
            return nil
        }
        let height = uiViewController.hostingController
            .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: height)
    }
}

private final class LCDownloadCardViewController<Content: View>: UIViewController, UIContextMenuInteractionDelegate {
    let hostingController: UIHostingController<Content>
    private var cardBackgroundColor: UIColor
    private var preferredHeight: CGFloat
    private var menuProvider: () -> UIMenu

    init(content: Content, cardBackgroundColor: UIColor, preferredHeight: CGFloat, menuProvider: @escaping () -> UIMenu) {
        self.hostingController = UIHostingController(rootView: content)
        self.cardBackgroundColor = cardBackgroundColor
        self.preferredHeight = preferredHeight
        self.menuProvider = menuProvider
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        // Pre-iOS 16 sizing fallback, same as the source
        // card: height only (the card's fixed height),
        // width from the list.
        preferredContentSize = CGSize(width: 0, height: preferredHeight)

        addChild(hostingController)
        view.addSubview(hostingController.view)
        hostingController.view.backgroundColor = .clear
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hostingController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hostingController.view.topAnchor.constraint(equalTo: view.topAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hostingController.didMove(toParent: self)

        // The interaction sits on the card root, above the
        // install / resume capsule in the same layer —
        // long-press anywhere opens the menu, the capsule
        // still takes its tap.
        view.addInteraction(UIContextMenuInteraction(delegate: self))
    }

    func update(content: Content, cardBackgroundColor: UIColor, preferredHeight: CGFloat, menuProvider: @escaping () -> UIMenu) {
        loadViewIfNeeded()
        hostingController.rootView = content
        self.cardBackgroundColor = cardBackgroundColor
        self.preferredHeight = preferredHeight
        preferredContentSize = CGSize(width: 0, height: preferredHeight)
        self.menuProvider = menuProvider
    }

    // MARK: - Context menu

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.menuProvider()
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
        // source / app-list cards (b5d5856 with 5pt added
        // on each side, Ann 2026-12-11): the translucent
        // card lets the system dimming show through.
        let parameters = UIPreviewParameters()
        // Blended, not full color: composite the
        // translucent card background over the system
        // background, same as the source card, so the
        // install capsule stays visible (Ann 2026-12-12).
        parameters.backgroundColor = cardBackgroundColor
            .lcCompositedOverSystemBackground(traitCollection: traitCollection)
        parameters.visiblePath = UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: view.bounds.width + 10, height: view.bounds.height), cornerRadius: 22)
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds)
        let snapshot = renderer.image { _ in
            // System background fill: the translucent
            // card background drawn over it composites
            // to the blended color exactly once.
            UIColor.systemBackground.setFill()
            UIRectFill(view.bounds)
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
        }
        let snapshotView = UIImageView(image: snapshot)
        snapshotView.frame = CGRect(x: 0, y: 0, width: view.bounds.width + 10, height: view.bounds.height)
        let target = UIPreviewTarget(container: view.superview ?? view, center: view.center)
        return UITargetedPreview(view: snapshotView, parameters: parameters, target: target)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        // The card may already be off screen (record
        // removed while the menu was open);
        // UITargetedPreview(view:) throws then.
        guard view.window != nil else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: view.bounds, cornerRadius: 22)
        return UITargetedPreview(view: view, parameters: parameters)
    }
}
