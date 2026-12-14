//
//  ZCSourcesScreen.swift
//  LiveContainerSwiftUI
//
//  The 软件源 built-in app's root screen: Jonny's LC fork
//  sources page (LCSourcesView) presented over zContainer's
//  Home Screen like Settings, with the fork's install queue
//  rewired to zContainer's installer (ZCSourceInstallQueue)
//  and the session capsule floating above the Home button
//  bar.
//

import Combine
import SwiftUI

/// Long-lived state for the 软件源 app: the sources view
/// model and the install queue survive the screen being
/// presented and dismissed, so a download started in 软件源
/// keeps its queue (and its badge) while the person is back
/// on the desktop.
@MainActor
final class ZCSourcesScreenModel: ObservableObject {
    static let shared = ZCSourcesScreenModel()

    let sourcesViewModel = AltStoreSourcesViewModel()
    @Published private(set) var installQueue: ZCSourceInstallQueue?

    private init() {}

    /// Wires the install queue to the app's coordinator the
    /// first time the screen is presented (the coordinator is
    /// an environment value, so the screen hands it over).
    func attach(coordinator: AppLaunchCoordinator) {
        guard installQueue == nil else { return }
        installQueue = ZCSourceInstallQueue(coordinator: coordinator)
    }
}

struct ZCSourcesScreen: View {
    @Environment(AppLaunchCoordinator.self) private var coordinator
    @ObservedObject private var model = ZCSourcesScreenModel.shared
    @State private var queueError: String?

    /// A `zcontainer://source?url=…` link that arrived before
    /// the screen was up: the router parks it here and
    /// presents the screen, which consumes it on appear.
    private static var pendingSourceURL: URL?

    static func parkPendingSourceURL(_ url: URL) {
        pendingSourceURL = url
    }

    static func consumePendingSourceURL() -> URL? {
        defer { pendingSourceURL = nil }
        return pendingSourceURL
    }

    var body: some View {
        LCSourcesView()
            .environmentObject(model.sourcesViewModel)
            .environmentObject(coordinator.downloadHelper)
            .zcSourceCapsule(helper: coordinator.downloadHelper)
            .task {
                model.attach(coordinator: coordinator)
            }
            .onReceive(model.installQueue?.$errorMessage.eraseToAnyPublisher() ?? Empty<String?, Never>().eraseToAnyPublisher()) { message in
                queueError = message
            }
            .alert("lc.common.error".loc, isPresented: Binding(
                get: { queueError != nil },
                set: { if !$0 { queueError = nil } }
            )) {
                Button("lc.common.ok".loc, role: .cancel) { queueError = nil }
            } message: {
                Text(queueError ?? "")
            }
            .alert("lc.install.batchSummary.title".loc, isPresented: batchSummaryBinding) {
                Button("lc.common.ok".loc, role: .cancel) {}
            } message: {
                Text(model.installQueue?.batchSummaryText ?? "")
            }
    }

    private var batchSummaryBinding: Binding<Bool> {
        Binding(
            get: { model.installQueue?.batchSummaryShow ?? false },
            set: { model.installQueue?.batchSummaryShow = $0 }
        )
    }
}
