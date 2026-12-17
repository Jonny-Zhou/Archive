//
//  LCDebugLog.swift
//  LiveContainerSwiftUI
//
//  The switch for the diagnostic logs LiveContainer
//  writes (the floating button's wake chain, source
//  performance, wallpaper reloads). They live in
//  Documents/Logs so nothing of ours sits loose in
//  the Documents root. Off by default: nothing is
//  written, and logs an older build left behind —
//  in the root or in Logs — are deleted. Turned on
//  in Settings, the logs return for the next round
//  of diagnosis. The wallpaper reload log is the
//  one exception this round: it always writes
//  (bounded), so a wallpaper that fails to follow
//  the desktop can be pinned to the exact step
//  that stopped instead of guessed at.
//

import Foundation

enum LCDebugLog {
    static let defaultsKey = "LCDebugLogging"

    static var enabled: Bool {
        UserDefaults.standard.bool(forKey: defaultsKey)
    }

    /// Diagnostic log files, in Documents/Logs.
    private static let fileNames = [
        "LCFloatWake.log",
        "LCSourcePerf.log",
        "LCWallpaperReload.log",
        "LCDownload.log",
        "LCSign.log",
    ]

    /// The one log written regardless of the switch
    /// this round (see the file header).
    private static let alwaysFileName = "LCWallpaperReload.log"

    /// Documents/Logs, created on first use.
    static var logsDirectory: URL? {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let logs = documents.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        return logs
    }

    /// Deletes logs an older build left in the
    /// Documents root (they belong in Logs now), and
    /// the switch-gated logs in Logs while the switch
    /// is off. Called once per launch from the
    /// wallpaper store, which the app list always
    /// creates, so an upgrade cleans up without a
    /// migration step.
    static func cleanupIfDisabled() {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return
        }
        for name in fileNames {
            try? FileManager.default.removeItem(at: documents.appendingPathComponent(name))
        }
        guard !enabled, let logs = logsDirectory else {
            return
        }
        for name in fileNames where name != alwaysFileName {
            try? FileManager.default.removeItem(at: logs.appendingPathComponent(name))
        }
    }

    /// Appends one line to a diagnostic log, only
    /// while the switch is on. Best-effort only.
    static func append(_ fileName: String, _ message: String) {
        guard enabled else {
            return
        }
        write(fileName, message)
    }

    /// Appends one line regardless of the switch,
    /// bounded: past 256 KB the log restarts instead
    /// of growing forever.
    static func appendAlways(_ fileName: String, _ message: String) {
        write(fileName, message, cap: 256 * 1024)
    }

    private static func write(_ fileName: String, _ message: String, cap: Int? = nil) {
        guard let logs = logsDirectory else {
            return
        }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        let url = logs.appendingPathComponent(fileName)
        if let cap, let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil, size > cap {
            try? FileManager.default.removeItem(at: url)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
