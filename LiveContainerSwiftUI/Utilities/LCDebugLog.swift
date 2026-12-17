//
//  LCDebugLog.swift
//  LiveContainerSwiftUI
//
//  The switch for the diagnostic logs LiveContainer
//  writes into Documents (the floating button's wake
//  chain, source performance, wallpaper reloads).
//  Off by default: nothing is written, and logs an
//  older build left behind are deleted. Turned on in
//  Settings, the logs return for the next round of
//  diagnosis.
//

import Foundation

enum LCDebugLog {
    static let defaultsKey = "LCDebugLogging"

    static var enabled: Bool {
        UserDefaults.standard.bool(forKey: defaultsKey)
    }

    /// Log files in the Documents root that exist only
    /// for diagnosis.
    private static let fileNames = [
        "LCFloatWake.log",
        "LCSourcePerf.log",
        "LCWallpaperReload.log",
    ]

    /// Deletes the diagnostic logs when the switch is
    /// off. Called once per launch from the wallpaper
    /// store, which the app list always creates, so an
    /// upgrade cleans up after older builds without a
    /// migration step.
    static func cleanupIfDisabled() {
        guard !enabled,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return
        }
        for name in fileNames {
            try? FileManager.default.removeItem(at: documents.appendingPathComponent(name))
        }
    }

    /// Appends one line to a Documents log, only while
    /// the switch is on. Best-effort only.
    static func append(_ fileName: String, _ message: String) {
        guard enabled,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return
        }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        let url = documents.appendingPathComponent(fileName)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
