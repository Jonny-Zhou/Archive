//
//  MultitaskManager.swift
//  LiveContainer
//
//  Created by s s on 2026/3/20.
//

enum MultitaskMode : Int {
    case virtualWindow = 0
    case nativeWindow = 1
}

extension Notification.Name {
    /// Posted whenever a multitask guest container registers or
    /// unregisters, i.e. whenever `MultitaskManager.isMultitasking()`
    /// may have changed. Used by the rotation-lock policy.
    static let lcGuestRunningStateChanged = Notification.Name("LCGuestRunningStateChanged")
}

@objc class MultitaskManager : NSObject {
    static private var usingMultitaskContainers : [String] = []
    
    @objc class func registerMultitaskContainer(container: String) {
        usingMultitaskContainers.append(container)
        NotificationCenter.default.post(name: .lcGuestRunningStateChanged, object: nil)
    }
    
    @objc class func unregisterMultitaskContainer(container: String) {
        usingMultitaskContainers.removeAll(where: { c in
            return c == container
        })
        NotificationCenter.default.post(name: .lcGuestRunningStateChanged, object: nil)
    }
    
    @objc class func isUsing(container: String) -> Bool {
        return usingMultitaskContainers.contains { c in
            return c == container
        }
    }
    
    @objc class func isMultitasking() -> Bool {
        return usingMultitaskContainers.count > 0
    }
}
