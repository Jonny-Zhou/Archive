//
//  HomeAppCustomizationStore.swift
//  LiveContainerSwiftUI
//

import SwiftUI
import UIKit

/// The names and icons the person gave apps on the Home Screen, from
/// an app's long-press menu. Names are kept in the app group's
/// defaults and icons as files in Documents/ZCCustomIcons, both by
/// the app's Home Screen key; the apps' bundles are never touched.
/// An app with neither shows its bundle's name and icon, as before.
@Observable
final class HomeAppCustomizationStore {
    static let shared = HomeAppCustomizationStore()

    /// The custom names, by Home Screen key.
    private(set) var names: [String: String] = [:]
    /// Goes up when an icon changes, so the views showing icons read
    /// the new one.
    private(set) var iconRevision = 0
    @ObservationIgnored private var iconCache: [String: UIImage] = [:]
    /// Guards the names and the icon cache: the multitask dock looks
    /// apps up off the main thread, while changes are made on it.
    @ObservationIgnored private let lock = NSLock()

    private static let defaultsKey = "ZCAppCustomNamesV1"

    private init() {
        if let data = LCUtils.appGroupUserDefault.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            names = decoded
        }
    }

    /// The key an app is customized under: its Home Screen key, the
    /// same one its icon on the Home Screen carries.
    static func key(for app: LCAppModel) -> String? {
        app.homeKey
    }

    /// The same key from an app's info alone, for the multitask dock
    /// and switcher, which hold apps by their info.
    static func key(for appInfo: LCAppInfo) -> String? {
        guard let bundleIdentifier = appInfo.bundleIdentifier(),
              let relativeBundlePath = appInfo.relativeBundlePath else {
            return nil
        }
        return "\(bundleIdentifier):\(relativeBundlePath)"
    }

    /// The name the person gave the app, or nil when it goes by its
    /// bundle's name.
    func customName(for app: LCAppModel) -> String? {
        Self.key(for: app).flatMap { customName(forKey: $0) }
    }

    /// The name the person gave the app with this info, or nil.
    func customName(for appInfo: LCAppInfo) -> String? {
        Self.key(for: appInfo).flatMap { customName(forKey: $0) }
    }

    private func customName(forKey key: String) -> String? {
        lock.lock()
        let stored = names[key]
        lock.unlock()
        let name = stored?.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name : nil
    }

    /// Gives the app a name of its own, or takes it away with nil or
    /// an empty name, so it goes by its bundle's name again.
    func setName(_ name: String?, for app: LCAppModel) {
        guard let key = Self.key(for: app) else {
            return
        }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        names[key] = trimmed?.isEmpty == false ? trimmed : nil
        let saved = names
        lock.unlock()
        if let data = try? JSONEncoder().encode(saved) {
            LCUtils.appGroupUserDefault.set(data, forKey: Self.defaultsKey)
        }
        app.objectWillChange.send()
    }

    /// The icon the person gave the app, or nil when it shows its
    /// bundle's icon. One read before is kept in memory.
    func customIcon(for app: LCAppModel) -> UIImage? {
        Self.key(for: app).flatMap { customIcon(forKey: $0) }
    }

    /// The icon the person gave the app with this info, or nil.
    func customIcon(for appInfo: LCAppInfo) -> UIImage? {
        Self.key(for: appInfo).flatMap { customIcon(forKey: $0) }
    }

    private func customIcon(forKey key: String) -> UIImage? {
        _ = iconRevision
        lock.lock()
        let cached = iconCache[key]
        lock.unlock()
        if let cached {
            return cached
        }
        guard let image = UIImage(contentsOfFile: iconURL(forKey: key).path) else {
            return nil
        }
        lock.lock()
        iconCache[key] = image
        lock.unlock()
        return image
    }

    /// Gives the app an icon of its own, or takes it away with nil,
    /// so it shows its bundle's icon again.
    func setIcon(_ image: UIImage?, for app: LCAppModel) {
        guard let key = Self.key(for: app) else {
            return
        }
        let url = iconURL(forKey: key)
        if let image, let data = image.pngData() {
            try? data.write(to: url)
            lock.lock()
            iconCache[key] = image
            lock.unlock()
        } else {
            try? FileManager.default.removeItem(at: url)
            lock.lock()
            iconCache[key] = nil
            lock.unlock()
        }
        iconRevision += 1
        // The app's icons are drawn again, so the Home Screen and
        // everything showing them picks the change up.
        app.iconGeneration += 1
    }

    /// Whether the person gave the app a name or an icon of its own.
    func hasCustomization(for app: LCAppModel) -> Bool {
        customName(for: app) != nil || customIcon(for: app) != nil
    }

    /// Takes away the name and icon the person gave the app, so it
    /// shows its bundle's again.
    func reset(for app: LCAppModel) {
        setName(nil, for: app)
        setIcon(nil, for: app)
    }

    /// Where an app's custom icon is kept, by its key.
    private func iconURL(forKey key: String) -> URL {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ZCCustomIcons", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safe = key.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return directory.appendingPathComponent(safe + ".png")
    }
}
