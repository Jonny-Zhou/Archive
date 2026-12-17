//
//  BuiltInSideStoreAppInfo.swift
//  LiveContainer
//
//  Created by s s on 2026/4/12.
//

final class BuiltInSideStoreAppInfo : LCAppInfo {
    static let shared = BuiltInSideStoreAppInfo()

    private override init() {
        super.init(bundlePath: Bundle.main.bundleURL.appendingPathComponent("Frameworks/SideStoreApp.framework").path)
    }
    
    override func iconIsDarkIcon(_ isDarkIcon: Bool) -> UIImage! {
        if isDarkIcon {
            if let cachedIconDark {
                return cachedIconDark
            }
            
        } else {
            if let cachedIcon {
                return cachedIcon
            }
        }
        guard let iconCacheUrl = ensureAndGetIconCacheFolder() else {
            return LCIconPlaceholderImage();
        }

        // V3: the bundle's own raw artwork with only the
        // system corner; older caches are IconServices
        // renderings with the baked ring margin. Cache
        // first, generation in the background — the
        // catalog parse stays off the launch path, and
        // legacy files drop only once V3 exists.
        let cachedIconURL = iconCacheUrl.appendingPathComponent(isDarkIcon ? "LCAppIconDarkV3.png" : "LCAppIconLightV3.png")

        if let ans = UIImage(contentsOfFile: cachedIconURL.path) {
            if isDarkIcon {
                cachedIconDark = ans
            } else {
                cachedIcon = ans
            }
            return ans
        }

        scheduleIconGeneration(isDarkIcon: isDarkIcon, cacheFolder: iconCacheUrl)

        // Interim: the previous cache generation when
        // still on disk, else the placeholder.
        if let interim = UIImage(contentsOfFile: iconCacheUrl.appendingPathComponent(isDarkIcon ? "LCAppIconDark.png" : "LCAppIconLight.png").path) {
            return interim
        }
        return LCIconPlaceholderImage();
    }

    private static let generationQueue = DispatchQueue(label: "com.kdt.livecontainer.sidestore-icon-generation")
    private static var generationsInFlight: Set<Bool> = []

    private func scheduleIconGeneration(isDarkIcon: Bool, cacheFolder: URL) {
        let alreadyRunning = Self.generationQueue.sync { () -> Bool in
            if Self.generationsInFlight.contains(isDarkIcon) {
                return true
            }
            Self.generationsInFlight.insert(isDarkIcon)
            return false
        }
        guard !alreadyRunning else { return }
        let path = bundlePath() ?? ""
        Self.generationQueue.async { [weak self] in
            let generated = UIImage.rawIcon(forBundleURL: URL(fileURLWithPath: path), isDarkIcon: isDarkIcon)
            Self.generationsInFlight.remove(isDarkIcon)
            // Nothing without an imageRef may enter the
            // caches or reach the UI.
            guard let generated = LCIconBitmapImage(generated) else {
                NSLog("LCIcon generate: SideStore dark=%d produced nothing, interim icon stays", isDarkIcon ? 1 : 0)
                return
            }
            let cachedIconURL = cacheFolder.appendingPathComponent(isDarkIcon ? "LCAppIconDarkV3.png" : "LCAppIconLightV3.png")
            saveCGImage(generated.cgImage, cachedIconURL)
            for legacyName in ["LCAppIconLight.png", "LCAppIconDark.png"] {
                try? FileManager.default.removeItem(at: cacheFolder.appendingPathComponent(legacyName))
            }
            NSLog("LCIcon generate: SideStore dark=%d done", isDarkIcon ? 1 : 0)
            DispatchQueue.main.async {
                if let self {
                    if isDarkIcon {
                        self.cachedIconDark = generated
                    } else {
                        self.cachedIcon = generated
                    }
                }
                NotificationCenter.default.post(name: .LCAppIconDidGenerate, object: nil, userInfo: ["bundlePath": path, "dark": isDarkIcon])
            }
        }
    }
    
    override var lastLaunched: Date!{
        get {
            return nil
        }
        
        set {
            
        }
    }
    
    private func ensureAndGetIconCacheFolder() -> URL? {
        let directory = LCPath.docPath
            .appendingPathComponent("SideStore/Library/Caches", isDirectory: true)
            .appendingPathComponent("BuiltInSideStoreIconCache", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                return nil
            }
        }
        return directory
    }
}
