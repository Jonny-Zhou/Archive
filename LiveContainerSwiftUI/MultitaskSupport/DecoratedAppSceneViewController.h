#import "FoundationPrivate.h"
#import "AppSceneViewController.h"

API_AVAILABLE(ios(16.0))
@interface DecoratedAppSceneViewController : UIViewController<AppSceneViewControllerDelegate>
@property(nonatomic) AppSceneViewController* appSceneVC;
@property(nonatomic) UIStackView *view;
@property(nonatomic) UINavigationBar *navigationBar;
@property(nonatomic) UINavigationItem *navigationItem;
@property(nonatomic) UIView *resizeHandle;
@property(nonatomic) UIView* contentView;

@property(nonatomic) BOOL isMaximized;
@property(nonatomic) CGFloat scaleRatio;
- (instancetype)initWindowName:(NSString*)windowName bundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID rootVC:(UIViewController*)rootVC;
- (void)minimizeWindow;
- (void)minimizeWindowPiP;
- (void)unminimizeWindowPiP;
- (void)updateVerticalConstraints;
/// Shows this window's traffic lights (红绿灯) and restarts their
/// 5-second auto-hide timer, if a status-bar tap landed on the
/// leading (clock) half. Returns whether the tap was consumed;
/// a trailing-half tap returns NO so the guest still gets its
/// scroll-to-top.
- (BOOL)revealTrafficLightsForStatusBarTap:(UIAction *)action;
/// Re-evaluates which window is frontmost after a focus change:
/// that window's traffic lights show (timer restarted), every
/// other window's hide. Call after bringing a window to front,
/// minimizing, closing or maximizing one.
+ (void)refreshTrafficLightsForFocusChange;
/// Starts listening for the fixed-name Darwin notification every
/// multitask guest posts as a touch begins on it
/// (LC_GUEST_TOUCHED_NOTIFICATION), so the floating Home button can
/// wake from its five-second hide on a guest touch — a touch on the
/// app goes straight to its own process, past this process's
/// sendEvent and hit testing. Each guest touch is reposted as the
/// LCFloatingHomeButtonGuestTouch notification. Returns the
/// notify_register_dispatch status (0 is registered); calling again
/// returns the first call's status.
+ (uint32_t)registerGuestTouchWakeListener;
@property(nonatomic, copy) void (^pidAvailableHandler)(NSNumber *pid, NSError *error);
@end

