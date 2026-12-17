//
//  TabView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/21.
//

import Foundation
import SwiftUI

struct LCTabView: View {
    @State var errorShow = false
    @State var crashReportShow = false
    @State var errorInfo = ""
    
    @EnvironmentObject var sharedModel : SharedModel
    @ObservedObject var installReplaceAlert = DataManager.shared.model.installReplaceAlert
    @EnvironmentObject var sceneDelegate: SceneDelegate
    @State var shouldToggleMainWindowOpen = false
    @Environment(\.scenePhase) var scenePhase
    @AppStorage(LCTabBarSettings.minimizeOnScrollStorageKey) private var tabBarMinimizeOnScroll = false

    let pub = NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)
    
    var body: some View {
        TabView(selection: $sharedModel.selectedTab) {
            if DataManager.shared.model.multiLCStatus != 2 {
                LCSourcesView()
                    .tabItem {
                        Label("lc.tabView.sources".loc, systemImage: "books.vertical")
                    }
                    .tag(LCTabIdentifier.sources)
            }
            LCAppListView()
                .tabItem {
                    Label("lc.tabView.apps".loc, systemImage: "square.stack.3d.up.fill")
                }
                .tag(LCTabIdentifier.apps)
            if DataManager.shared.model.multiLCStatus != 2 {
                LCTweaksView()
                    .tabItem{
                        Label("lc.tabView.tweaks".loc, systemImage: "wrench.and.screwdriver")
                    }
                    .tag(LCTabIdentifier.tweaks)
            }
            
            LCSettingsView()
                .tabItem {
                    Label("lc.tabView.settings".loc, systemImage: "gearshape.fill")
                }
                .tag(LCTabIdentifier.settings)
        }
        .tabBarMinimizeOnScroll(tabBarMinimizeOnScroll)
        .alert("lc.appList.installation".loc, isPresented: $installReplaceAlert.show) {
            ForEach(sharedModel.installOptions, id: \.self) { installOption in
                Button(role: installOption.isReplace ? .destructive : nil, action: {
                    installReplaceAlert.close(result: installOption)
                }, label: {
                    Text(installOption.isReplace ? installOption.nameOfFolderToInstall : "lc.appList.installAsNew".loc)
                })
            }
            Button(role: .cancel, action: {
                installReplaceAlert.close(result: nil)
            }, label: {
                Text("lc.appList.abortInstallation".loc)
            })
        } message: {
            Text("lc.appList.installReplaceTip".loc)
        }
        .alert("lc.common.error".loc, isPresented: $errorShow){
            Button("lc.common.ok".loc, action: {
            })
            Button("lc.common.copy".loc, action: {
                copyError()
            })
        } message: {
            Text(errorInfo)
        }
        .sheet(isPresented: $crashReportShow) {
            NavigationView {
                ScrollView {
                    Text(errorInfo)
                        .font(.system(size: 12).monospaced())
                        .fixedSize(horizontal: false, vertical: false)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if #available(iOS 16.0, *) {
                            if let log = UserDefaults.lcShared().url(forKey: "LC32BitTranslationLayerLogFile") {
                                ShareLink(item: log)
                            } else {
                                ShareLink(item: errorInfo)
                            }
                        } else {
                            Button("lc.common.copy".loc) {
                                copyError()
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("lc.common.ok".loc, action: {
                            crashReportShow = false
                        })
                    }
                }
                .navigationTitle("lc.common.error".loc)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task {
            closeDuplicatedWindow()
            // Hand the floating Home button LC's main scene;
            // it builds its window lazily from here and
            // shows only while its setting is on.
            LCFloatingHomeButtonManager.shared.attach(to: sceneDelegate.window?.windowScene)
            checkLastLaunchError()
            checkTeamId()
            checkAndSaveBundleId()
            checkGetTaskAllow()
            checkPrivateContainerBookmark()
        }
        .onReceive(pub) { out in
            if let scene1 = sceneDelegate.window?.windowScene, let scene2 = out.object as? UIWindowScene, scene1 == scene2 {
                if shouldToggleMainWindowOpen {
                    DataManager.shared.model.mainWindowOpened = false
                }
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                LCFloatingHomeButtonManager.shared.attach(to: sceneDelegate.window?.windowScene)
            }
        }
        .onOpenURL { url in
            dispatchURL(url: url)
        }
    }
    
    func dispatchURL(url: URL) {
        repeat {
            if url.isFileURL {
                sharedModel.selectedTab = .apps
                break
            }
            if url.scheme?.lowercased() == "sidestore" {
                sharedModel.selectedTab = .apps
                break
            }
            
            guard let host = url.host?.lowercased() else {
                return
            }
            
            switch host {
            case "livecontainer-launch", "install", "open-web-page", "open-url":
                sharedModel.selectedTab = .apps
            case "certificate":
                sharedModel.selectedTab = .settings
            case "source":
                sharedModel.selectedTab = .sources
            default:
                return
            }
            
        } while(false)

        sharedModel.deepLink = url
    }
    
    func closeDuplicatedWindow() {
        if let session = sceneDelegate.window?.windowScene?.session, DataManager.shared.model.mainWindowOpened {
            UIApplication.shared.requestSceneSessionDestruction(session, options: nil) { e in
                print(e)
            }
        } else {
            shouldToggleMainWindowOpen = true
        }
        DataManager.shared.model.mainWindowOpened = true
    }
    
    /// Consumes the launch marker LCBootstrap leaves
    /// behind (see LCBootstrap.m): a guest that died
    /// during dlopen, or by signal at any stage,
    /// becomes an error sheet naming the guest and
    /// the signal with the launch log attached —
    /// never a silent black screen. A running-stage
    /// marker without a signal is a guest that ran
    /// (force-quit leaves exactly that) and is
    /// dropped quietly.
    private func consumeLaunchMarker() -> String? {
        // The marker lives in LC's Documents/Logs,
        // or in the app group's LiveContainer/Logs
        // when the guest ran in the LiveProcess
        // extension (its own container is invisible
        // here).
        let logsDirs = [
            LCPath.docPath.appendingPathComponent("Logs", isDirectory: true),
            LCPath.lcGroupDocPath.appendingPathComponent("Logs", isDirectory: true)
        ]
        var markerURL: URL?
        var content: String?
        for dir in logsDirs {
            let candidate = dir.appendingPathComponent(".lc-launch-marker")
            if let text = try? String(contentsOf: candidate, encoding: .utf8) {
                markerURL = candidate
                content = text
                break
            }
        }
        guard let markerURL, let content else {
            return nil
        }
        try? FileManager.default.removeItem(at: markerURL)
        let markerLogsDir = markerURL.deletingLastPathComponent()
        var guest = ""
        var stage = ""
        var signalNumber: Int?
        for line in content.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "guest": guest = String(parts[1])
            case "stage": stage = String(parts[1])
            case "signal": signalNumber = Int(parts[1])
            default: break
            }
        }
        guard signalNumber != nil || stage == "dlopen" || stage == "verify" else {
            return nil
        }
        var text = "lc.bootstrap.launchCrashed %@".localizeWithFormat(guest.isEmpty ? "?" : guest)
        if let signalNumber {
            text += "\n" + "lc.bootstrap.launchSignal %lld".localizeWithFormat(signalNumber)
        }
        let logURL = markerLogsDir.appendingPathComponent("LCLaunch.log")
        if let log = try? String(contentsOf: logURL, encoding: .utf8) {
            let tail = log.split(separator: "\n").suffix(12).joined(separator: "\n")
            if !tail.isEmpty {
                text += "\n\n" + tail
            }
        }
        if stage == "verify" {
            // Died during signature verification:
            // the sign log's tail names the exact
            // Mach-O that was being checked.
            let signLogURL = LCPath.docPath
                .appendingPathComponent("Logs", isDirectory: true)
                .appendingPathComponent("LCSign.log")
            if let log = try? String(contentsOf: signLogURL, encoding: .utf8) {
                let tail = log.split(separator: "\n").suffix(12).joined(separator: "\n")
                if !tail.isEmpty {
                    text += "\n\n" + tail
                }
            }
        }
        return text
    }

    func checkLastLaunchError() {
        if let markerError = consumeLaunchMarker(),
           UserDefaults.standard.string(forKey: "error") == nil {
            errorInfo = markerError
            crashReportShow = true
            return
        }
        var errorStr = UserDefaults.standard.string(forKey: "error")

        if errorStr == nil && UserDefaults.standard.bool(forKey: "SigningInProgress") {
            // LC died while a guest was being signed.
            // The signing may still have finished (the
            // crash can come after it, at guest
            // launch): verify that bundle — repairing
            // any file left foreign — and only call
            // it corrupted when verification fails.
            let signingApp = UserDefaults.standard.string(forKey: "SigningInProgressApp")
            UserDefaults.standard.removeObject(forKey: "SigningInProgress")
            UserDefaults.standard.removeObject(forKey: "SigningInProgressApp")
            if let signingApp, !signingApp.isEmpty, FileManager.default.fileExists(atPath: signingApp) {
                let appURL = URL(fileURLWithPath: signingApp)
                LCUtils.verifyAndRepairAppBundle(with: appURL, progressHandler: nil) { success, _ in
                    guard !success else {
                        return
                    }
                    DispatchQueue.main.async {
                        errorInfo = "lc.signer.crashDuringSignErr".loc
                        crashReportShow = true
                    }
                }
                return
            }
            errorStr = "lc.signer.crashDuringSignErr".loc
        }

        guard let errorStr else {
            return
        }
        UserDefaults.standard.removeObject(forKey: "error")
        errorInfo = errorStr
        crashReportShow = true
    }
    
    func copyError() {
        UIPasteboard.general.string = errorInfo
    }
    
    func checkTeamId() {
        if let certificateTeamId = UserDefaults.standard.string(forKey: "LCCertificateTeamId") {
            if DataManager.shared.model.multiLCStatus != 2 {
                return
            }
            
            guard let primaryLCTeamId = Bundle.main.infoDictionary?["PrimaryLiveContainerTeamId"] as? String else {
                print("Unable to find PrimaryLiveContainerTeamId")
                return
            }
            if certificateTeamId != primaryLCTeamId {
                errorInfo = "lc.settings.multiLC.teamIdMismatch".loc
                errorShow = true
                return
            }
            return
        }
        
        guard let currentTeamId = LCSharedUtils.teamIdentifier() else {
            print("Failed to determine team id.")
            return
        }
        
        if DataManager.shared.model.multiLCStatus == 2 {
            guard let primaryLCTeamId = Bundle.main.infoDictionary?["PrimaryLiveContainerTeamId"] as? String else {
                print("Unable to find PrimaryLiveContainerTeamId")
                return
            }
            if currentTeamId != primaryLCTeamId {
                errorInfo = "lc.settings.multiLC.teamIdMismatch".loc
                errorShow = true
                return
            }
        }
        UserDefaults.standard.set(currentTeamId, forKey: "LCCertificateTeamId")
    }
    
    func checkAndSaveBundleId() {
        if DataManager.shared.model.multiLCStatus == 2 {
            let scheme = UserDefaults.lcAppUrlScheme() ?? ""
            LCUtils.appGroupUserDefault.set(Bundle.main.bundleIdentifier, forKey: "LCBundleID.\(scheme)")
        }
        
        if UserDefaults.standard.bool(forKey: "LCBundleIdChecked") {
            return
        }
        
        let task = SecTaskCreateFromSelf(nil)
        guard let value = SecTaskCopyValueForEntitlement(task, "application-identifier" as CFString, nil), let appIdentifier = value.takeRetainedValue() as? String else {
            errorInfo = "lc.settings.unableToDetermineAppIdentifier".loc
            errorShow = true
            return
        }
        
        guard let bundleId = Bundle.main.bundleIdentifier else {
            return
        }
        
        var correctBundleId = ""
        if appIdentifier.count > 11 {
            let startIndex = appIdentifier.index(appIdentifier.startIndex, offsetBy: 11)
            correctBundleId = String(appIdentifier[startIndex...])
        }
        
        if(bundleId != correctBundleId) {
            errorInfo = "lc.settings.bundleIdMismatch %@ %@".localizeWithFormat(bundleId, correctBundleId)
            errorShow = true
        }
        UserDefaults.standard.set(true, forKey: "LCBundleIdChecked")
    }
    
    func checkGetTaskAllow() {
        let task = SecTaskCreateFromSelf(nil)
        guard let value = SecTaskCopyValueForEntitlement(task, "get-task-allow" as CFString, nil), (value.takeRetainedValue() as? NSNumber)?.boolValue ?? false else {
            errorInfo = "lc.settings.notDevCert".loc
            errorShow = true
            return
        }
    }
    
    func checkPrivateContainerBookmark() {
        if sharedModel.multiLCStatus == 2 {
            return
        }
        if LCUtils.appGroupUserDefault.object(forKey: "LCLaunchExtensionPrivateDocBookmark") != nil {
            return
        }
        
        guard let bookmark = LCUtils.bookmark(for: LCPath.docPath) else {
            errorInfo = "lc.settings.bookmarkDocumentsFailed".loc
            errorShow = true
            return
        }
        LCUtils.appGroupUserDefault.set(bookmark, forKey: "LCLaunchExtensionPrivateDocBookmark")
    }
}
