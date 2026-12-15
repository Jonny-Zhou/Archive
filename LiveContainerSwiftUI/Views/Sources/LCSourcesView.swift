//
//  LCSourcesView.swift
//  LiveContainerSwiftUI
//
//  Created by Stephen B on 2025/2/15 as LCAltStoreSourcesView.swift;
//  renamed in the 2026-11-26 refactor once everything else had
//  moved out — this file is now just the sources page itself.
//

import Foundation
import SwiftUI
import UIKit
import CryptoKit

/// One app row's data: the app plus the source it came
/// from. The identity pairs the source URL with the
/// app's content-derived id, so the same listing
/// mirrored by two sources still gets two distinct
/// rows in the flat lists.
private struct SourceAppPair: Identifiable {
    let id: String
    let sourceURL: URL
    let source: AltStoreSource
    let app: AltStoreSourceApp
    /// Other sources offering the same app, best first
    /// (Jonny 2026-12-13: same app in several sources
    /// merges into one card; the detail page can switch
    /// between these). Empty when unmerged.
    var alternates: [SourceAppPair] = []

    init(sourceURL: URL, source: AltStoreSource, app: AltStoreSourceApp) {
        self.id = "\(sourceURL.absoluteString)#\(app.id.uuidString)"
        self.sourceURL = sourceURL
        self.source = source
        self.app = app
    }
}

/// Memoized row lists for the sources page (Jonny
/// 2026-12-13 perf pass). The page used to rebuild its
/// 28k-row pair arrays, re-sort them, and rescan every
/// app for updates on every render pass — body
/// re-evaluates on any publish, so a chip switch paid
/// the full rebuild several times over and froze for
/// seconds. Each list here is rebuilt only when its
/// own inputs change: per-source pairs and the
/// date-sorted flat list on content revision, the
/// chip list on chip/sort, search on query, updates
/// on revision/installed-set/ignore changes. Touched
/// only from the view's body (main actor); it is a
/// plain class so refreshing it during body does not
/// invalidate the view.
private final class LCSourcesListMemo {
    var revision = -1
    var perSourcePairs: [URL: [SourceAppPair]] = [:]
    var flatDatePairs: [SourceAppPair] = []

    var chipKey = ""
    var chipPairs: [SourceAppPair] = []

    var searchKey = ""
    var searchResults: [SourceAppPair] = []

    var updateKey = ""
    var updatable: [SourceAppPair] = []
    var badgeCount = 0

    var installedByBundle: [String: LCAppModel] = [:]
}

struct LCSourcesView: View {
    // Owned by LCTabView and shared with the settings
    // page's source-management entry (Ann 2026-11-27), so
    // both places always see the same source list.
    @EnvironmentObject var viewModel: AltStoreSourcesViewModel
    @State private var errorMessage: String?
    /// The little reminder bar's current showing (Ann
    /// 2026-11-27): ignore / unignore / prioritize /
    /// cancel-download confirm themselves up here, the
    /// operations whose own rows barely change when they
    /// land. One at a time; a new one replaces the old
    /// and restarts the three-second clock.
    @State private var activeToast: LCSourceToastData?
    @State private var toastDismissTask: Task<Void, Never>?
    // Must be StateObjects, not ObservedObjects with default
    // instances: the tab view re-creates this view whenever the badge
    // count is published, and an ObservedObject gets swapped for the
    // fresh instance each time — which reset the search query to ""
    // while typing (device report 2026-11-22). A StateObject is
    // created once per view identity and ignores later initializers.
    // The sources segment's search context (Ann 2026-11-26:
    // it is the only segment that searches — the updates and
    // downloads bars were removed the same day, there is
    // little in those lists worth searching). It lives here
    // rather than in the segment view because the segment
    // view is destroyed when another segment shows, and its
    // state would go with it — the query must survive
    // segment switches.
    @StateObject private var sourcesSearchContext = SearchContext()
    /// The sources segment's filter chip (Ann 2026-11-26,
    /// second redesign round): nil shows every source's
    /// apps flat; a source's URL shows only that source.
    /// Session-only — the segment opens on all sources.
    @State private var selectedSourceChip: URL?
    /// The all-sources flat list's own sort (the sort
    /// button edits this while the all chip is active;
    /// a single source's list uses its per-source mode).
    @AppStorage("LCSourceAppSortAll") private var allSourcesSortRaw: String = LCSourceAppSort.sourceOrder.rawValue
    // List mode (Jonny 2026-12-13, revised): on shows
    // the 2-column list cards, off the native large
    // banner cards. Toggled from the sort menu; fixed
    // at 2 columns. Defaults on — the list is the
    // everyday form, native is kept for the occasional
    // look. The old LCSourceListColumns key is no
    // longer read. The default only applies while the
    // key is absent, though: an earlier build stored
    // false here, so the page opened in native mode
    // despite the default (device report 2026-12-13).
    // init runs the one-time migration below, which
    // forces the mode on once and then leaves the
    // user's own toggle alone.
    @AppStorage("LCSourceListMode") private var sourceListMode = true

    init() {
        Self.migrateListModeDefaultIfNeeded()
    }

    /// One-time default repair (Jonny 2026-12-13):
    /// the first run after this build lands turns
    /// list mode on and stamps the marker; every
    /// later run — including one where the user has
    /// since switched list mode off by hand — leaves
    /// the stored choice untouched. Runs in init,
    /// before the first body pass reads the
    /// AppStorage value, so the page never flashes
    /// the native cards on its way to the list.
    private static func migrateListModeDefaultIfNeeded() {
        let defaults = UserDefaults.standard
        let markerKey = "LCSourceListModeDefaultMigratedV1"
        guard !defaults.bool(forKey: markerKey) else { return }
        defaults.set(true, forKey: "LCSourceListMode")
        defaults.set(true, forKey: markerKey)
    }
    // The downloads segment can be switched off in
    // Settings (Ann 2026-11-27).
    @AppStorage("LCDownloadsPageEnabled") private var downloadsPageEnabled = true
    @State private var isManagingSources = false
    @State private var selectedSegment = 0
    @State private var ignoreTick = 0
    @State private var listMemo = LCSourcesListMemo()
    /// Bundle ids with a launch in flight from a row's
    /// Open button: runApp's own isAppRunning guard only
    /// arms deep inside, after the lock check and the
    /// bring-to-front awaits, so a double tap in that gap
    /// would start twice without this.
    @State private var launchingBundleIDs: Set<String> = []

    @EnvironmentObject private var sharedModel : SharedModel
    @EnvironmentObject private var downloadHelper: DownloadHelper
    @ObservedObject private var downloadStore = LCDownloadStore.shared

    /// Downloads-segment count, matching what the downloads
    /// page shows: the in-flight record is hidden there (Ann
    /// 2026-11-27), so it is not counted here either.
    private var visibleDownloadCount: Int {
        downloadStore.packages.filter { record in
            !(downloadHelper.isDownloading && record.id == downloadHelper.activeRecordID)
        }.count
    }

    /// Total number of apps across all enabled sources
    /// (the sources tab's count; switched-off sources
    /// don't count, Ann 2026-11-26).
    private var totalSourceAppsCount: Int {
        viewModel.enabledSources.reduce(0) { $0 + ($1.source?.apps.count ?? 0) }
    }

    /// Whether any enabled source is carrying a load
    /// error. While one is, its true app count is
    /// unknown, so the all-sources list shows the error
    /// cards alone instead of also claiming the sources
    /// hold no apps (Ann 2026-11-29 audit).
    private var anyEnabledSourceHasError: Bool {
        viewModel.enabledSources.contains { $0.error != nil }
    }

    @State private var isViewAppeared = false

    var body: some View {
        // Refresh the memoized row lists before anything
        // reads them (see LCSourcesListMemo).
        refreshListMemoIfNeeded()
        return NavigationView {
            // Instant switching, no paging (Ann
            // 2026-11-29, on device): a paging tab view
            // was tried for a day — each page carries its
            // own picker as its first row, so a swipe set
            // all three pickers sliding sideways with the
            // pages, which read as broken. With a plain
            // swap the incoming segment's picker lands at
            // the same coordinates the outgoing one's
            // left, so the picker reads as pinned. The
            // downloads page exists only while it is
            // enabled in Settings; if it goes away under
            // the current selection, the
            // downloadsPageEnabled onChange below moves
            // the selection back to the software page.
            Group {
                if selectedSegment == 2 && downloadsPageEnabled {
                    LCDownloadsView {
                        segmentPicker
                    }
                } else if selectedSegment == 1 {
                    updatesScrollView
                } else {
                    sourcesScrollView
                }
            }
            .navigationTitle("lc.tabView.sources".loc)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if viewModel.isRefreshingAll || (refreshTargetItem?.isLoading ?? false) {
                        ProgressView()
                    } else if let item = refreshTargetItem {
                        Button("lc.sources.refresh".loc, systemImage: "arrow.clockwise") {
                            Task { await viewModel.refreshSource(item) }
                        }
                    } else {
                        Button("lc.sources.refreshAll".loc, systemImage: "arrow.clockwise") {
                            Task { await viewModel.refreshAllSources() }
                        }
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    LCSideStoreEntryButton()
                }
                // The tweaks page's top-right pair, copied
                // over (Ann 2026-11-27: she compared the
                // two pages on device — the tweaks pair
                // renders at the standard size she wants,
                // while this page's add button read larger
                // in the shared pill — so the pair's whole
                // construction moves here, with the sort
                // menu standing in the signature button's
                // slot). Same shape as LCTweaksView: two
                // separate trailing items, each a Label-
                // labelled control at the default size,
                // system spacing, no shared pill. The sort
                // item mirrors the signature item's inside
                // conditional too: it only has content on
                // the sources segment — updates and
                // downloads have nothing to sort, leaving
                // the add button alone. The toolbar never
                // scrolls, so the menu's anchor stays out
                // of the scroll flow and cannot drift.
                ToolbarItem(placement: .topBarTrailing) {
                    if selectedSegment == 0, !viewModel.enabledSources.isEmpty {
                        sortMenuButton
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isManagingSources = true
                    } label: {
                        Label("lc.sources.addSource".loc, systemImage: "plus")
                    }
                }
            }
            // No .searchable at this level, and no fixed
            // picker above the segments (Ann 2026-11-26,
            // settled after four attempts): each segment's
            // scroll view is the navigation view's direct
            // content — the App page's geometry — with the
            // picker as its first row and its own drawer
            // search bar on the scroll view itself. Anything
            // between the navigation view and the scroll view
            // (a VStack, a fixed picker) breaks the link the
            // drawer's hide mechanism needs and pins the bar.
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .alert("lc.common.error".loc, isPresented: Binding<Bool>(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } })
        ) {
            Button("lc.common.ok".loc, role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(isPresented: $isManagingSources) {
            if #available(iOS 16.0, *) {
                ManageSourcesSheet(
                    viewModel: viewModel,
                    isPresented: $isManagingSources,
                    onAdd: { rawValue in
                        await handleAddSource(rawValue)
                    }
                )
                .presentationDetents([.large])
            } else {
                ManageSourcesSheet(
                    viewModel: viewModel,
                    isPresented: $isManagingSources,
                    onAdd: { rawValue in
                        await handleAddSource(rawValue)
                    }
                )
            }
        }
        // 页面可能在已经显示的状态下被重建（角标发布会让标签
        // 页重跑一遍并重建本页）：新实例的 onAppear 和标签切换
        // 事件可能都已经错过，数据源就永远等不到加载、整页停
        // 在空状态（Ann 2026-11-23 真机：装完 App 切回软件源
        // 偶尔整页空白，连源都看不见）。 .task 跟着视图实例
        // 走、重建必重跑，在这里补上加载；loadSourcesIfNeeded
        // 本身防重入，重复调用没有副作用。
        .task {
            viewModel.loadSourcesIfNeeded()
            autoRefreshSourcesIfNeeded()
        }
        .onAppear {
            if sharedModel.selectedTab == .sources {
                viewModel.loadSourcesIfNeeded()
                autoRefreshSourcesIfNeeded()
            }
            publishBadgeCount()
            if !isViewAppeared {
                guard sharedModel.selectedTab == .sources, let link = sharedModel.deepLink else { return }
                sharedModel.deepLink = nil
                handleURL(url: link)
                isViewAppeared = true
            }
        }
        .onChange(of: downloadsPageEnabled) { enabled in
            // Sitting on the downloads segment when it is
            // switched off: fall back to the software
            // segment (its picker tag no longer exists).
            if !enabled && selectedSegment == 2 {
                selectedSegment = 0
            }
        }
        .onChange(of: sharedModel.selectedTab) { tab in
            if tab == .sources {
                viewModel.loadSourcesIfNeeded()
                autoRefreshSourcesIfNeeded()
                publishBadgeCount()
            }
        }
        .onChange(of: updateBadgeCount) { _ in
            publishBadgeCount()
        }
        .onChange(of: viewModel.sources) { newSources in
            // A removed source's chip falls back to all.
            if let selectedSourceChip,
               !newSources.contains(where: { $0.id == selectedSourceChip }) {
                self.selectedSourceChip = nil
            }
            resetSegmentIfPickerHidden()
        }
        .onChange(of: downloadStore.count) { _ in
            resetSegmentIfPickerHidden()
        }
        .onChange(of: viewModel.disabledSourceURLs) { _ in
            // A switched-off source's chip falls back to all.
            if let selectedSourceChip,
               !viewModel.enabledSources.contains(where: { $0.id == selectedSourceChip }) {
                self.selectedSourceChip = nil
            }
        }
        .onChange(of: sharedModel.deepLink) { link in
            guard sharedModel.selectedTab == .sources, let link else { return }
            sharedModel.deepLink = nil
            handleURL(url: link)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.InstallPrioritizeJobNotification)) { obj in
            // The row menu posts this to the queue; the
            // reminder answers it here (Ann 2026-11-27).
            if let bundleID = obj.object as? String, let name = appName(forBundleID: bundleID) {
                showToast(.success, "lc.sources.toast.prioritized %@".localizeWithFormat(name))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.InstallCancelJobNotification)) { obj in
            if let bundleID = obj.object as? String, let name = appName(forBundleID: bundleID) {
                showToast(.success, "lc.sources.toast.cancelled %@".localizeWithFormat(name))
            }
        }
        .overlay(alignment: .top) {
            if let activeToast {
                LCSourceToastView(toast: activeToast) {
                    activeToast.undo?()
                    dismissToast()
                }
                .padding(.top, 54)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(1)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: activeToast?.id)
    }

    // MARK: - Reminder bar

    private func showToast(_ kind: LCToastKind, _ message: String, undo: (() -> Void)? = nil) {
        let toast = LCSourceToastData(kind: kind, message: message, undo: undo)
        activeToast = toast
        toastDismissTask?.cancel()
        toastDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, activeToast?.id == toast.id else { return }
            activeToast = nil
        }
    }

    private func dismissToast() {
        toastDismissTask?.cancel()
        activeToast = nil
    }

    /// App display name for a bundle id, for the reminder
    /// texts that start life as a bare bundle id (the
    /// queue notifications carry nothing else).
    private func appName(forBundleID bundleID: String) -> String? {
        for item in viewModel.sources {
            guard let source = item.source else { continue }
            if let app = source.apps.first(where: { $0.bundleIdentifier == bundleID }) {
                return app.name
            }
        }
        return nil
    }

    /// The segment picker, riding as the first row of
    /// whichever segment is showing (see the note in body).
    @ViewBuilder
    private var segmentPicker: some View {
        if !viewModel.sources.isEmpty || downloadStore.count > 0 {
            // Glass segmented bar (Jonny 2026-12-13):
            // the system segmented Picker sat as a
            // flat grey track over the wallpaper.
            // Same three segments, same counts, same
            // selection — glass track, sliding
            // accent-glass pill.
            LCGlassSegmentedControl(selection: $selectedSegment, options: segmentOptions)
                .padding(.horizontal)
                .padding(.vertical, 8)
        }
    }

    private var segmentOptions: [LCGlassSegmentedControl.Option] {
        var options = [
            LCGlassSegmentedControl.Option(tag: 0, title: "lc.sources.segment.software".loc),
            LCGlassSegmentedControl.Option(tag: 1, title: "lc.sources.segment.updatesWithCount".localizeWithFormat(updateBadgeCount)),
        ]
        if downloadsPageEnabled {
            options.append(LCGlassSegmentedControl.Option(tag: 2, title: "lc.sources.segment.downloadsWithCount".localizeWithFormat(visibleDownloadCount)))
        }
        return options
    }

    /// The picker hides itself when there are no sources
    /// and no downloads; a segment left selected then has
    /// no tappable way out, so fall back to the software
    /// segment, whose empty state offers the way in (Ann
    /// 2026-11-29 audit).
    private func resetSegmentIfPickerHidden() {
        if viewModel.sources.isEmpty, downloadStore.count == 0, selectedSegment != 0 {
            selectedSegment = 0
        }
    }

    /// The shared empty-state template for the sources
    /// segments (Ann 2026-11-27/28): a 48pt secondary icon
    /// over centered secondary text. Every empty state in
    /// this view goes through here so they all look the
    /// same; call sites add the top padding.
    private func emptyStateView(systemImage: String, textKey: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 48))
                .foregroundColor(.secondary)
            Text(textKey.loc)
                .multilineTextAlignment(.center)
                .foregroundStyle(Color.primary.opacity(0.75))
                .lcWallpaperTextShadow()
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .center)
    }

    // MARK: - Sources tab (flattened, lazily loaded)

    /// The sources segment, on the shared segment shell
    /// (LCSegmentShell carries the geometry rules and the
    /// four-attempt history behind them). While this
    /// segment's query is non-empty the rows swap to flat
    /// cross-source results — the same scroll view, so the
    /// bar's geometry never changes. Browsing is filtered
    /// by the chips row (Ann 2026-11-26, second redesign
    /// round): the all chip flattens every source into one
    /// card list, a source's chip shows only that source —
    /// and every card carries its source badge either way
    /// (Ann 2026-11-27: always, no exceptions). The
    /// chips and rows are direct children of the
    /// LazyVStack, so rows and icons load as they scroll
    /// into view and there is no per-source app cap.
    private var sourcesScrollView: some View {
        LCSegmentShell(searchContext: sourcesSearchContext) {
            segmentPicker
        } content: {
            if viewModel.sources.isEmpty {
                emptyStateView(systemImage: "link.badge.plus", textKey: "lc.sources.empty")
                    .padding(.top, 48)
            } else if viewModel.enabledSources.isEmpty {
                emptyStateView(systemImage: "switch.2", textKey: "lc.sources.allDisabled")
                    .padding(.top, 48)
            } else if isFiltering(sourcesSearchContext) {
                sourcesSearchResultsRows
            } else {
                sourcesChipsRow
                if let item = selectedChipItem {
                    sourceErrorCard(item: item)
                    if item.source != nil {
                        if listMemo.chipPairs.isEmpty, item.error == nil {
                            emptyStateView(systemImage: "tray", textKey: "lc.sources.section.noApps")
                                .padding(.top, 48)
                        } else {
                            sourceAppRows(listMemo.chipPairs, inUpdatesTab: false)
                        }
                    }
                    // 加载中不显示任何指示器（Ann 2026-11-22 晚定：
                    // 原来的转圈 +「加载中」占着内容区碍眼，删了）。
                } else if allSourcesSortMode == .recentlyUpdated {
                    // Date order mixes every source's apps
                    // into one stream, so the error cards
                    // have no home inside it and ride on
                    // top, as before.
                    ForEach(viewModel.enabledSources, id: \.id) { item in
                        sourceErrorCard(item: item)
                    }
                    sourceAppRows(listMemo.flatDatePairs, inUpdatesTab: false)
                    if totalSourceAppsCount == 0, !anyEnabledSourceHasError {
                        emptyStateView(systemImage: "tray", textKey: "lc.sources.section.noApps")
                            .padding(.top, 48)
                    }
                } else {
                    // Source order: each source's error card
                    // sits with its own apps instead of all
                    // the cards piling up at the top of the
                    // list (Ann 2026-11-27 audit).
                    ForEach(viewModel.enabledSources, id: \.id) { item in
                        sourceErrorCard(item: item)
                        if item.source != nil {
                            sourceAppRows(listMemo.perSourcePairs[item.url] ?? [], inUpdatesTab: false)
                        }
                    }
                    if totalSourceAppsCount == 0, !anyEnabledSourceHasError {
                        emptyStateView(systemImage: "tray", textKey: "lc.sources.section.noApps")
                            .padding(.top, 48)
                    }
                }
            }
        }
    }

    /// The toolbar's sort menu: edits the selected
    /// chip's source, or the flat list's mode while the
    /// all chip is active — the same wiring the button
    /// used in the chips row before it moved up (Ann
    /// 2026-11-27). A selected source that has not
    /// loaded (or failed) offers no sort, as before.
    @ViewBuilder
    private var sortMenuButton: some View {
        if let item = selectedChipItem {
            if item.source != nil {
                LCSourceSortMenuButton(
                    sortMode: sortMode(for: item),
                    onSortModeChange: { setSortMode($0, for: item) }
                )
            }
        } else {
            LCSourceSortMenuButton(
                sortMode: allSourcesSortMode,
                onSortModeChange: { allSourcesSortRaw = $0.rawValue }
            )
        }
    }

    /// The filter chips (Ann 2026-11-26, second round):
    /// all sources + one chip per source, scrolling
    /// sideways, the whole row theirs since the sort
    /// button moved into the toolbar as its own item
    /// beside the add button (Ann 2026-11-27). (A
    /// per-source refresh / remove menu
    /// briefly lived here too; Ann removed it the same
    /// evening — removal lives in Manage Sources, and
    /// the toolbar refresh turns single-source while a
    /// chip is selected.) Global refresh and add-source
    /// stay in the toolbar, as before.
    @ViewBuilder
    private var sourcesChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                sourceChip(title: "lc.sources.chip.allSources".loc, count: totalSourceAppsCount, iconURL: nil, systemImage: "square.grid.2x2", isSelected: selectedSourceChip == nil) {
                    selectedSourceChip = nil
                }
                ForEach(viewModel.enabledSources, id: \.id) { item in
                    sourceChip(title: chipTitle(for: item), count: item.source?.apps.count ?? 0, iconURL: item.primaryIconURL, systemImage: nil, isSelected: selectedSourceChip == item.id, longPressAction: {
                        copySourceURL(item)
                    }) {
                        // A long press that just copied the
                        // URL also lands a button tap on
                        // release; swallow that one so
                        // copying never re-filters the page
                        // (Jonny 2026-12-14).
                        guard !chipTapSuppressed() else { return }
                        selectedSourceChip = item.id
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .padding(.horizontal)
    }

    /// When the last chip long press copied a URL.
    /// The button under the finger still receives its
    /// tap on release; the tap handler checks this and
    /// ignores taps landing right after a copy.
    @State private var lastChipCopyAt: Date?

    private func chipTapSuppressed() -> Bool {
        guard let lastChipCopyAt else { return false }
        return Date().timeIntervalSince(lastChipCopyAt) < 0.6
    }

    /// Long-pressing a source chip copies the source's
    /// subscription URL (Jonny 2026-12-14), confirmed
    /// by the reminder bar like the neighbouring copy
    /// actions.
    private func copySourceURL(_ item: AltStoreSourcesViewModel.SourceItem) {
        UIPasteboard.general.string = item.url.absoluteString
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        lastChipCopyAt = Date()
        showToast(.success, "lc.sources.toast.copiedSourceURL".loc)
    }

    /// A source chip's title. 91Sign's source name
    /// carries a slogan after a dash
    /// (「91Sign官方源-解锁更多好玩的app」), which
    /// stretches the chip across half the row; the
    /// chip shows just the name proper (Jonny
    /// 2026-12-14). Display only — the stored source
    /// name is untouched.
    private func chipTitle(for item: AltStoreSourcesViewModel.SourceItem) -> String {
        let name = item.source?.name ?? item.displayName
        if name.hasPrefix("91Sign官方源") {
            return "91Sign官方源"
        }
        return name
    }

    private func sourceChip(title: String, count: Int, iconURL: URL?, systemImage: String?, isSelected: Bool, longPressAction: (() -> Void)? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let iconURL {
                    SourceIconView(url: iconURL)
                        .frame(width: 18, height: 18)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                // The count moved here from the segment
                // button (Ann 2026-11-26): each chip
                // carries its own number — the all-sources
                // chip the grand total, a source's chip
                // that source's app count.
                Text("(\(count))")
                    .font(.system(size: 13))
                    .opacity(0.7)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            // Glass capsules (Jonny 2026-12-13): the
            // unselected chips wore the flat secondary
            // background — solid black in dark mode
            // over the wallpaper. Clear glass now,
            // accent-tinted glass when selected.
            .background {
                if isSelected {
                    lcGlassCapsuleBackground(tint: Color.accentColor, tintOpacity: 0.6, fallbackFill: Color.accentColor)
                } else {
                    lcGlassCapsuleBackground()
                }
            }
            .foregroundColor(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
        // Simultaneous, so a quick tap still selects
        // and a sideways drag still scrolls the row —
        // the long press only lands when the finger
        // rests (Jonny 2026-12-14: long press copies
        // the source URL).
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in longPressAction?() }
        )
    }

    /// The source behind the active chip, if any.
    private var selectedChipItem: AltStoreSourcesViewModel.SourceItem? {
        guard let selectedSourceChip else { return nil }
        return viewModel.enabledSources.first { $0.id == selectedSourceChip }
    }

    /// The toolbar refresh button's single-source target
    /// (Ann 2026-11-26, her pick over a chip long-press
    /// menu): while the sources segment is showing one
    /// source's chip, the button refreshes just that
    /// source; in all-sources mode and on the other
    /// segments it refreshes every enabled source.
    private var refreshTargetItem: AltStoreSourcesViewModel.SourceItem? {
        guard selectedSegment == 0 else { return nil }
        // While searching, the chips row is covered by the
        // results and the user cannot see which chip is
        // selected — a refresh then means "everything on
        // screen", so it refreshes all sources (Ann
        // 2026-11-27 audit).
        guard !isFiltering(sourcesSearchContext) else { return nil }
        return selectedChipItem
    }

    /// A failed source's error card, shown wherever its
    /// apps would have been listed. Two wordings (Ann
    /// 2026-11-27 audit): a source with nothing loaded is
    /// a plain failure; a source still showing its last
    /// good load says so, so the stale rows below it are
    /// not mistaken for fresh ones.
    @ViewBuilder
    private func sourceErrorCard(item: AltStoreSourcesViewModel.SourceItem) -> some View {
        if let error = item.error {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.source == nil ? "lc.sources.section.error".loc : "lc.sources.section.errorStale".loc)
                    .font(.subheadline)
                    .bold()
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("lc.sources.refresh".loc) {
                    Task { await viewModel.refreshSource(item) }
                }
                .font(.footnote)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background { lcGlassRoundedBackground(cornerRadius: 18) }
            .padding(.horizontal)
        }
    }

    private var allSourcesSortMode: LCSourceAppSort {
        LCSourceAppSort(rawValue: allSourcesSortRaw) ?? .sourceOrder
    }


    /// Flat cross-source results while the sources segment
    /// is filtering; each row is tagged with its source.
    @ViewBuilder
    private var sourcesSearchResultsRows: some View {
        if listMemo.searchResults.isEmpty {
            emptyStateView(systemImage: "magnifyingglass", textKey: "lc.sources.search.noResults")
                .padding(.top, 48)
        } else {
            sourceAppRows(listMemo.searchResults, inUpdatesTab: false)
        }
    }

    // MARK: - Updates tab

    /// The updates segment, on the shared segment shell.
    /// No search bar (Ann 2026-11-26: little here worth
    /// searching) — the list is always the whole list, so
    /// the update-all button always shows.
    private var updatesScrollView: some View {
        LCSegmentShell {
            segmentPicker
        } content: {
            if viewModel.sources.isEmpty {
                emptyStateView(systemImage: "link.badge.plus", textKey: "lc.sources.empty")
                    .padding(.top, 48)
            } else if listMemo.updatable.isEmpty {
                // The downloads segment's empty-state
                // template (Ann 2026-11-27): a 48pt
                // secondary icon over centered secondary
                // text, same spacing and padding.
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 48))
                        .foregroundColor(.secondary)
                    Text("lc.sources.updates.empty".loc)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .padding(.top, 48)
                .frame(maxWidth: .infinity, alignment: .center)
            } else {
                Button {
                    updateAll()
                } label: {
                    // The count is the unignored count, the
                    // badge's own yardstick (Ann 2026-11-27):
                    // the button used to promise every row
                    // in the list, ignored ones included,
                    // while the badge counted fewer.
                    Text("lc.sources.updateAll %lld".localizeWithFormat(updateBadgeCount))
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
                // Every row ignored: nothing to update, so
                // the button rests instead of spinning on
                // an empty list.
                .disabled(updateBadgeCount == 0)
                .opacity(updateBadgeCount == 0 ? 0.5 : 1)

                sourceAppRows(listMemo.updatable, inUpdatesTab: true)
            }
        }
    }

    // MARK: - Row construction

    /// The button state for an app, computed fresh on
    /// every call: the detail page asks again each time
    /// it renders (and again when its button is tapped),
    /// so installing from the detail page flips its
    /// button to Open instead of leaving the snapshot
    /// taken when the page was opened (Ann 2026-11-26
    /// audit).
    /// One run of app cards in the current form
    /// (Jonny 2026-12-13, revised): list mode is the
    /// 2-column grid with spacing and page padding
    /// matching the App page's list mode; native mode
    /// is the plain full-width row stack of large
    /// banner cards, as upstream. Both containers are
    /// lazy, so a source with tens of thousands of apps
    /// only builds the cards on screen.
    @ViewBuilder
    private func sourceAppRows(_ pairs: [SourceAppPair], inUpdatesTab: Bool) -> some View {
        if sourceListMode {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(pairs) { pair in
                    sourceAppBanner(pair: pair, inUpdatesTab: inUpdatesTab)
                }
            }
            .padding(.horizontal)
        } else {
            ForEach(pairs) { pair in
                sourceAppBanner(pair: pair, inUpdatesTab: inUpdatesTab)
                    .padding(.horizontal)
            }
        }
    }

    private func currentButtonState(for app: AltStoreSourceApp, inUpdatesTab: Bool) -> LCSourceAppButtonState {
        currentButtonState(for: app, inUpdatesTab: inUpdatesTab, installedByBundle: listMemo.installedByBundle)
    }

    private func currentButtonState(for app: AltStoreSourceApp, inUpdatesTab: Bool, installedByBundle: [String: LCAppModel]) -> LCSourceAppButtonState {
        let installed = installedByBundle[app.bundleIdentifier]
        let update = hasUpdate(for: app, installedByBundle: installedByBundle)
        let ignored = LCSourceUpdateIgnore.isIgnored(app: app)
        guard installed != nil else {
            // Nothing installable (locked entry in a
            // non-standard source): rest unavailable
            // instead of offering a Get that can only
            // fail.
            return app.latestVersion == nil ? .unavailable : .get
        }
        guard update else { return .open }
        // An ignored update (Ann 2026-11-27): on the
        // sources segment the row rests at Open; on the
        // updates segment it shows an Ignored button whose
        // tap lifts the ignore and turns it back to Update.
        if ignored {
            return inUpdatesTab ? .ignored : .open
        }
        return .update
    }

    @ViewBuilder
    private func sourceAppBanner(pair: SourceAppPair, inUpdatesTab: Bool) -> some View {
        let app = pair.app
        let update = hasUpdate(for: app, installedByBundle: listMemo.installedByBundle)
        let ignored = LCSourceUpdateIgnore.isIgnored(app: app)
        LCSourceAppBanner(
            app: app,
            source: pair.source,
            listMode: sourceListMode,
            buttonState: currentButtonState(for: app, inUpdatesTab: inUpdatesTab),
            // The detail page re-asks with a fresh
            // installed table, so its button flips the
            // moment an install lands (the memo table is
            // rebuilt on the next body pass either way;
            // this keeps the detail page honest even
            // between passes).
            liveState: { currentButtonState(for: app, inUpdatesTab: inUpdatesTab, installedByBundle: installedByBundleTable()) },
            installedVersion: listMemo.installedByBundle[app.bundleIdentifier]?.version,
            action: {
                switch currentButtonState(for: app, inUpdatesTab: inUpdatesTab) {
                case .open:
                    launchInstalledApp(app)
                case .get, .update:
                    install(app: app)
                case .ignored:
                    unignoreUpdate(for: app)
                case .unavailable:
                    break
                }
            },
            copyAction: { copyLatestDownloadURL(app) },
            sideStoreInstallAction: app.latestVersion?.downloadURL != nil ? { sideStoreSignInstall(app) } : nil,
            ignoreAction: (update && !ignored) ? { ignoreUpdate(for: app) } : nil,
            unignoreAction: (update && ignored) ? { unignoreUpdate(for: app) } : nil,
            installVersionAction: { version in install(app: app, version: version) },
            sourceOptions: ([pair] + pair.alternates).map {
                LCSourceAppSourceOption(app: $0.app, source: $0.source)
            },
            detailFactory: { detailApp, detailSource in
                LCSourceAppDetailView(
                    app: detailApp,
                    source: detailSource,
                    stateProvider: { currentButtonState(for: detailApp, inUpdatesTab: inUpdatesTab, installedByBundle: installedByBundleTable()) },
                    action: {
                        switch currentButtonState(for: detailApp, inUpdatesTab: inUpdatesTab) {
                        case .open:
                            launchInstalledApp(detailApp)
                        case .get, .update:
                            install(app: detailApp)
                        case .ignored:
                            unignoreUpdate(for: detailApp)
                        case .unavailable:
                            break
                        }
                    },
                    copyAction: { copyLatestDownloadURL(detailApp) },
                    installVersionAction: { version in install(app: detailApp, version: version) }
                )
            }
        )
    }

    // MARK: - Update detection

    func installedModel(for bundleIdentifier: String) -> LCAppModel? {
        sharedModel.apps.first { $0.appInfo.bundleIdentifier() == bundleIdentifier }
            ?? sharedModel.hiddenApps.first { $0.appInfo.bundleIdentifier() == bundleIdentifier }
    }

    /// Bundle-id → installed app, built once per memo
    /// refresh (and on demand for the detail page's
    /// live state). The old per-card path concatenated
    /// the installed arrays and linear-scanned them
    /// three times per card per render.
    private func installedByBundleTable() -> [String: LCAppModel] {
        Dictionary(
            (sharedModel.apps + sharedModel.hiddenApps).map { ($0.appInfo.bundleIdentifier(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    func hasUpdate(for app: AltStoreSourceApp, installedByBundle: [String: LCAppModel]) -> Bool {
        guard let latest = app.latestVersion,
              let installed = installedByBundle[app.bundleIdentifier] else {
            return false
        }
        return lcIsVersion(latest.version, newerThan: installed.version)
    }

    /// The red badge number: updatable apps the user has not ignored.
    var updateBadgeCount: Int {
        listMemo.badgeCount
    }

    /// Merges the same app offered by several sources
    /// into one card (Jonny 2026-12-13). Entries with a
    /// real bundle ID group by that ID; compat entries
    /// (synthesized `lc.compat.*` IDs, which differ per
    /// source by construction) group by normalized name,
    /// and a compat name-group folds into a real-ID
    /// group of the same name when one exists. Two
    /// different real IDs never merge by name. The
    /// representative prefers an installable, unlocked
    /// offer, then a real bundle ID, then the highest
    /// version, then the newest date; the rest ride
    /// along as alternates for the detail page's source
    /// switcher. Card layout is untouched — the merged
    /// card is an ordinary card fed by the
    /// representative.
    private func mergedPairs(_ pairs: [SourceAppPair]) -> [SourceAppPair] {
        func normalizedName(_ app: AltStoreSourceApp) -> String {
            app.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        func isCompat(_ app: AltStoreSourceApp) -> Bool {
            app.bundleIdentifier.hasPrefix("lc.compat.")
        }
        func key(_ app: AltStoreSourceApp) -> String {
            isCompat(app) ? "name:\(normalizedName(app))" : "bid:\(app.bundleIdentifier)"
        }
        var order: [String] = []
        var groups: [String: [SourceAppPair]] = [:]
        for pair in pairs {
            let k = key(pair.app)
            if groups[k] == nil { order.append(k) }
            groups[k, default: []].append(pair)
        }
        var nameToBidKey: [String: String] = [:]
        for k in order where k.hasPrefix("bid:") {
            if let first = groups[k]?.first {
                nameToBidKey[normalizedName(first.app)] = k
            }
        }
        var finalOrder: [String] = []
        var finalGroups: [String: [SourceAppPair]] = [:]
        for k in order {
            var target = k
            if k.hasPrefix("name:"), let bidKey = nameToBidKey[String(k.dropFirst(5))] {
                target = bidKey
            }
            if finalGroups[target] == nil { finalOrder.append(target) }
            finalGroups[target, default: []].append(contentsOf: groups[k] ?? [])
        }
        func better(_ a: SourceAppPair, _ b: SourceAppPair) -> Bool {
            let aOK = a.app.latestVersion != nil && !a.app.isLocked
            let bOK = b.app.latestVersion != nil && !b.app.isLocked
            if aOK != bOK { return aOK }
            let aReal = !isCompat(a.app), bReal = !isCompat(b.app)
            if aReal != bReal { return aReal }
            let av = a.app.latestVersion?.version ?? ""
            let bv = b.app.latestVersion?.version ?? ""
            if av != bv { return lcIsVersion(av, newerThan: bv) }
            return (a.app.latestVersion?.releaseDate ?? .distantPast) >
                   (b.app.latestVersion?.releaseDate ?? .distantPast)
        }
        return finalOrder.compactMap { k in
            guard let group = finalGroups[k], !group.isEmpty else { return nil }
            let sorted = group.sorted(by: better)
            var rep = sorted[0]
            rep.alternates = Array(sorted.dropFirst())
            return rep
        }
    }

    // MARK: - Memoized row lists

    /// Rebuilds whichever memoized lists' inputs moved
    /// (see LCSourcesListMemo). Runs at the top of
    /// body; with nothing changed it costs one small
    /// installed-table build and a few key compares.
    private func refreshListMemoIfNeeded() {
        let installed = installedByBundleTable()
        listMemo.installedByBundle = installed
        // Order-independent signature of the installed
        // set (bundle id + version per app): the
        // updates list depends on exactly this.
        var installedSignature = 0
        for (bundleID, model) in installed {
            var hasher = Hasher()
            hasher.combine(bundleID)
            hasher.combine(model.version)
            installedSignature ^= hasher.finalize()
        }

        let revision = viewModel.contentRevision
        if listMemo.revision != revision {
            listMemo.revision = revision
            var perSource: [URL: [SourceAppPair]] = [:]
            var flat: [SourceAppPair] = []
            for item in viewModel.enabledSources {
                guard let source = item.source else { continue }
                let pairs = source.apps.map { SourceAppPair(sourceURL: item.url, source: source, app: $0) }
                perSource[item.url] = mergedPairs(pairs)
                flat.append(contentsOf: pairs)
            }
            listMemo.perSourcePairs = perSource
            // Same app in several sources merges into one
            // card before the date sort (Jonny 2026-12-13).
            // The sort is stable, so same-date apps keep
            // source order.
            listMemo.flatDatePairs = mergedPairs(flat).sorted { a, b in
                (a.app.latestVersion?.releaseDate ?? .distantPast) > (b.app.latestVersion?.releaseDate ?? .distantPast)
            }
            listMemo.chipKey = ""
            listMemo.searchKey = ""
            listMemo.updateKey = ""
        }

        let chipSortRaw = selectedChipItem.map { sortMode(for: $0).rawValue } ?? ""
        let chipKey = "\(revision)|\(selectedSourceChip?.absoluteString ?? "")|\(chipSortRaw)"
        if listMemo.chipKey != chipKey {
            listMemo.chipKey = chipKey
            if let item = selectedChipItem, let pairs = listMemo.perSourcePairs[item.url] {
                listMemo.chipPairs = sortMode(for: item) == .recentlyUpdated
                    ? pairs.sorted { a, b in
                        (a.app.latestVersion?.releaseDate ?? .distantPast) > (b.app.latestVersion?.releaseDate ?? .distantPast)
                    }
                    : pairs
            } else {
                listMemo.chipPairs = []
            }
        }

        let searchKey = "\(revision)|\(sourcesSearchContext.debouncedQuery)"
        if listMemo.searchKey != searchKey {
            listMemo.searchKey = searchKey
            let query = sourcesSearchContext.debouncedQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if query.isEmpty {
                listMemo.searchResults = []
            } else {
                var results: [SourceAppPair] = []
                for item in viewModel.enabledSources {
                    guard let pairs = listMemo.perSourcePairs[item.url] else { continue }
                    for pair in pairs where appMatches(pair.app, lowercasedQuery: query) {
                        results.append(pair)
                    }
                }
                listMemo.searchResults = mergedPairs(results)
            }
        }

        let updateKey = "\(revision)|\(installedSignature)|\(ignoreTick)"
        if listMemo.updateKey != updateKey {
            listMemo.updateKey = updateKey
            listMemo.updatable = computeUpdatableApps(installedByBundle: installed)
            listMemo.badgeCount = listMemo.updatable.filter { !LCSourceUpdateIgnore.isIgnored(app: $0.app) }.count
        }
    }

    /// Installed apps whose source offers a newer version, across all
    /// sources. One entry per bundle id (the newest offer wins), in
    /// first-appearance order. Ignored versions stay in this list —
    /// the updates segment shows them with an Ignored button — but
    /// the badge count and Update All skip them (Ann 2026-11-27).
    private func computeUpdatableApps(installedByBundle: [String: LCAppModel]) -> [SourceAppPair] {
        var bestByBundle: [String: SourceAppPair] = [:]
        var order: [String] = []
        for item in viewModel.enabledSources {
            guard let pairs = listMemo.perSourcePairs[item.url] else { continue }
            for pair in pairs {
                let app = pair.app
                guard let latest = app.latestVersion,
                      let installed = installedByBundle[app.bundleIdentifier],
                      lcIsVersion(latest.version, newerThan: installed.version) else { continue }
                if let existing = bestByBundle[app.bundleIdentifier],
                   let existingLatest = existing.app.latestVersion {
                    if lcIsVersion(latest.version, newerThan: existingLatest.version) {
                        bestByBundle[app.bundleIdentifier] = pair
                    }
                } else {
                    bestByBundle[app.bundleIdentifier] = pair
                    order.append(app.bundleIdentifier)
                }
            }
        }
        return order.compactMap { bestByBundle[$0] }
    }

    func ignoreUpdate(for app: AltStoreSourceApp, announce: Bool = true) {
        guard let version = app.latestVersion?.version else { return }
        LCSourceUpdateIgnore.setIgnoredVersion(version, for: app.bundleIdentifier)
        ignoreTick += 1
        // The reminder bar confirms it, with an undo
        // (Ann 2026-11-27): the undo itself stays quiet,
        // it just puts things back.
        if announce {
            showToast(.success, "lc.sources.toast.ignored %@".localizeWithFormat(app.name)) {
                unignoreUpdate(for: app, announce: false)
            }
        }
    }

    /// Lifts an ignore (Ann 2026-11-27): offered by the
    /// updates segment's Ignored button and by either
    /// segment's long-press menu.
    func unignoreUpdate(for app: AltStoreSourceApp, announce: Bool = true) {
        LCSourceUpdateIgnore.setIgnoredVersion(nil, for: app.bundleIdentifier)
        ignoreTick += 1
        if announce {
            showToast(.success, "lc.sources.toast.unignored %@".localizeWithFormat(app.name)) {
                ignoreUpdate(for: app, announce: false)
            }
        }
    }

    // MARK: - Row actions

    /// Open launches right here, no tab switch (Ann
    /// 2026-12-13). The old writing stuffed a launch URL
    /// into sharedModel.deepLink and then switched to
    /// the apps tab — but this view's own
    /// onChange(deepLink) fired while the tab was still
    /// .sources, consumed and cleared the link it could
    /// not handle, and the apps tab arrived to an empty
    /// mailbox: jump, no launch. runApp lives on the
    /// model and is tab-agnostic (multitask
    /// bring-to-front included), so call it directly,
    /// with the same lock check the apps tab wraps
    /// around it.
    private func launchInstalledApp(_ app: AltStoreSourceApp) {
        // The button only reads Open when a model exists,
        // so a miss here is a race with an uninstall —
        // stay silent rather than toast about an app the
        // row is about to stop offering.
        guard let model = installedModel(for: app.bundleIdentifier) else {
            return
        }
        guard !launchingBundleIDs.contains(app.bundleIdentifier) else {
            return
        }
        launchingBundleIDs.insert(app.bundleIdentifier)
        Task { @MainActor in
            defer { launchingBundleIDs.remove(app.bundleIdentifier) }
            do {
                if model.appInfo.isLocked && !sharedModel.isHiddenAppUnlocked {
                    guard try await LCUtils.authenticateUser() else {
                        return
                    }
                }
                try await model.runApp()
            } catch {
                showToast(.error, error.localizedDescription)
            }
        }
    }

    private func copyLatestDownloadURL(_ app: AltStoreSourceApp) {
        if let url = app.latestVersion?.downloadURL {
            UIPasteboard.general.string = url.absoluteString
            // The copy used to land in silence, unlike
            // every neighbouring action (Ann 2026-11-29
            // audit): the reminder bar confirms it.
            showToast(.success, "已复制，打开SideStore自动签名安装")
        }
    }

    /// Long-press "SideStore 签名安装" (Ann 2026-12-12,
    /// identity handoff 2026-12-14): hand SideStore the
    /// download link together with the app's bundle ID,
    /// name and version over its install deep link, so
    /// an already-installed app's own row carries the
    /// download/install progress (overwrite style)
    /// instead of a brand-new temporary card. The bare
    /// link is still copied as a fallback. Combined
    /// build goes through the same deep-link path an
    /// external sidestore:// URL takes (apps tab, then
    /// the built-in SideStore launches with the URL);
    /// standalone opens the standalone SideStore.
    private func sideStoreSignInstall(_ app: AltStoreSourceApp) {
        guard let url = app.latestVersion?.downloadURL else { return }
        // Strict encoding: URLComponents leaves & and
        // = inside query values alone, which would
        // shred a download URL carrying its own query.
        let strictQuery = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?"))
        func encoded(_ value: String) -> String {
            value.addingPercentEncoding(withAllowedCharacters: strictQuery) ?? value
        }
        var query = "url=\(encoded(url.absoluteString))&bundleID=\(encoded(app.bundleIdentifier))&name=\(encoded(app.name))"
        if let version = app.latestVersion?.version {
            query += "&version=\(encoded(version))"
        }
        guard let sideStoreURL = URL(string: "sidestore://install?\(query)") else { return }
        UIPasteboard.general.string = url.absoluteString
        if UserDefaults.sideStoreExist() {
            withAnimation {
                sharedModel.selectedTab = .apps
            }
            // Next runloop, so the app list's deep-link
            // handler already sees the apps tab selected
            // (its guard drops links for other tabs).
            DispatchQueue.main.async {
                sharedModel.deepLink = sideStoreURL
            }
        } else {
            UIApplication.shared.open(sideStoreURL) { [self] success in
                if !success {
                    showToast(.error, "未找到SideStore，链接已复制")
                }
            }
        }
    }

    private func updateAll() {
        // Ignored versions are skipped (Ann 2026-11-27):
        // ignoring means "not this one", and Update All
        // used to steamroll straight over it.
        let items: [[String: Any]] = listMemo.updatable.filter { !LCSourceUpdateIgnore.isIgnored(app: $0.app) }.compactMap { entry in
            guard let downloadURL = entry.app.latestVersion?.downloadURL else { return nil }
            var item: [String: Any] = ["url": downloadURL, "name": entry.app.name, "bundleID": entry.app.bundleIdentifier]
            if let iconURL = entry.app.iconURL {
                item["iconURL"] = iconURL
            }
            if let versionString = entry.app.latestVersion?.version {
                item["version"] = versionString
            }
            return item
        }
        guard !items.isEmpty else { return }
        // Stays on the updates page like a single install (Ann
        // 2026-11-25): every row's ring shows its own progress.
        NotificationCenter.default.post(name: NSNotification.InstallAppQueueNotification, object: ["items": items])
    }

    /// Refresh all sources in the background at most once per
    /// 30 minutes when the sources page is shown (Ann 2026-11-22:
    /// was 5 minutes). The throttle reads the persisted last-refresh
    /// time stamped by refreshAllSources itself — the previous
    /// @State-based clock did not survive this view being recreated,
    /// so the page silently refreshed on every visit.
    private func autoRefreshSourcesIfNeeded() {
        guard sharedModel.selectedTab == .sources, !viewModel.isRefreshingAll else { return }
        let last = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: AltStoreSourcesViewModel.lastFullRefreshKey))
        guard Date().timeIntervalSince(last) > 1800 else { return }
        Task { await viewModel.refreshAllSources() }
    }

    private func publishBadgeCount() {
        // 只在真的变了时才写：写这个键会让标签页重跑并重建
        // 本页面，没变化时反复写只是白白增加撞上重建竞态的
        // 机会（整页空白问题的一半在触发端）。
        let count = updateBadgeCount
        guard UserDefaults.standard.integer(forKey: "LCSourceUpdateBadgeCount") != count else { return }
        UserDefaults.standard.set(count, forKey: "LCSourceUpdateBadgeCount")
    }

    // MARK: - Per-source sort

    /// Session overrides for the per-source sort modes;
    /// the persisted values live in LCSourceAppSort.
    @State private var sourceSortModes: [String: LCSourceAppSort] = [:]

    private func sortMode(for item: AltStoreSourcesViewModel.SourceItem) -> LCSourceAppSort {
        sourceSortModes[item.url.absoluteString] ?? LCSourceAppSort.storedMode(for: item.url)
    }

    private func setSortMode(_ mode: LCSourceAppSort, for item: AltStoreSourcesViewModel.SourceItem) {
        sourceSortModes[item.url.absoluteString] = mode
        LCSourceAppSort.storeMode(mode, for: item.url)
    }

    // MARK: - Search filtering

    /// Whether the given segment's search is active (its own
    /// query, debounced — Ann 2026-11-26: each segment
    /// searches only itself and keeps its own query).
    private func isFiltering(_ context: SearchContext) -> Bool {
        !context.debouncedQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func appMatches(_ app: AltStoreSourceApp, lowercasedQuery: String) -> Bool {
        if app.name.lowercased().contains(lowercasedQuery) {
            return true
        }
        if app.bundleIdentifier.lowercased().contains(lowercasedQuery) {
            return true
        }
        if let developer = app.developerName?.lowercased(), developer.contains(lowercasedQuery) {
            return true
        }
        if let subtitle = app.subtitle?.lowercased(), subtitle.contains(lowercasedQuery) {
            return true
        }
        return false
    }

    /// Adds a source and hands back the failure text, if
    /// any (Ann 2026-11-27 audit): the Manage Sources
    /// sheet shows it inline under its input, while the
    /// deep-link path turns it into the page's alert.
    @MainActor
    private func handleAddSource(_ rawValue: String) async -> String? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "lc.sources.error.invalidUrl".loc }
        let error = await viewModel.addSource(from: trimmed)
        if error == nil {
            // Land on the new source's chip, so closing
            // the manage sheet shows what was just added
            // instead of the all-sources mix (Ann
            // 2026-11-29 audit).
            selectedSourceChip = viewModel.sources.first { $0.url == URL(string: trimmed) }?.id
        }
        return error
    }
    
    @MainActor
    private func install(app: AltStoreSourceApp, version: AltStoreSourceAppVersion? = nil) {
        guard let downloadURL = (version ?? app.latestVersion)?.downloadURL else {
            errorMessage = "lc.sources.error.missingDownload".loc
            return
        }
        // A complete copy of exactly this version already
        // in the downloads library installs from disk
        // instead of downloading again (Ann 2026-11-27
        // audit): the main button's cloud form only covers
        // the latest version, so the version list's
        // Install used to re-download a package the
        // library already held.
        if let versionString = (version ?? app.latestVersion)?.version,
           let stored = LCDownloadStore.shared.packages.first(where: { $0.isComplete && $0.bundleID == app.bundleIdentifier && $0.version == versionString }) {
            NotificationCenter.default.post(name: NSNotification.InstallLocalFileNotification, object: LCDownloadStore.shared.fileURL(for: stored))
            return
        }
        // Installing over an installed app is an update: replace in place
        // without the which-bundle prompt.
        let autoReplace = installedModel(for: app.bundleIdentifier) != nil
        // No tab jump and no delay (Ann 2026-11-25): the install
        // queue runs fine from any tab, the replace prompt is a
        // global UIKit alert now, and the row's own button turns
        // into the progress ring — the user stays on the source.
        var payload: [String: Any] = ["url": downloadURL, "autoReplace": autoReplace, "name": app.name, "bundleID": app.bundleIdentifier]
        if let iconURL = app.iconURL {
            payload["iconURL"] = iconURL
        }
        if let versionString = (version ?? app.latestVersion)?.version {
            payload["version"] = versionString
        }
        NotificationCenter.default.post(name: NSNotification.InstallAppNotification, object: payload)
    }
    
    func handleURL(url : URL) {
        if url.host == "source" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                var sourceUrl : String? = nil
                for queryItem in components.queryItems ?? [] {
                    if queryItem.name == "url", let installUrl1 = queryItem.value {
                        sourceUrl = installUrl1
                    }
                }
                if let sourceUrl {
                    DataManager.shared.model.selectedTab = .sources
                    Task {
                        if let error = await handleAddSource(sourceUrl) {
                            errorMessage = error
                        }
                    }
                }
            }
        }
    }
}
