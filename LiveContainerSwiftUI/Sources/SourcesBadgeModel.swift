//
//  SourcesBadgeModel.swift
//  LiveContainerSwiftUI
//
//  The 软件源 desktop icon's update badge count, fed by the
//  sources screen's update detection (unignored updatable
//  apps) and read by the Home Screen icon.
//

import Foundation

@MainActor
final class SourcesBadgeModel: ObservableObject {
    static let shared = SourcesBadgeModel()

    @Published var updateCount: Int = 0

    private init() {
        // The last count the sources screen published, so the
        // badge is right before 软件源 is first opened.
        updateCount = UserDefaults.standard.integer(forKey: "LCSourceUpdateBadgeCount")
    }
}
