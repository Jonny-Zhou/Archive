import UIKit
import SwiftUI
import Intents

@objc class AppDelegate: UIResponder, UIApplicationDelegate {

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        return LCOrientationPolicy.shared.supportedOrientations
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? ) -> Bool {
        LCOrientationPolicy.shared.startObserving()
        // On-by-default settings; registerDefaults keeps any value the
        // user explicitly stored. Mirrored in LCBootstrap for the
        // guest/bootstrap processes that read these keys directly.
        UserDefaults.standard.register(defaults: [
            "LCLoadTweaksToSelf": true,
            "LCIgnoreJITOnLaunch": true,
            "LCSwitchAppWithoutAsking": true,
        ])
        application.shortcutItems = nil
        UserDefaults.standard.removeObject(forKey: "LCNeedToAcquireJIT")
        
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            // Fix launching app if user opens JIT waiting dialog and kills the app. Won't trigger normally.
            if DataManager.shared.model.isJITModalOpen && !UserDefaults.standard.bool(forKey: "LCKeepSelectedWhenQuit"){
                UserDefaults.standard.removeObject(forKey: "selected")
                UserDefaults.standard.removeObject(forKey: "selectedContainer")
            }
        }
        
        // allow new scene pop up as a new fullscreen window
        method_exchangeImplementations(
            class_getInstanceMethod(UIApplication.self, #selector(UIApplication.requestSceneSessionActivation(_ :userActivity:options:errorHandler:)))!,
            class_getInstanceMethod(UIApplication.self, #selector(UIApplication.hook_requestSceneSessionActivation(_:userActivity:options:errorHandler:)))!)

        // remove symbol caches if user upgraded iOS
        if let lastIOSBuildVersion = LCUtils.appGroupUserDefault.string(forKey: "LCLastIOSBuildVersion"),
           let currentVersion = UIDevice.current.buildVersion,
           lastIOSBuildVersion == currentVersion {
            
        } else {
            LCUtils.appGroupUserDefault.removeObject(forKey: "symbolOffsetCache")
            LCUtils.appGroupUserDefault.setValue(UIDevice.current.buildVersion, forKey: "LCLastIOSBuildVersion")
        }
        
        return true
    }
    
    /// Background downloads: the system relaunches
    /// LC to deliver download events; hand the
    /// completion handler to the engine, which calls
    /// it once its background session is drained.
    /// Touching the engine here also reattaches it
    /// to transfers the system kept running.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        LCDownloadEngine.shared.backgroundCompletionHandler = completionHandler
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
    
    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        switch intent {
        case is ViewAppIntent: return ViewAppIntentHandler()
        default:
            return nil
        }
    }
}

class SceneDelegate: NSObject, UIWindowSceneDelegate, ObservableObject { // Make SceneDelegate conform ObservableObject
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        self.window = (scene as? UIWindowScene)?.keyWindow
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        LCOrientationPolicy.shared.refresh()
    }

}

/// Central orientation policy for LC's own UI (锁定屏幕旋转).
///
/// When the user enables the lock and no guest is running, LC's
/// windows are restricted to portrait. While any guest is
/// running/foreground the lock is released entirely so the guest
/// follows its own orientation (including the per-guest
/// LCOrientationLock enforced guest-side in TweakLoader). When
/// the lock is off, `.all` is returned and the Info.plist mask
/// governs exactly as before.
final class LCOrientationPolicy {
    static let shared = LCOrientationPolicy()
    static let storageKey = "lcLockScreenRotation"

    private var observing = false
    private var lastMask: UIInterfaceOrientationMask?

    private init() {}

    var isLockEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.storageKey)
    }

    /// Reuses the existing guest-running trackers: multitask
    /// guests register with MultitaskManager, and LCAppModel's
    /// isAppRunning covers the launch window (classic launches
    /// hand the whole process to the guest, so no LC UI remains
    /// to rotate until the process returns to the main UI).
    var isGuestRunning: Bool {
        if MultitaskManager.isMultitasking() {
            return true
        }
        let model = DataManager.shared.model
        return model.apps.contains { $0.isAppRunning }
            || model.hiddenApps.contains { $0.isAppRunning }
            || model.arm32EmuApps.contains { $0.isAppRunning }
    }

    var supportedOrientations: UIInterfaceOrientationMask {
        (isLockEnabled && !isGuestRunning) ? .portrait : .all
    }

    func startObserving() {
        guard !observing else { return }
        observing = true
        let center = NotificationCenter.default
        center.addObserver(forName: .lcGuestRunningStateChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
    }

    /// Re-asks UIKit for the supported orientations and, when
    /// (re-)locking, forces the interface back to portrait.
    func refresh() {
        let mask = supportedOrientations
        let maskChanged = mask != lastMask
        lastMask = mask
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if maskChanged {
                for window in windowScene.windows {
                    var vc = window.rootViewController
                    vc?.setNeedsUpdateOfSupportedInterfaceOrientationsCompat()
                    while let presented = vc?.presentedViewController {
                        presented.setNeedsUpdateOfSupportedInterfaceOrientationsCompat()
                        vc = presented
                    }
                }
            }
            if mask == .portrait, windowScene.interfaceOrientation != .portrait {
                if #available(iOS 16.0, *) {
                    windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
                } else {
                    UIViewController.attemptRotationToDeviceOrientation()
                }
            }
        }
    }
}

private extension UIViewController {
    func setNeedsUpdateOfSupportedInterfaceOrientationsCompat() {
        if #available(iOS 16.0, *) {
            setNeedsUpdateOfSupportedInterfaceOrientations()
        } else {
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }
}


@objc extension UIApplication {
    
    func hook_requestSceneSessionActivation(
        _ sceneSession: UISceneSession?,
        userActivity: NSUserActivity?,
        options: UIScene.ActivationRequestOptions?,
        errorHandler: ((any Error) -> Void)? = nil
    ) {
        var newOptions = options
        if newOptions == nil {
            newOptions = UIScene.ActivationRequestOptions()
        }
        newOptions!._setRequestFullscreen(UIScreen.main.bounds == self.keyWindow!.bounds)
        self.hook_requestSceneSessionActivation(sceneSession, userActivity: userActivity, options: newOptions, errorHandler: errorHandler)
    }
    
}

public class ViewAppIntentHandler: NSObject, ViewAppIntentHandling
{
    public func provideAppOptionsCollection(for intent: ViewAppIntent, with completion: @escaping (INObjectCollection<App>?, Error?) -> Void)
    {
        completion(INObjectCollection(items:[]), nil)
    }
}
