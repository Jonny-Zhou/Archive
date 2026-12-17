//
//  ContentView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/21.
//

import Combine
import SwiftUI
import UniformTypeIdentifiers

class SearchContext: ObservableObject {
    @Published var query: String = ""
    @Published var debouncedQuery: String = ""
    @Published var isTyping: Bool = false

    private var cancellables = Set<AnyCancellable>()

    init() {
        $query
            .debounce(for: .seconds(0.2), scheduler: DispatchQueue.main)
            .sink { [weak self] value in
                self?.isTyping = true
                self?.debouncedQuery = value
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    self?.isTyping = false
                }
            }
            .store(in: &cancellables)
    }
}

struct AppReplaceOption : Hashable {
    var isReplace: Bool
    var nameOfFolderToInstall: String
    var appToReplace: LCAppModel?
}

/// The Apps tab's 显示模式. Two layouts, both
/// launching on tap and keeping the long-press menu:
/// 列表模式 is two columns of app cards (icon left,
/// name/version/size), 网格模式 is the home-screen
/// style four-across icon grid.
enum LCAppDisplayMode: String, CaseIterable {
    case list
    case grid

    /// Maps a stored value onto the current modes.
    /// Pre-.9 builds stored 列表×1/×2 and 网格×3/4/5
    /// under the same defaults key; those fold into
    /// 列表模式 and 网格模式 respectively, and anything
    /// unrecognized (including a fresh install) lands
    /// on 网格模式.
    init(migratingRawValue rawValue: String) {
        switch rawValue {
        case "list", "list1", "list2":
            self = .list
        default:
            self = .grid
        }
    }

    var titleKey: String {
        "lc.appList.displayMode.\(rawValue)"
    }

    var systemImage: String {
        switch self {
        case .list: return "list.bullet"
        case .grid: return "square.grid.3x3"
        }
    }
}

struct LCAppListView : View, LCAppBannerDelegate, LCAppModelDelegate {
    @State var didAppear = false
    /// Bumped when a background-generated icon lands,
    /// so the SideStore toolbar icon swaps its interim
    /// image for the real one.
    @State private var iconRefreshTick = 0
    // ipa choosing stuff
    @State var choosingIPA = false
    @State var errorShow = false
    @State var errorInfo = ""
    
    // ipa installing stuff. Queued installs, their
    // download orchestration and their progress (both
    // phases) live on SharedModel; this view only runs
    // the serial install step over files the model
    // reports downloaded.
    @State var installObserver : NSKeyValueObservation?
    @State private var isProcessingInstallQueue = false
    @Environment(\.scenePhase) private var scenePhase
    
    private var installReplaceAlert: AlertHelper<AppReplaceOption> { sharedModel.installReplaceAlert }
    
    @State var webViewOpened = false
    @State var webViewURL : URL = URL(string: "about:blank")!
    @StateObject private var webViewUrlInput = InputHelper()
    
    @StateObject private var installUrlInput = InputHelper()
    
    @State private var jitLog = ""
    @StateObject private var jitAlert = YesNoHelper()
    
    @StateObject private var runWhenMultitaskAlert = YesNoHelper()
    
    @StateObject private var generatedIconStyleSelector = AlertHelper<GeneratedIconStyle>()
    
    @State var safariViewOpened = false
    @State var safariViewURL = URL(string: "https://google.com")!
    
    @State private var navigateTo : AnyView?
    @State private var isNavigationActive = false
    
    @State private var helpPresent = false
    
    @State private var customSortViewPresent = false
    
    @EnvironmentObject private var sharedModel : SharedModel
    @EnvironmentObject private var sharedAppSortManager : LCAppSortManager
    
    @AppStorage("LCMultitaskMode", store: LCUtils.appGroupUserDefault) var multitaskMode: MultitaskMode = .virtualWindow
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) private var darkModeIcon = false
    @AppStorage("iconFollowSystem", store: LCUtils.appGroupUserDefault) private var iconFollowSystem = true
    @Environment(\.colorScheme) private var colorScheme
    // Read so rotation re-renders the grid with a
    // column count for the new window width.
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var effectiveDarkModeIcon: Bool { iconFollowSystem ? colorScheme == .dark : darkModeIcon }
    /// Stored as the raw string so pre-.9 values
    /// (list1/list2/grid3/grid4/grid5) survive to be
    /// migrated by LCAppDisplayMode(migratingRawValue:)
    /// instead of silently resetting to the default.
    @AppStorage("LCAppDisplayMode", store: LCUtils.appGroupUserDefault) var displayModeRawValue: String = LCAppDisplayMode.grid.rawValue

    var displayMode: LCAppDisplayMode {
        LCAppDisplayMode(migratingRawValue: displayModeRawValue)
    }
    
    @State private var isViewAppeared = false
    
    @ObservedObject var searchContext: SearchContext = SearchContext()
    var sortedApps: [LCAppModel] {
        return sharedAppSortManager.sortedApps
    }
    
    var sortedHiddenApps: [LCAppModel] {
        return sharedAppSortManager.sortedHiddenApps
    }
    
    var filteredApps: [LCAppModel] {
        let apps = sortedApps
        if searchContext.debouncedQuery.isEmpty {
            return apps
        } else {
            return apps.filter { app in
                app.appInfo.displayName().localizedCaseInsensitiveContains(searchContext.debouncedQuery) ||
                app.appInfo.bundleIdentifier()!.localizedCaseInsensitiveContains(searchContext.debouncedQuery)
            }
        }
    }
    
    var filteredHiddenApps: [LCAppModel] {
        let apps = sortedHiddenApps
        if searchContext.debouncedQuery.isEmpty || !sharedModel.isHiddenAppUnlocked {
            return apps
        } else {
            return apps.filter { app in
                app.appInfo.displayName().localizedCaseInsensitiveContains(searchContext.debouncedQuery) ||
                app.appInfo.bundleIdentifier()!.localizedCaseInsensitiveContains(searchContext.debouncedQuery)
            }
        }
    }
    
    init() {
    }

    /// The app cells in the chosen 显示模式. Locked
    /// (hidden, not yet authenticated) apps render as
    /// skeletons in the same layout, so unlocking
    /// doesn't shift anything. Both layouts render
    /// through LCAppBanner, whose view controller owns
    /// the tap/scroll discrimination (a scroll starting
    /// on a cell never launches) and the long-press
    /// context menu.
    @ViewBuilder
    private func appCells(_ apps: [LCAppModel], locked: Bool) -> some View {
        switch displayMode {
        case .list:
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                spacing: 12
            ) {
                ForEach(apps, id: \.self) { app in
                    if locked {
                        LCAppSkeletonCell(layout: .card)
                    } else {
                        LCAppBanner(appModel: app, delegate: self, layout: .card)
                    }
                }
            }
        case .grid:
            // Columns adapt to the icon size tier:
            // every cell keeps room for the icon
            // plus the update badge's overhang, so
            // badges never clip or overlap the
            // neighboring cell at any tier.
            let _ = (horizontalSizeClass, verticalSizeClass)
            let windowWidth = LCAppIconSizeSetting.currentWindowSize.width
            let columns = LCAppIconSizeSetting.gridColumnCount(availableWidth: windowWidth - 16)
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: LCAppIconSizeSetting.gridSpacing),
                    count: columns
                ),
                spacing: 16
            ) {
                ForEach(apps, id: \.self) { app in
                    if locked {
                        LCAppSkeletonCell(layout: .grid)
                    } else {
                        LCAppBanner(appModel: app, delegate: self, layout: .grid)
                    }
                }
            }
        }
    }
    
    var body: some View {
        NavigationView {
            ScrollView {
                NavigationLink(
                    destination: navigateTo,
                    isActive: $isNavigationActive,
                    label: {
                        EmptyView()
                })
                .hidden()
                
                if !visiblePendingInstalls.isEmpty {
                    LazyVStack(spacing: 12) {
                        ForEach(visiblePendingInstalls) { pending in
                            pendingInstallBanner(pending)
                        }
                    }
                    .padding([.horizontal, .top])
                }

                appCells(filteredApps, locked: false)
                    .padding(EdgeInsets(top: 16, leading: displayMode == .grid ? 8 : 16, bottom: 16, trailing: displayMode == .grid ? 8 : 16))
                    .animation(searchContext.isTyping ? nil : .easeInOut, value: filteredApps)
                    .animation(.easeInOut, value: displayMode)

                VStack {
                    if LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding") {
                        if sharedModel.isHiddenAppUnlocked {
                            VStack(spacing: 12) {
                                HStack {
                                    Text("lc.appList.hiddenApps".loc)
                                        .font(.system(.title2).bold())
                                    Spacer()
                                }

                                appCells(filteredHiddenApps, locked: false)
                            }
                            .padding(EdgeInsets(top: 16, leading: displayMode == .grid ? 8 : 16, bottom: 16, trailing: displayMode == .grid ? 8 : 16))
                            .transition(.opacity)
                            .animation(searchContext.isTyping ? nil : .easeInOut, value: filteredHiddenApps)
                            
                            if sharedModel.hiddenApps.count == 0 {
                                Text("lc.appList.hideAppTip".loc)
                                    .foregroundStyle(.gray)
                            }
                        }
                    } else if sharedModel.hiddenApps.count > 0 {
                        VStack(spacing: 12) {
                            HStack {
                                Text("lc.appList.hiddenApps".loc)
                                    .font(.system(.title2).bold())
                                Spacer()
                            }
                            appCells(filteredHiddenApps, locked: !sharedModel.isHiddenAppUnlocked)
                                .animation(.easeInOut, value: sharedModel.isHiddenAppUnlocked)
                                .onTapGesture {
                                    Task { await authenticateUser() }
                                }
                        }
                        .padding(EdgeInsets(top: 16, leading: displayMode == .grid ? 8 : 16, bottom: 16, trailing: displayMode == .grid ? 8 : 16))
                        .animation(searchContext.isTyping ? nil : .easeInOut, value: filteredHiddenApps)
                    }

                    let appCount = sharedModel.isHiddenAppUnlocked ? filteredApps.count + filteredHiddenApps.count : filteredApps.count
                    Text(appCount > 0 || searchContext.debouncedQuery != "" ? "lc.appList.appCounter %lld".localizeWithFormat(appCount) : (sharedModel.multiLCStatus == 2 ? "lc.appList.convertToSharedToShowInLC2".loc : "lc.appList.installTip".loc))
                        .padding(.horizontal)
                        .foregroundStyle(.gray)
                        .animation(searchContext.isTyping ? nil : .easeInOut, value: appCount)
                        .onTapGesture(count: 3) {
                            Task { await authenticateUser() }
                        }
                }.animation(searchContext.isTyping ? nil : .easeInOut, value: LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding"))

                if sharedModel.multiLCStatus == 2 {
                    Text("lc.appList.manageInPrimaryTip".loc).foregroundStyle(.gray).padding()
                }

            }
            .coordinateSpace(name: "scroll")
            // The chosen wallpaper behind the app list only;
            // the other tabs keep the default background.
            .background {
                LCWallpaperBackgroundView()
            }
            .onAppear {
                if !didAppear {
                    onAppear()
                }
            }
            
            .navigationTitle("lc.appList.myApps".loc)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if sharedModel.multiLCStatus != 2 {
                        if sharedModel.installQueue.isEmpty {
                            Menu {
                                
                                Button("lc.appList.installFromIpa".loc, systemImage: "doc.badge.plus", action: {
                                    choosingIPA = true
                                })
                                Button("lc.appList.installFromUrl".loc, systemImage: "link.badge.plus", action: {
                                    Task{ await startInstallFromUrl() }
                                })
                            } label: {
                                Label("lc.common.add".loc, systemImage: "plus")
                            }
                            
                        } else {
                            ProgressView().progressViewStyle(.circular).padding(.horizontal, 8)
                        }
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    if(UserDefaults.sideStoreExist()) {
                        Button {
                            LCUtils.openSideStore(delegate: self)
                        } label: {
                            IconImageView(icon: BuiltInSideStoreAppInfo.shared.iconIsDarkIcon(effectiveDarkModeIcon))
                                .frame(width: UIFont.preferredFont(forTextStyle: .body).lineHeight, height: UIFont.preferredFont(forTextStyle: .body).lineHeight)
                                .id(iconRefreshTick)
                                .onReceive(NotificationCenter.default.publisher(for: .LCAppIconDidGenerate)) { _ in
                                    iconRefreshTick += 1
                                }

                        }
                    } else {
                        Button("lc.appList.help".loc, systemImage: "questionmark") {
                            helpPresent = true
                        }
                    }
                    

                }
                
                ToolbarItem(placement: .topBarTrailing) {
                    Button("lc.appList.openLink".loc, systemImage: "link", action: {
                        Task { await onOpenWebViewTapped() }
                    })
                }
                
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("lc.appList.sortBy".loc, selection: $sharedAppSortManager.appSortType) {
                            ForEach(AppSortType.allCases, id: \.self) { sortType in
                                Label(sortType.displayName, systemImage: sortType.systemImage)
                                    .tag(sortType)
                            }
                        }
                        .onChange(of: sharedAppSortManager.appSortType) { newValue in
                            if sharedAppSortManager.appSortType == .custom {
                                customSortViewPresent = true
                            }
                        }
                        if sharedAppSortManager.appSortType == .custom {
                            Divider()

                            Button {
                                customSortViewPresent = true
                            } label: {
                                Label("lc.appList.sort.customManage".loc, systemImage: "slider.horizontal.3")
                            }
                        }
                        Divider()
                        Picker("lc.appList.displayMode".loc, selection: Binding(
                            get: { displayMode },
                            set: { displayModeRawValue = $0.rawValue }
                        )) {
                            ForEach(LCAppDisplayMode.allCases, id: \.self) { mode in
                                Label(mode.titleKey.loc, systemImage: mode.systemImage)
                                    .tag(mode)
                            }
                        }
                    } label: {
                        Label("lc.appList.sortBy".loc, systemImage: "line.3.horizontal.decrease.circle")
                    }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .alert("lc.common.error".loc, isPresented: $errorShow){
            Button("lc.common.ok".loc, action: {
            })
            Button("lc.common.copy".loc, action: {
                copyError()
            })
        } message: {
            Text(errorInfo)
        }
        .betterFileImporter(isPresented: $choosingIPA, types: [.ipa, .tipa], multiple: false, callback: { fileUrls in
            Task { await startInstallApp(fileUrls[0]) }
        }, onDismiss: {
            choosingIPA = false
        })
        .alert("lc.webView.runApp".loc, isPresented: $runWhenMultitaskAlert.show) {
            Button(role: .destructive) {
                runWhenMultitaskAlert.close(result: true)
            } label: {
                Text("lc.common.continue".loc)
            }
            Button("lc.common.cancel".loc, role: .cancel) {
                runWhenMultitaskAlert.close(result: false)
            }
        } message: {
            Text("lc.appBanner.confirmRunWhenMultitasking".loc)
        }
        .alert("lc.appList.generatedIconStyleSelector.title".loc, isPresented:$generatedIconStyleSelector.show) {
            Button {
                generatedIconStyleSelector.close(result: .Light)
            } label: {
                Text("lc.appList.generatedIconStyleSelector.light".loc)
            }
            Button {
                generatedIconStyleSelector.close(result: .Dark)
            } label: {
                Text("lc.appList.generatedIconStyleSelector.dark".loc)
            }
            Button {
                generatedIconStyleSelector.close(result: .Original)
            } label: {
                Text("lc.appList.generatedIconStyleSelector.original".loc)
            }
            Button("lc.common.cancel".loc, role: .cancel) {
                generatedIconStyleSelector.close(result: nil)
            }
        }
        .textFieldAlert(
            isPresented: $webViewUrlInput.show,
            title:  "lc.appList.enterUrlTip".loc,
            text: $webViewUrlInput.initVal,
            placeholder: "scheme://",
            action: { newText in
                webViewUrlInput.close(result: newText)
            },
            actionCancel: {_ in
                webViewUrlInput.close(result: nil)
            }
        )
        .textFieldAlert(
            isPresented: $installUrlInput.show,
            title:  "lc.appList.installUrlInputTip".loc,
            text: $installUrlInput.initVal,
            placeholder: "https://",
            action: { newText in
                installUrlInput.close(result: newText)
            },
            actionCancel: {_ in
                installUrlInput.close(result: nil)
            }
        )
        .sheet(isPresented: $jitAlert.show, onDismiss: {
            jitAlert.close(result: false)
        }) {
            JITEnablingModal
        }
        .onChange(of: jitAlert.show) { newValue in
            sharedModel.isJITModalOpen = newValue
        }
        .fullScreenCover(isPresented: $webViewOpened) {
            LCWebView(url: $webViewURL, isPresent: $webViewOpened, itmsServicesHandler: { urlStr in
                await installFromPlist(urlStr: urlStr)
            })
        }
        .fullScreenCover(isPresented: $safariViewOpened) {
            SafariView(url: $safariViewURL)
        }
        .sheet(isPresented: $helpPresent) {
            LCHelpView(isPresent: $helpPresent)
        }
        .sheet(isPresented: $customSortViewPresent) {
            LCCustomSortView()
        }
        .onAppear() {
            // Deep links and queued installs are consumed
            // whenever this list mounts or observes a change,
            // regardless of which tab was selected when they
            // arrived (cold start included): the model holds
            // them until consumed here.
            if !isViewAppeared {
                if let webpageUrlStr = UserDefaults.standard.string(forKey: "webPageToOpen") {
                    Task { await openWebView(urlString: webpageUrlStr) }
                    UserDefaults.standard.set(nil, forKey: "webPageToOpen")
                }
                isViewAppeared = true
            }
            consumeDeepLinkIfMine()
            processInstallQueueSoon()
        }
        .onChange(of: sharedModel.deepLink) { _ in
            consumeDeepLinkIfMine()
        }
        .onChange(of: sharedModel.installQueue.map(\.id)) { _ in
            processInstallQueueSoon()
        }
        .onChange(of: sharedModel.downloadedFiles) { _ in
            processInstallQueueSoon()
        }
        .onChange(of: scenePhase) { phase in
            // Downloads that finished in the background
            // install on return to the foreground.
            if phase == .active {
                processInstallQueueSoon()
            }
        }
        .onDrop(of: [.url], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, error in
                guard let url else { return }
                Task {
                    guard let urlToOpen = await webViewUrlInput.open(initVal: url.absoluteString), urlToOpen != "" else {
                        return
                    }
                    await openWebView(urlString: urlToOpen)
                }
            }
            return true
        }
        .searchable(text: $searchContext.query)

    }
    
    var JITEnablingModal : some View {
        NavigationView {
            ScrollViewReader { proxy in
                ScrollView {
                    Text("lc.appBanner.waitForJitMsg".loc)
                        .padding(.vertical)
                        .id(0)
                    
                    HStack {
                        Text(jitLog)
                            .font(.system(size: 12).monospaced())
                            .fixedSize(horizontal: false, vertical: false)
                            .textSelection(.enabled)
                        Spacer()
                    }
                    
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal)
                .onAppear {
                    proxy.scrollTo(0)
                }
            }
            .navigationTitle("lc.appBanner.waitForJitTitle".loc)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("lc.common.cancel".loc, role: .cancel) {
                        jitAlert.close(result: false)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        jitAlert.close(result: true)
                    } label: {
                        Text("lc.appBanner.jitLaunchNow".loc)
                    }
                }
            }
        }
    }
    
    func onOpenWebViewTapped() async {
        guard let urlToOpen = await webViewUrlInput.open(), urlToOpen != "" else {
            return
        }
        await openWebView(urlString: urlToOpen)
        
    }
    func onAppear() {
        // Persist the migrated 显示模式 so the stored
        // value is a current one from here on; reads
        // already map legacy values correctly.
        if displayModeRawValue != displayMode.rawValue {
            displayModeRawValue = displayMode.rawValue
        }
        for app in sharedModel.apps {
            app.delegate = self
        }
        for app in sharedModel.hiddenApps {
            app.delegate = self
        }
        didAppear = true
    }
    
    
    func openWebView(urlString: String) async {
        guard var urlToOpen = URLComponents(string: urlString), urlToOpen.url != nil else {
            errorInfo = "lc.appList.urlInvalidError".loc
            errorShow = true
            return
        }
        if urlToOpen.scheme == nil || urlToOpen.scheme! == "" {
            urlToOpen.scheme = "https"
        }
        
        if urlToOpen.scheme?.lowercased() == "itms-services" {
            await installFromPlist(urlStr: urlString)
            return
        }
        
        if urlToOpen.scheme != "https" && urlToOpen.scheme != "http" {
            var appToLaunch : LCAppModel? = nil
            var appListsToConsider = [sharedModel.apps]
            if sharedModel.isHiddenAppUnlocked || !LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding") {
                appListsToConsider.append(sharedModel.hiddenApps)
            }
            appLoop:
            for appList in appListsToConsider {
                for app in appList {
                    if let schemes = app.appInfo.urlSchemes() {
                        for scheme in schemes {
                            if let scheme = scheme as? String, scheme == urlToOpen.scheme {
                                appToLaunch = app
                                break appLoop
                            }
                        }
                    }
                }
            }


            guard let appToLaunch = appToLaunch else {
                errorInfo = "lc.appList.schemeCannotOpenError %@".localizeWithFormat(urlToOpen.scheme!)
                errorShow = true
                return
            }
            
            if appToLaunch.appInfo.isLocked && !sharedModel.isHiddenAppUnlocked {
                do {
                    if !(try await LCUtils.authenticateUser()) {
                        return
                    }
                } catch {
                    errorInfo = error.localizedDescription
                    errorShow = true
                    return
                }
            }
            
            do {
                try await appToLaunch.runApp(urlStr: urlToOpen.url!.absoluteString)
            } catch {
                errorInfo = error.localizedDescription
                errorShow = true
            }
            
            return
        }
        webViewURL = urlToOpen.url!
        if webViewOpened {
            webViewOpened = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: {
                webViewOpened = true
            })
        } else {
            webViewOpened = true
        }
    }


    
    func startInstallApp(_ fileUrl:URL) async {
        sharedModel.enqueueInstall(PendingInstall(
            name: fileUrl.deletingPathExtension().lastPathComponent,
            phase: .installing,
            downloadURL: fileUrl
        ))
        processInstallQueueSoon()
    }

    // MARK: - Install queue

    /// Queued installs to show on the App tab:
    /// source-initiated installs never appear here
    /// (their progress lives on 软件源 → 下载）; the
    /// rest are hidden while searching unless the
    /// name (or bundle id) matches the query,
    /// mirroring filteredApps.
    private var visiblePendingInstalls: [PendingInstall] {
        let query = searchContext.debouncedQuery
        return sharedModel.installQueue.filter { pending in
            !pending.fromSource
                && (query.isEmpty
                    || pending.name.localizedCaseInsensitiveContains(query)
                    || (pending.bundleId?.localizedCaseInsensitiveContains(query) ?? false))
        }
    }

    private func pendingInstallBanner(_ pending: PendingInstall) -> some View {
        HStack(spacing: 12) {
            SourceIconView(url: pending.iconURL)
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 6) {
                Text(pending.name)
                    .font(.system(size: 16)).bold()
                    .lineLimit(1)
                switch pending.phase {
                case .downloading:
                    if let failureReason = pending.failureReason {
                        Text(failureReason)
                            .font(.system(size: 12))
                            .foregroundColor(.red)
                            .lineLimit(2)
                    } else if pending.downloadProgress >= 0 {
                        ProgressView(value: pending.downloadProgress, total: 1)
                        Text("\(Self.byteCountText(pending.downloadedBytes)) / \(Self.byteCountText(pending.totalBytes))")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    } else {
                        ProgressView()
                        Text("lc.download.downloading".loc)
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                case .installing:
                    ProgressView(value: pending.installProgress, total: 1)
                    Text(pending.installStage == .signing ? "lc.progress.signing %lld".localizeWithFormat(Int(pending.installProgress * 100)) : "lc.progress.installing %lld".localizeWithFormat(Int(pending.installProgress * 100)))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                case .awaitingChoice:
                    ProgressView()
                    Text("lc.appList.waitingChoice".loc)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if pending.isFailed {
                Button {
                    sharedModel.retryInstall(id: pending.id)
                } label: {
                    Text("lc.download.retry".loc)
                }
                .buttonStyle(.bordered)
                Button(role: .destructive) {
                    cancelPendingInstall(pending)
                } label: {
                    Text("lc.common.cancel".loc)
                }
                .buttonStyle(.bordered)
            } else if pending.phase == .downloading {
                Button(role: .destructive) {
                    cancelPendingInstall(pending)
                } label: {
                    Text("lc.common.cancel".loc)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding()
        .frame(height: 88)
        .background {
            RoundedRectangle(cornerSize: CGSize(width: 22, height: 22))
                .fill(Color(uiColor: .secondarySystemBackground))
        }
        .id(pending.id)
    }

    private static func byteCountText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(bytes, 0), countStyle: .file)
    }

    /// Cancelling stops the download but keeps its partial
    /// data, so installing the same app again resumes where
    /// it left off.
    private func cancelPendingInstall(_ pending: PendingInstall) {
        sharedModel.cancelInstall(id: pending.id)
    }

    /// Consumes the model's pending deep link when it
    /// belongs to this list (install / launch / web-page /
    /// file / SideStore links), whichever tab was selected
    /// when it arrived. Source and certificate links are
    /// left for their own views.
    private func consumeDeepLinkIfMine() {
        guard let link = sharedModel.deepLink else { return }
        let host = link.host?.lowercased()
        let mine = link.isFileURL
            || link.scheme?.lowercased() == "sidestore"
            || host == "livecontainer-launch"
            || host == "install"
            || host == "open-web-page"
            || host == "open-url"
        guard mine else { return }
        sharedModel.deepLink = nil
        handleURL(url: link)
    }

    /// Kicks the install processor. Downloads are
    /// orchestrated by SharedModel (started at
    /// enqueue, owned by the engine), so this only
    /// runs the serial install step over entries
    /// whose files are ready.
    private func processInstallQueueSoon() {
        Task { await processInstallQueue() }
    }

    /// Installs queued entries one at a time.
    /// Downloads proceed in parallel behind it; the
    /// first entry whose file is ready installs next
    /// (a still-downloading head no longer blocks
    /// finished downloads behind it), and failed
    /// downloads are skipped — they wait on their
    /// card for a retry. Only install-step failures
    /// reach the error alert; download failures are
    /// card state, never modal.
    @MainActor
    private func processInstallQueue() async {
        guard !isProcessingInstallQueue else { return }
        isProcessingInstallQueue = true
        defer { isProcessingInstallQueue = false }
        while let head = sharedModel.installQueue.first(where: { pending in
            guard !pending.isFailed else { return false }
            if let downloadURL = pending.downloadURL, downloadURL.isFileURL {
                return true
            }
            if sharedModel.downloadedFiles[pending.id] != nil {
                return true
            }
            if let jobId = pending.downloadJobId,
               LCDownloadEngine.shared.completedFile(jobId: jobId) != nil {
                return true
            }
            return false
        }) {
            let fileURL: URL
            if let downloadURL = head.downloadURL, downloadURL.isFileURL {
                fileURL = downloadURL
            } else if let downloaded = sharedModel.downloadedFiles[head.id] {
                fileURL = downloaded
            } else if let jobId = head.downloadJobId,
                      let completed = LCDownloadEngine.shared.completedFile(jobId: jobId) {
                fileURL = completed
            } else {
                return
            }
            var installed = false
            if fileURL.isFileURL {
                installed = await installLocalFile(fileURL, pendingId: head.id)
            } else {
                do {
                    installed = try await installIpaFile(fileURL, pendingId: head.id)
                } catch {
                    errorInfo = error.localizedDescription
                    errorShow = true
                }
            }
            if installed {
                // The entry must leave the queue before its
                // file is consumed, or the next loop turn
                // would process the same entry again against
                // a deleted file. Idempotent with the
                // removal inside installIpaFile.
                sharedModel.removeInstall(id: head.id)
            }
            if let jobId = head.downloadJobId {
                LCDownloadEngine.shared.consume(jobId: jobId)
            } else if fileURL.isFileURL {
                deleteConsumedLocalFile(fileURL)
            }
            sharedModel.downloadedFiles[head.id] = nil
            if !installed {
                sharedModel.removeInstall(id: head.id)
            }
        }
    }

    /// Local IPA files handed to LC (picker copies, Inbox
    /// drops) are removed after install; anything else on
    /// disk is left alone.
    private func deleteConsumedLocalFile(_ url: URL) {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent().standardizedFileURL
        let inbox = fm.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Inbox").standardizedFileURL
        if directory == inbox || url.standardizedFileURL.path.hasPrefix(fm.temporaryDirectory.standardizedFileURL.path) {
            try? fm.removeItem(at: url)
        }
    }

    /// Installs a local IPA file, resolving the shared-file
    /// bookmark and security-scoped access the way the
    /// direct file-URL flow always has.
    private func installLocalFile(_ url: URL, pendingId: UUID) async -> Bool {
        var installUrl = url
        let fileExtension = installUrl.pathExtension.lowercased()
        if fileExtension != "ipa" && fileExtension != "tipa" {
            errorInfo = "lc.appList.urlFileIsNotIpaError".loc
            errorShow = true
            return false
        }
        let fm = FileManager.default
        var didStartAccessing = false
        if !fm.isReadableFile(atPath: installUrl.path),
           let bookmarkData = LCUtils.appGroupUserDefault.data(forKey: "LCLaunchExtensionFileBookmark") {
            do {
                var isStale = false
                let resolvedURL = try URL(
                    resolvingBookmarkData: bookmarkData,
                    options: URL.BookmarkResolutionOptions(rawValue: 1 << 10),
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                installUrl = resolvedURL
                didStartAccessing = resolvedURL.startAccessingSecurityScopedResource()
            } catch {
                errorInfo = "lc.appList.bookmarkResolveFailed %@".localizeWithFormat(error.localizedDescription)
                errorShow = true
                return false
            }
        }
        if !fm.isReadableFile(atPath: installUrl.path) && !didStartAccessing {
            didStartAccessing = installUrl.startAccessingSecurityScopedResource()
        }
        if !fm.isReadableFile(atPath: installUrl.path) && !didStartAccessing {
            errorInfo = "lc.appList.ipaAccessError".loc
            errorShow = true
            return false
        }
        defer {
            if didStartAccessing {
                installUrl.stopAccessingSecurityScopedResource()
            }
        }
        do {
            return try await installIpaFile(installUrl, pendingId: pendingId)
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
            return false
        }
    }

    private func setPendingPhase(_ phase: PendingInstall.Phase, id: UUID) {
        sharedModel.updateInstall(id: id) { $0.phase = phase }
    }
    
    nonisolated func decompress(_ path: String, _ destination: String ,_ progress: Progress) async -> Int32 {
        extract(path, destination, progress)
    }
    
    /// Returns true only when the app was appended (the
    /// queue entry is removed synchronously in the same
    /// main-actor turn, so placeholder and icon swap
    /// atomically and the queue never re-reads the head).
    /// False means the user cancelled a choice or an error
    /// was already shown; the caller removes the entry.
    func installIpaFile(_ url:URL, pendingId: UUID) async throws -> Bool {
        let fm = FileManager()
        setPendingPhase(.installing, id: pendingId)
        
        let installProgress = Progress.discreteProgress(totalUnitCount: 100)
        sharedModel.updateInstall(id: pendingId) {
            $0.installProgress = 0
            $0.installStage = .installing
        }
        self.installObserver = installProgress.observe(\.fractionCompleted) { [sharedModel] p, v in
            DispatchQueue.main.async {
                sharedModel.updateInstall(id: pendingId) {
                    $0.installProgress = Float(p.fractionCompleted)
                }
            }
        }
        let decompressProgress = Progress.discreteProgress(totalUnitCount: 100)
        installProgress.addChild(decompressProgress, withPendingUnitCount: 80)
        let payloadPath = fm.temporaryDirectory.appendingPathComponent("Payload")
        if fm.fileExists(atPath: payloadPath.path) {
            try fm.removeItem(at: payloadPath)
        }
        // The extracted Payload is scratch space: it
        // used to survive failed installs (and the
        // empty husk after successful ones) until the
        // next install or a manual tmp cleanup.
        defer { try? fm.removeItem(at: payloadPath) }
        
        // decompress
        guard await decompress(url.path, fm.temporaryDirectory.path, decompressProgress) == 0 else {
            throw "lc.appList.urlFileIsNotIpaError".loc
        }

        // A package without a Payload directory (or an
        // extraction that produced nothing) is "bundle not
        // found", not the raw CocoaError from listing a
        // missing directory.
        var payloadIsDirectory: ObjCBool = false
        guard fm.fileExists(atPath: payloadPath.path, isDirectory: &payloadIsDirectory),
              payloadIsDirectory.boolValue else {
            throw "lc.appList.bundleNotFondError".loc
        }
        let payloadContents = try fm.contentsOfDirectory(atPath: payloadPath.path)
        var appBundleName : String? = nil
        for fileName in payloadContents {
            if fileName.hasSuffix(".app") {
                appBundleName = fileName
                break
            }
        }
        guard let appBundleName = appBundleName else {
            throw "lc.appList.bundleNotFondError".loc
        }

        let appFolderPath = payloadPath.appendingPathComponent(appBundleName)
        
        guard let newAppInfo = LCAppInfo(bundlePath: appFolderPath.path) else {
            throw "lc.appList.infoPlistCannotReadError".loc
        }

        var appRelativePath = "\(newAppInfo.bundleIdentifier()!.sanitizeNonACSII()).app"
        var outputFolder = LCPath.bundlePath.appendingPathComponent(appRelativePath)
        var appToReplace : LCAppModel? = nil
        // Folder exist! show alert for user to choose which bundle to replace
        var sameBundleIdApp = sharedModel.apps.filter { app in
            return app.appInfo.bundleIdentifier()! == newAppInfo.bundleIdentifier()
        }
        if sameBundleIdApp.count == 0 {
            sameBundleIdApp = sharedModel.hiddenApps.filter { app in
                return app.appInfo.bundleIdentifier()! == newAppInfo.bundleIdentifier()
            }
            
            // we found a hidden app, we need to authenticate before proceeding
            if sameBundleIdApp.count > 0 && !sharedModel.isHiddenAppUnlocked {
                setPendingPhase(.awaitingChoice, id: pendingId)
                do {
                    if !(try await LCUtils.authenticateUser()) {
                        return false
                    }
                } catch {
                    errorInfo = error.localizedDescription
                    errorShow = true
                    return false
                }
                setPendingPhase(.installing, id: pendingId)
            }
            
        }
        
        if fm.fileExists(atPath: outputFolder.path) || sameBundleIdApp.count > 0 {
            appRelativePath = "\(newAppInfo.bundleIdentifier()!)_\(Int(CFAbsoluteTimeGetCurrent())).app"
            
            sharedModel.installOptions = [AppReplaceOption(isReplace: false, nameOfFolderToInstall: appRelativePath)]
            
            for app in sameBundleIdApp {
                sharedModel.installOptions.append(AppReplaceOption(isReplace: true, nameOfFolderToInstall: app.appInfo.relativeBundlePath, appToReplace: app))
            }

            // Silent installs resolve the choice without
            // asking: replace the existing copy with the
            // same bundle ID, or install as new when only
            // an orphan folder is in the way. Manual
            // installs ask, as before.
            let silentInstall = sharedModel.installQueue
                .first { $0.id == pendingId }?.silentInstall ?? false
            let installOptionChosen: AppReplaceOption?
            if silentInstall {
                if let existing = sameBundleIdApp.first {
                    installOptionChosen = AppReplaceOption(
                        isReplace: true,
                        nameOfFolderToInstall: existing.appInfo.relativeBundlePath,
                        appToReplace: existing
                    )
                } else {
                    installOptionChosen = AppReplaceOption(
                        isReplace: false,
                        nameOfFolderToInstall: appRelativePath
                    )
                }
            } else {
                setPendingPhase(.awaitingChoice, id: pendingId)
                installOptionChosen = await installReplaceAlert.open()
                setPendingPhase(.installing, id: pendingId)
            }
            guard let installOptionChosen else {
                // user cancelled
                try fm.removeItem(at: payloadPath)
                return false
            }
            
            if let appToReplace = installOptionChosen.appToReplace, appToReplace.uiIsShared {
                outputFolder = LCPath.lcGroupBundlePath.appendingPathComponent(installOptionChosen.nameOfFolderToInstall)
            } else {
                outputFolder = LCPath.bundlePath.appendingPathComponent(installOptionChosen.nameOfFolderToInstall)
            }
            appRelativePath = installOptionChosen.nameOfFolderToInstall
            appToReplace = installOptionChosen.appToReplace
            if installOptionChosen.isReplace {
                try fm.removeItem(at: outputFolder)
            }
        }
        // Move it!
        try fm.moveItem(at: appFolderPath, to: outputFolder)
        let finalNewApp = LCAppInfo(bundlePath: outputFolder.path)
        finalNewApp?.relativeBundlePath = appRelativePath
        
        guard let finalNewApp else {
            errorInfo = "lc.appList.appInfoInitError".loc
            errorShow = true
            return false
        }
        
        // patch and sign it
        var signError : String? = nil
        var signSuccess = false
        await withUnsafeContinuation({ c in
            if appToReplace?.uiDontSign ?? false || LCUtils.appGroupUserDefault.bool(forKey: "LCDontSignApp") {
                finalNewApp.dontSign = true
            }
            finalNewApp.patchExecAndSignIfNeed(completionHandler: { success, error in
                signError = error
                signSuccess = success
                c.resume()
            }, progressHandler: { signProgress in
                installProgress.addChild(signProgress!, withPendingUnitCount: 20)
                DispatchQueue.main.async {
                    sharedModel.updateInstall(id: pendingId) {
                        $0.installStage = .signing
                    }
                }
            }, forceSign: false)
        })
        
        // we leave it unsigned even if signing failed
        if let signError {
            if signSuccess {
                errorInfo = "\("lc.appList.signSuccessWithError".loc)\n\n\(signError)"
            } else {
                errorInfo = signError.loc
            }
            errorShow = true
        }
        
        if let appToReplace {
            LCAppModel.copy(fromApp: appToReplace, toAppInfo: finalNewApp)
        } else {
            // enable SDK version spoof by defalut
            finalNewApp.spoofSDKVersion = true
        }
        finalNewApp.installationDate = Date.now
        
        // Append the app and remove the queue entry
        // synchronously on the main actor (this function
        // already runs there): deferring to a later
        // main-queue turn would let processInstallQueue
        // re-read the same head entry after its IPA file
        // was deleted and falsely report "cannot read
        // IPA". SwiftUI still coalesces both mutations
        // into one render.
        if let appToReplace {
            let newAppModel = LCAppModel(appInfo: finalNewApp, delegate: self)

            if appToReplace.uiIsHidden {
                sharedModel.hiddenApps.removeAll { $0 == appToReplace }
                sharedModel.hiddenApps.append(newAppModel)
            } else {
                sharedModel.apps.removeAll { $0 == appToReplace }
                sharedModel.apps.append(newAppModel)
            }

        } else {
            let newAppModel = LCAppModel(appInfo: finalNewApp, delegate: self)
            sharedModel.apps.append(newAppModel)

            // add url schemes
            if let urlSchemes = finalNewApp.urlSchemes(), urlSchemes.count > 0 {
                UserDefaults.lcShared().mutableArrayValue(forKey: "LCGuestURLSchemes")
                    .addObjects(from: urlSchemes as! [Any])
            }
        }

        sharedModel.removeInstall(id: pendingId)
        return true
    }
    
    func startInstallFromUrl() async {
        guard let installUrlStr = await installUrlInput.open(), installUrlStr.count > 0 else {
            return
        }
        if let url = URL(string:installUrlStr), url.scheme?.lowercased() == "itms-services" {
            await installFromPlist(urlStr: installUrlStr)
            return
        }
        await installFromUrl(urlStr: installUrlStr)
    }
    
    func installFromPlist(urlStr: String) async {
        if sharedModel.multiLCStatus == 2 {
            errorInfo = "lc.appList.manageInPrimaryTip".loc
            errorShow = true
            return
        }

        var plistUrlStr = urlStr.trimmingCharacters(in: .whitespacesAndNewlines)

        if plistUrlStr.lowercased().hasPrefix("itms-services://") {
            if let urlComponents = URLComponents(string: plistUrlStr),
               let queryItems = urlComponents.queryItems,
               let urlParam = queryItems.first(where: { $0.name == "url" })?.value {
                plistUrlStr = urlParam
            } else {
                errorInfo = "lc.appList.plistInvalidError".loc
                errorShow = true
                return
            }
        }

        guard let plistUrl = URL(string: plistUrlStr) else {
            errorInfo = "lc.appList.urlInvalidError".loc
            errorShow = true
            return
        }

        do {
            let (data, _) = try await URLSession.shared.data(from: plistUrl)

            guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let items = plist["items"] as? [[String: Any]],
                  let firstItem = items.first,
                  let assets = firstItem["assets"] as? [[String: Any]] else {
                errorInfo = "lc.appList.plistParseError".loc
                errorShow = true
                return
            }

            var ipaUrlStr: String?
            for asset in assets {
                if let kind = asset["kind"] as? String, kind == "software-package",
                   let url = asset["url"] as? String {
                    ipaUrlStr = url
                    break
                }
            }

            guard let ipaUrlStr else {
                errorInfo = "lc.appList.plistNoIpaError".loc
                errorShow = true
                return
            }

            await installFromUrl(urlStr: ipaUrlStr)

        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
        }
    }

    /// Queues an install from a URL (http(s) downloads go
    /// through LCDownloadEngine with resume; file URLs
    /// install directly). Requests are never dropped
    /// because another install is running — they queue.
    func installFromUrl(urlStr: String) async {
        if sharedModel.multiLCStatus == 2 {
            errorInfo = "lc.appList.manageInPrimaryTip".loc
            errorShow = true
            return
        }

        guard let installUrl = URL(string: urlStr) else {
            errorInfo = "lc.appList.urlInvalidError".loc
            errorShow = true
            return
        }

        let name = installUrl.deletingPathExtension().lastPathComponent
        sharedModel.enqueueInstall(PendingInstall(
            name: name.isEmpty ? "IPA" : name,
            phase: installUrl.isFileURL ? .installing : .downloading,
            downloadURL: installUrl
        ))
        processInstallQueueSoon()
    }

    func removeApp(app: LCAppModel) {
        DispatchQueue.main.async {
            sharedModel.apps.removeAll { now in
                return app == now
            }
            sharedModel.hiddenApps.removeAll { now in
                return app == now
            }
            
        }
    }
    
    func changeAppVisibility(app: LCAppModel) {
        DispatchQueue.main.async {
            if app.appInfo.isHidden {
                sharedModel.apps.removeAll { now in
                    return app == now
                }
                if !sharedModel.hiddenApps.contains(app) {
                    sharedModel.hiddenApps.append(app)
                }
                UserDefaults.lcShared().mutableArrayValue(forKey: "LCGuestURLSchemes")
                    .removeObjects(in: app.appInfo.urlSchemes() as! [Any])
            } else {
                sharedModel.hiddenApps.removeAll { now in
                    return app == now
                }
                if !sharedModel.apps.contains(app) {
                    sharedModel.apps.append(app)
                }
                UserDefaults.lcShared().mutableArrayValue(forKey: "LCGuestURLSchemes")
                    .addObjects(from: app.appInfo.urlSchemes() as! [Any])
            }
            
        }
    }
    
    func launchAppWithBundleId(bundleId : String, container : String?, urlStr: String? = nil, forceJIT: Bool? = nil) async {
        if bundleId == "" {
            return
        }
        var appFound : LCAppModel? = nil
        var isFoundAppLocked = false
        for app in sharedModel.apps {
            if app.appInfo.relativeBundlePath == bundleId {
                appFound = app
                if app.appInfo.isLocked {
                    isFoundAppLocked = true
                }
                break
            }
        }
        if appFound == nil && !LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding") {
            for app in sharedModel.hiddenApps {
                if app.appInfo.relativeBundlePath == bundleId {
                    appFound = app
                    isFoundAppLocked = true
                    break
                }
            }
        }
        
        if appFound == nil && bundleId == "builtinSideStore" {
            // 必须带 delegate：分享 IPA 进内置 SideStore 走这里，
            // 缺 delegate 时多任务客体运行中 runApp 会静默返回（无反应）。
            appFound = LCAppModel(appInfo: BuiltInSideStoreAppInfo.shared, delegate: self)
        }
        
        if isFoundAppLocked && !sharedModel.isHiddenAppUnlocked {
            do {
                let result = try await LCUtils.authenticateUser()
                if !result {
                    return
                }
            } catch {
                errorInfo = error.localizedDescription
                errorShow = true
                return
            }
        }
        
        guard let appFound else {
            errorInfo = "lc.appList.appNotFoundError".loc
            errorShow = true
            return
        }

        do {
            try await appFound.runApp(multitask: nil, containerFolderName: container, urlStr: urlStr, forceJIT: forceJIT)
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
        }
        
    }
    
    func authenticateUser() async {
        do {
            if !(try await LCUtils.authenticateUser()) {
                return
            }
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
            return
        }
    }
    
    func jitLaunch(appName: String, classicMode: UInt) async {
        await jitLaunch(withScript: "", appName: appName, classicMode: classicMode)
    }

    func jitLaunch(withScript script: String, appName: String, classicMode: UInt) async {
        await MainActor.run {
            jitLog = ""
        }
        let enableJITTask = Task {
            
            let _ = await LCUtils.askForJIT(withScript: script, appName: appName, classicMode: classicMode) { newMsg in
                Task { await MainActor.run {
                    self.jitLog += "\(newMsg)\n"
                }}
            }
            guard let _ = JITEnablerType(rawValue: LCUtils.appGroupUserDefault.integer(forKey: "LCJITEnablerType")) else {
                return
            }
        }
        guard let result = await jitAlert.open(), result else {
            UserDefaults.standard.removeObject(forKey: "selected")
            enableJITTask.cancel()
            return
        }
        LCSharedUtils.launchToGuestApp(withClassicMode: classicMode)

    }
    
    func jitLaunch(withPID pid: Int, withScript script: String? = nil, appName: String) async {
        await MainActor.run {
            let encodedData = script?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
                
            
            if let jitEnabler = JITEnablerType(rawValue: LCUtils.appGroupUserDefault.integer(forKey: "LCJITEnablerType")) {
                if jitEnabler == .StosDebug || jitEnabler == .StosDebugLC {
                    let encoded = encodedData.map { "&script=\($0)" } ?? ""
                    if jitEnabler == .StosDebugLC {
                        if let app = sharedModel.apps.first(where: { app in
                            return app.appInfo.urlSchemes().contains("stosdebug") &&
                            (sharedModel.multiLCStatus != 2 || app.appInfo.isShared)
                        }) {
                            if var url = URL(string: "stosdebug://enableJIT?bundleId=\(Bundle.main.bundleIdentifier!)&appName=\(appName)&pid=\(pid)&relaunchApp=false& forcePID=true\(encoded)") {
                                Task { await openWebView(urlString: url.absoluteString) }
                            }
                        } else {
                            errorInfo = "lc.appList.stosDebugNotFound".loc
                            errorShow = true
                            return
                        }
                    } else {
                        if var url = URL(string: "stosdebug://enableJIT?bundleId=\(Bundle.main.bundleIdentifier!)&appName=\(appName)&pid=\(pid)&forcePID=true\(encoded)") {
                            UIApplication.shared.open(url)
                        }
                    }
                    return
                }
                
                let encoded = encodedData.map { "&script-data=\($0)" } ?? ""
                if let url = URL(string: "stikjit://enable-jit?bundle-id=\(Bundle.main.bundleIdentifier!)&pid=\(pid)\(encoded)") {
                    if jitEnabler == .StikJITLC {
                        if let app = sharedModel.apps.first(where: { app in
                            return app.appInfo.urlSchemes().contains("stikjit") &&
                            (sharedModel.multiLCStatus != 2 || app.appInfo.isShared)
                        }) {
                            Task { await openWebView(urlString: url.absoluteString) }
                        } else {
                            errorInfo = "lc.appList.stikDebugNotFound".loc
                            errorShow = true
                            return
                        }
                    } else {
                        UIApplication.shared.open(url)
                    }
                }
            }
        }
    }

    func showRunWhenMultitaskAlert() async -> Bool? {
        return await runWhenMultitaskAlert.open()
    }
    
    func installMdm(data: Data) {
        safariViewURL = URL(string:"data:application/x-apple-aspen-config;base64,\(data.base64EncodedString())")!
        safariViewOpened = true
    }
    
    func openNavigationView(view: AnyView) {
        navigateTo = view
        isNavigationActive = true
    }
    
    func promptForGeneratedIconStyle() async -> GeneratedIconStyle? {
        if #available(iOS 18.0, *) {
            return await generatedIconStyleSelector.open()
        } else {
            return .Light
        }
        
    }
    
    func closeNavigationView() {
        isNavigationActive = false
        navigateTo = nil
    }
    
    func copyError() {
        UIPasteboard.general.string = errorInfo
    }
    
    func handleURL(url : URL) {
        if url.isFileURL {
            Task { await installFromUrl(urlStr: url.absoluteString) }
            return
        }
        
        if url.scheme == "sidestore" && UserDefaults.sideStoreExist() {
            UserDefaults.standard.setValue(url.absoluteString, forKey: "launchAppUrlScheme")
            LCUtils.openSideStore(delegate: self)
            return
        }
        
        if url.host == "open-web-page" || url.host == "open-url" {
            if let urlComponent = URLComponents(url: url, resolvingAgainstBaseURL: false), let queryItem = urlComponent.queryItems?.first {
                if queryItem.value?.isEmpty ?? true {
                    return
                }
                
                if let decodedData = Data(base64Encoded: queryItem.value ?? ""),
                   let decodedUrl = String(data: decodedData, encoding: .utf8) {
                    Task { await openWebView(urlString: decodedUrl) }
                }
            }
        } else if url.host == "livecontainer-launch" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                var bundleId : String? = nil
                var containerName : String? = nil
                var forceJIT: Bool? = nil
                var urlStr: String? = nil
                for queryItem in components.queryItems ?? [] {
                    if queryItem.name == "bundle-name", let bundleId1 = queryItem.value {
                        bundleId = bundleId1
                    } else if queryItem.name == "container-folder-name", let containerName1 = queryItem.value {
                        containerName = containerName1
                    } else if queryItem.name == "jit", let forceJIT1 = queryItem.value {
                        if forceJIT1 == "true" {
                            forceJIT = true
                        } else if forceJIT1 == "false" {
                            forceJIT = false
                        }
                    } else if queryItem.name == "open-url" {
                        if let decodedData = Data(base64Encoded: queryItem.value ?? ""),
                           let decodedUrl = String(data: decodedData, encoding: .utf8) {
                            urlStr = decodedUrl
                        }
                    }
                }
                if let bundleId, bundleId != "ui"{
                    Task { await launchAppWithBundleId(bundleId: bundleId, container: containerName, urlStr: urlStr, forceJIT: forceJIT) }
                }
            }
        } else if url.host == "install" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                var installUrl : String? = nil
                for queryItem in components.queryItems ?? [] {
                    if queryItem.name == "url", let installUrl1 = queryItem.value {
                        installUrl = installUrl1
                    }
                }
                if let installUrl {
                    Task { await installFromUrl(urlStr: installUrl) }
                }
            }
        }
    }
    
}

extension View {
    func apply<V: View>(@ViewBuilder _ block: (Self) -> V) -> V { block(self) }
}
