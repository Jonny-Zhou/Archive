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
@property(nonatomic, copy) void (^pidAvailableHandler)(NSNumber *pid, NSError *error);
@end

