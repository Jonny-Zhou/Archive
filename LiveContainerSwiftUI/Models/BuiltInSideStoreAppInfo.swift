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
            return nil;
        }
        
        // V3: the bundle's own raw artwork with only the
        // system corner; older caches are IconServices
        // renderings with the baked ring margin.
        for legacyName in ["LCAppIconLight.png", "LCAppIconDark.png"] {
            try? FileManager.default.removeItem(at: iconCacheUrl.appendingPathComponent(legacyName))
        }
        let cachedIconURL : URL;
        if(isDarkIcon) {
            cachedIconURL = iconCacheUrl.appendingPathComponent("LCAppIconDarkV3.png");
        } else {
            cachedIconURL = iconCacheUrl.appendingPathComponent("LCAppIconLightV3.png");
        }
        
        var ans: UIImage? = nil
        if(FileManager.default.fileExists(atPath: cachedIconURL.path)) {
            ans = UIImage(contentsOfFile: cachedIconURL.path)
        }
        
        if let ans {
            return ans
        }
        
        ans = UIImage.rawIcon(forBundleURL: URL(fileURLWithPath: bundlePath()), isDarkIcon: isDarkIcon)
        if let ans {
            saveCGImage(ans.cgImage, cachedIconURL)
        }
        
        if isDarkIcon {
            cachedIconDark = ans
        } else {
            cachedIcon = ans
        }

        return ans;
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
