//
//  LCAppSortManager.swift
//  LiveContainer
//
//  Created by boa-z on 2025/6/22.
//

import Foundation
import SwiftUI
import Combine

enum AppSortType: String, CaseIterable {
    case defaultOrder = "default"
    case alphabetical = "alphabetical"
    case reverseAlphabetical = "reverse_alphabetical"
    case lastLaunched = "last_launched"
    case installationDate = "installationDate"
    case custom = "custom"
    
    var displayName: String {
        switch self {
        case .defaultOrder:
            return "lc.appList.sort.default".loc
        case .alphabetical:
            return "lc.appList.sort.alphabetical".loc
        case .reverseAlphabetical:
            return "lc.appList.sort.reverseAlphabetical".loc
        case .lastLaunched:
            return "lc.appList.sort.lastLaunched".loc
        case .installationDate:
            return "lc.appList.sort.installationDate".loc
        case .custom:
            return "lc.appList.sort.custom".loc
        }
    }
    
    var systemImage: String {
        switch self {
        case .defaultOrder:
            return "ellipsis"
        case .alphabetical:
            return "chevron.down"
        case .reverseAlphabetical:
            return "chevron.up"
        case .lastLaunched:
            return "clock"
        case .installationDate:
            if #available(iOS 18.0, *) {
                return "square.and.arrow.down.badge.clock"
            } else {
                return "square.and.arrow.down"
            }
        case .custom:
            return "list.bullet"
        }
    }
}

/// Manages the state and logic for sorting the list of applications.
class LCAppSortManager: ObservableObject {
    
    static var shared: LCAppSortManager = LCAppSortManager()
    
    @AppStorage("LCAppSortType", store: LCUtils.appGroupUserDefault) var appSortType: AppSortType = .defaultOrder {
        didSet {
            self.sortedApps = self.getSortedApps(DataManager.shared.model.apps, sortType: self.appSortType, customSortOrder: self.customSortOrder)
            if DataManager.shared.model.isHiddenAppUnlocked {
                self.sortedHiddenApps = self.getSortedApps(DataManager.shared.model.hiddenApps, sortType: self.appSortType, customSortOrder: self.customSortOrder)
            }
        }
    }

    @Published var customSortOrder: [String] {
        didSet {
            LCUtils.appGroupUserDefault.set(customSortOrder, forKey: "LCCustomSortOrder")
        }
    }
    
    @Published var sortedApps : [LCAppModel] = []
    @Published var sortedHiddenApps : [LCAppModel] = []
    
    private var cancellables = Set<AnyCancellable>()
    // MARK: - Initialization
    
    init() {
        self.customSortOrder = LCUtils.appGroupUserDefault.array(forKey: "LCCustomSortOrder") as? [String] ?? []
        
        DataManager.shared.model.$apps
            .sink { newValue in
                self.sortedApps = self.getSortedApps(newValue, sortType: self.appSortType, customSortOrder: self.customSortOrder)
            }
            .store(in: &cancellables)
        
        DataManager.shared.model.$hiddenApps
            .sink { newValue in
                self.sortedHiddenApps = self.getSortedApps(newValue, sortType: self.appSortType, customSortOrder: self.customSortOrder)
            }
            .store(in: &cancellables)
        
        $customSortOrder
            .sink { newValue in
                if self.appSortType == .custom {
                    self.sortedApps = self.getSortedApps(DataManager.shared.model.apps, sortType: self.appSortType, customSortOrder: newValue)
                    if DataManager.shared.model.isHiddenAppUnlocked {
                        self.sortedHiddenApps = self.getSortedApps(DataManager.shared.model.hiddenApps, sortType: self.appSortType, customSortOrder: newValue)
                    }
                }
            }
            .store(in: &cancellables)
        DataManager.shared.model.$isHiddenAppUnlocked
            .sink { newValue in
                if(!newValue) {
                    return
                }
                self.sortedHiddenApps = self.getSortedApps(DataManager.shared.model.hiddenApps, sortType: self.appSortType, customSortOrder: self.customSortOrder)
            }
            .store(in: &cancellables)
    }
    
    // MARK: - Internal Logic
    
    func getUniqueIdentifier(for app: LCAppModel) -> String? {
        guard let bundleId = app.appInfo.bundleIdentifier(),
              let relativePath = app.appInfo.relativeBundlePath else {
            return nil
        }
        return "\(bundleId):\(relativePath)"
    }
    
    func matches(uniqueId: String, app: LCAppModel) -> Bool {
        guard let appUniqueId = getUniqueIdentifier(for: app) else {
            return false
        }
        return uniqueId == appUniqueId
    }
    
    func getSortedApps(_ appList: [LCAppModel], sortType: AppSortType, customSortOrder: [String]) -> [LCAppModel] {
        switch sortType {
        case .defaultOrder:
            return appList
        case .alphabetical:
            return appList.sorted { $0.appInfo.displayName().localizedStandardCompare($1.appInfo.displayName()) == .orderedAscending }
            
        case .reverseAlphabetical:
            return appList.sorted { $0.appInfo.displayName().localizedStandardCompare($1.appInfo.displayName()) == .orderedDescending }
            
        case .lastLaunched:
            let appsWithLaunchDate = appList.compactMap { app -> (LCAppModel, Date)? in
                guard let launchDate = app.appInfo.lastLaunched else { return nil }
                return (app, launchDate)
            }
            .sorted { $0.1 > $1.1 } // Sort by date, newest first
            .map { $0.0 } // Extract just the app models

            let appsWithoutLaunchDate = appList.filter { app in
                return app.appInfo.lastLaunched == nil
            }
            
            return appsWithLaunchDate + appsWithoutLaunchDate
            
        case .installationDate:
            let appsWithinstallationDate = appList.compactMap { app -> (LCAppModel, Date)? in
                guard let installationDate = app.appInfo.installationDate else { return nil }
                return (app, installationDate)
            }
            .sorted { $0.1 > $1.1 } // Sort by date, newest first
            .map { $0.0 } // Extract just the app models

            let appsWithoutInstallationDate = appList.filter { app in
                return app.appInfo.installationDate == nil
            }
            
            return appsWithinstallationDate + appsWithoutInstallationDate
        case .custom:
            return sortByCustomOrder(appList, customSortOrder: customSortOrder)
        }
    }
    
    /// Drag reorder commit (Jonny 2026-12-13): the
    /// drag previewed the new order live; this
    /// lands it. `collectionIds` is the dragged
    /// collection's full preview order (the App
    /// page's ungrouped apps, one folder's apps, or
    /// the hidden apps) and `previewIndex` the
    /// dragged app's slot in it. The shared custom
    /// order keeps every other app's relative place:
    /// the dragged id is reinserted next to its
    /// preview neighbours, so dragging inside a
    /// folder or the hidden section never reshuffles
    /// the rest. Switches to custom sort — the
    /// menu's 自定义 entry shows it selected
    /// (restored Jonny 2026-12-13, #57), but no
    /// page ever pops.
    func commitDragOrder(draggedId: String, collectionIds: [String], previewIndex: Int) {
        // Crash hardening (#58): never write an
        // order for an empty id, and clamp the
        // preview index into the neighbours range
        // before any indexing below.
        guard !draggedId.isEmpty else { return }
        let previewIndex = min(max(previewIndex, 0), max(collectionIds.count - 1, 0))
        var order = customSortOrder
        // Seed from the current display order when
        // the stored order does not know the dragged
        // app or its neighbours (first drag ever, or
        // an order written before these apps existed).
        let neighbours = collectionIds.filter { $0 != draggedId }
        if !order.contains(draggedId) || neighbours.contains(where: { !order.contains($0) }) {
            var seen = Set<String>()
            order = (sortedApps + sortedHiddenApps)
                .compactMap { getUniqueIdentifier(for: $0) }
                .filter { seen.insert($0).inserted }
        }
        order.removeAll { $0 == draggedId }
        if previewIndex < neighbours.count,
           let to = order.firstIndex(of: neighbours[previewIndex]) {
            order.insert(draggedId, at: to)
        } else if let last = neighbours.last,
                  let after = order.firstIndex(of: last) {
            order.insert(draggedId, at: after + 1)
        } else {
            order.append(draggedId)
        }
        // Dedupe before writing (#58): a duplicated
        // id in the stored order would surface as
        // duplicate ForEach identities downstream.
        var dedupeSeen = Set<String>()
        order = order.filter { dedupeSeen.insert($0).inserted }
        // Land it beyond argument (Jonny
        // 2026-12-13, #57: the drop snapped back
        // under 安装时间）: switch to custom first
        // so the order sink re-sorts too, write
        // the order, then recompute both lists
        // synchronously — no path leaves the old
        // sort's arrangement on screen. Animations
        // stay disabled (#58): the cards already
        // sit on their target slots by offset, so
        // the re-layout must be invisible, not a
        // second spring on top of the first.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if appSortType != .custom { appSortType = .custom }
            customSortOrder = order
            sortedApps = getSortedApps(DataManager.shared.model.apps, sortType: .custom, customSortOrder: order)
            if DataManager.shared.model.isHiddenAppUnlocked {
                sortedHiddenApps = getSortedApps(DataManager.shared.model.hiddenApps, sortType: .custom, customSortOrder: order)
            }
        }
    }

    private func sortByCustomOrder(_ appList: [LCAppModel], customSortOrder: [String]) -> [LCAppModel] {
        if customSortOrder.isEmpty {
            return appList.sorted { $0.appInfo.displayName().localizedStandardCompare($1.appInfo.displayName()) == .orderedAscending }
        }
        
        var sortedApps: [LCAppModel] = []
        var remainingApps = appList
        
        for uniqueId in customSortOrder {
            if let index = remainingApps.firstIndex(where: { matches(uniqueId: uniqueId, app: $0) }) {
                sortedApps.append(remainingApps.remove(at: index))
            }
        }
        
        remainingApps.sort { $0.appInfo.displayName().localizedStandardCompare($1.appInfo.displayName()) == .orderedAscending }
        sortedApps.append(contentsOf: remainingApps)
        
        return sortedApps
    }
    
}
