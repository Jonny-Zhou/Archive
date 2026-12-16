//
//  LCStatusBarManager.m
//  LiveContainer
//
//  Created by Duy Tran on 20/2/26.
//
#import "LCStatusBarManager.h"
#import "LiveContainerSwiftUI-Swift.h"
#import "VirtualWindowsHostView.h"
#import "DecoratedAppSceneViewController.h"

@implementation LCStatusBarManager
- (void)handleTapAction:(UIAction *)action {
    if(self.nativeWindowViewController) {
        [self.nativeWindowViewController handleStatusBarTapAction:action];
        return;
    }
    // The traffic lights get first claim on a virtual-window tap:
    // a tap on the clock's half of the status bar brings them back
    // and is consumed; anything else falls through to the guest's
    // scroll-to-top below, exactly as before.
    for (UIView *view in MultitaskDockManager.shared.windowHostingView.subviews.reverseObjectEnumerator) {
        DecoratedAppSceneViewController *window = (id)view._viewDelegate;
        if (view.hidden || ![window isKindOfClass:DecoratedAppSceneViewController.class]) {
            continue;
        }
        if ([window revealTrafficLightsForStatusBarTap:action]) {
            return;
        }
        break;
    }
    BOOL handledByVirtualWindow = [MultitaskDockManager.shared.windowHostingView handleStatusBarTapAction:action];
    if(!handledByVirtualWindow) {
        [super handleTapAction:action];
    }
}
@end

@implementation UIApplication(LiveContainer)
+ (Class)_statusBarManagerClass {
    if (@available(iOS 16.0, *)) {
        return LCStatusBarManager.class;
    } else {
        return UIStatusBarManager.class;
    }
}
@end
