//
//  LCRestartManager.swift
//  LiveContainerSwiftUI
//
//  「一键注销」: clear regenerable caches, then relaunch LiveContainer
//  for a restart-like fresh start. User data (guests, settings, wallpaper,
//  source list) is never touched.
//

import Foundation

enum LCRestartManager {

    /// Clears icon disk caches, the source JSON/icon caches, URLCache and
    /// temporary files. Runs on a background queue; `completion` is called
    /// on the main queue.
    static func clearCachesAndRelaunch(apps: [LCAppModel]) {
        DispatchQueue.global(qos: .userInitiated).async {
            clearCaches(apps: apps)
            DispatchQueue.main.async {
                relaunch()
            }
        }
    }

    private static func clearCaches(apps: [LCAppModel]) {
        let fm = FileManager.default

        // Guest icon disk caches (LCAppIconLightV2/DarkV2 in each bundle).
        for app in apps {
            app.appInfo.clearIconCache()
        }

        // LC's own Library/Caches: LCSourceIconCache, AltStoreSourceCache
        // (source JSON), and any other regenerable cache payloads.
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first,
           let items = try? fm.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil) {
            for item in items {
                try? fm.removeItem(at: item)
            }
        }

        // Network cache (source fetches, icon downloads).
        URLCache.shared.removeAllCachedResponses()

        // Temporary files (staged IPAs, wallpaper transcode scratch, etc.).
        let tmp = fm.temporaryDirectory
        if let items = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) {
            for item in items {
                try? fm.removeItem(at: item)
            }
        }
    }

    /// Relaunch via the same route guest switching uses: mark the next
    /// launch as LC UI (`selected = "ui"`, consumed by LCBootstrap), ask
    /// LSApplicationWorkspace to open our own bundle ID, then self-kill.
    /// If the workspace callback never arrives, fall back to a plain exit.
    private static func relaunch() {
        let defaults = LCUtils.appGroupUserDefault
        defaults.set("ui", forKey: "selected")
        defaults.removeObject(forKey: "selectedContainer")
        defaults.synchronize()

        LCSharedUtils.launchToGuestApp(withClassicMode: 0)

        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            exit(0)
        }
    }
}
