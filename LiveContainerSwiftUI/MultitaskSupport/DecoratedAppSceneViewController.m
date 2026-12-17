#import "DecoratedAppSceneViewController.h"
#import "ResizeHandleView.h"
#import "LiveContainerSwiftUI-Swift.h"
#import "AppSceneViewController.h"
#import "UIKitPrivate+MultitaskSupport.h"
#import "PiPManager.h"
#import "VirtualWindowsHostView.h"
#import "../../LiveContainer/Localization.h"
#import "utils.h"
#include <notify.h>

#pragma mark - Traffic lights (红绿灯)

/// The traffic lights' measurements, ported from zContainer's
/// LCWindowControlsCapsule (itself iPadOS 26.5's WindowControlsView):
/// where the capsule goes from the window's top-leading corner, its
/// size, and its dots' size, pitch and inset from its leading end.
/// zContainer has a small closed state that a tap expands; LC's
/// lights are always in the open state while shown (one tap acts),
/// and hide whole after the auto-hide delay instead.
typedef struct {
    CGPoint origin;
    CGSize size;
    CGFloat dot, pitch, inset;
} LCTrafficLightsMetrics;
/// iPad: a capsule 116 by 44 points, 10 points in from the corner,
/// with dots of 26 points 35.5 apart from 9.5 in.
static const LCTrafficLightsMetrics LCTrafficLightsPadMetrics = {
    {10.0, 10.0}, {116.0, 44.0}, 26.0, 35.5, 9.5,
};
/// iPhone: 80 by 32 points, 12 points in, with dots of 18 points
/// 24 apart from 7 in — the open controls would otherwise take a
/// third of the small screen's width.
static const LCTrafficLightsMetrics LCTrafficLightsPhoneMetrics = {
    {12.0, 10.0}, {80.0, 32.0}, 18.0, 24.0, 7.0,
};
static LCTrafficLightsMetrics LCTrafficLightsCurrentMetrics(void) {
    return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone ? LCTrafficLightsPhoneMetrics : LCTrafficLightsPadMetrics;
}
/// How far beyond the capsule a touch still counts, as the dots are
/// small and close together. Outside that, touches pass through to
/// the window below untouched.
static const CGFloat LCTrafficLightsTouchSlop = 12.0;
/// How much less than the status bar's height the lights move down
/// over a window at the top of the screen: SpringBoard puts its
/// controls 22 points lower under its 24-point status bar.
static const CGFloat LCTrafficLightsStatusBarClearance = 2.0;
/// How long the lights stay up after being shown or touched.
static const NSTimeInterval LCTrafficLightsAutoHideDelay = 5.0;

/// The traffic lights: a Liquid Glass capsule holding three dots —
/// close, minimize, and a green light that only answers the press.
/// The controller places it and owns showing and hiding it.
@interface LCTrafficLightsView : UIView
@property(nonatomic, copy) void (^closeAction)(void);
@property(nonatomic, copy) void (^minimizeAction)(void);
/// Fired when a dot is touched down, so the auto-hide timer can
/// restart. The green dot's whole behavior is this plus its press
/// feedback: it deliberately does nothing to the window.
@property(nonatomic, copy) void (^interactionAction)(void);
@end

@implementation LCTrafficLightsView {
    UIVisualEffectView *_glass;
    NSArray<UIButton *> *_dots;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    UIVisualEffect *effect;
    if (@available(iOS 26.0, *)) {
        effect = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
    } else {
        effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterial];
    }
    _glass = [[UIVisualEffectView alloc] initWithEffect:effect];
    _glass.userInteractionEnabled = NO;
    if (@available(iOS 26.0, *)) {
        _glass.cornerConfiguration = [UICornerConfiguration capsuleConfiguration];
    } else {
        _glass.clipsToBounds = YES;
        _glass.layer.cornerCurve = kCACornerCurveContinuous;
    }
    [self addSubview:_glass];

    // iPadOS's bright open-state colors.
    NSArray<UIColor *> *colors = @[
        [UIColor colorWithRed:1.000 green:0.045 blue:0.096 alpha:1],
        [UIColor colorWithRed:1.000 green:0.790 blue:0.000 alpha:1],
        [UIColor colorWithRed:0.000 green:0.794 blue:0.281 alpha:1],
    ];
    NSArray<NSString *> *labels = @[
        @"lc.common.close".loc,
        @"lc.multitask.trafficLights.minimize".loc,
        @"lc.multitask.trafficLights.green".loc,
    ];
    NSMutableArray<UIButton *> *dots = [NSMutableArray array];
    for (NSInteger index = 0; index < 3; index++) {
        UIButton *dot = [UIButton buttonWithType:UIButtonTypeCustom];
        dot.tag = index;
        dot.accessibilityLabel = labels[index];
        dot.backgroundColor = colors[index];
        dot.layer.cornerCurve = kCACornerCurveContinuous;
        [dot addTarget:self action:@selector(dotTouchDown:) forControlEvents:UIControlEventTouchDown];
        [dot addTarget:self action:@selector(dotTapped:) forControlEvents:UIControlEventTouchUpInside];
        [dot addTarget:self action:@selector(dotTouchEnded:) forControlEvents:UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        [self addSubview:dot];
        [dots addObject:dot];
    }
    _dots = dots;
    self.accessibilityLabel = @"lc.multitask.trafficLights".loc;
    self.alpha = 0;
    self.hidden = YES;
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _glass.frame = self.bounds;
    if (@available(iOS 26.0, *)) {
    } else {
        _glass.layer.cornerRadius = self.bounds.size.height / 2;
    }
    LCTrafficLightsMetrics metrics = LCTrafficLightsCurrentMetrics();
    BOOL rightToLeft = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    for (UIButton *dot in _dots) {
        CGFloat x = metrics.inset + dot.tag * metrics.pitch;
        if (rightToLeft) {
            x = self.bounds.size.width - x - metrics.dot;
        }
        dot.frame = CGRectMake(x, (self.bounds.size.height - metrics.dot) / 2, metrics.dot, metrics.dot);
        dot.layer.cornerRadius = metrics.dot / 2;
    }
}

/// Takes touches a little past its edges, as the dots are small.
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return CGRectContainsPoint(CGRectInset(self.bounds, -LCTrafficLightsTouchSlop, -LCTrafficLightsTouchSlop), point);
}

/// A touch anywhere on or near the capsule goes to the nearest dot,
/// as the dots are small and close together. Anything farther out
/// never reaches this view at all: hit testing falls through to
/// the window below.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || self.alpha < 0.01 || !self.userInteractionEnabled || ![self pointInside:point withEvent:event]) {
        return [super hitTest:point withEvent:event];
    }
    UIButton *nearest = nil;
    CGFloat nearestDistance = CGFLOAT_MAX;
    for (UIButton *dot in _dots) {
        CGFloat distance = hypot(point.x - dot.center.x, point.y - dot.center.y);
        if (distance < nearestDistance) {
            nearestDistance = distance;
            nearest = dot;
        }
    }
    return nearest ?: [super hitTest:point withEvent:event];
}

- (void)dotTouchDown:(UIButton *)dot {
    if (self.interactionAction) {
        self.interactionAction();
    }
    [UIView animateWithDuration:0.1 animations:^{
        dot.alpha = 0.65;
        dot.transform = CGAffineTransformMakeScale(0.88, 0.88);
    }];
}

- (void)dotTouchEnded:(UIButton *)dot {
    [UIView animateWithDuration:0.1 animations:^{
        dot.alpha = 1;
        dot.transform = CGAffineTransformIdentity;
    }];
}

- (void)dotTapped:(UIButton *)dot {
    [self dotTouchEnded:dot];
    if (dot.tag == 0) {
        if (self.closeAction) {
            self.closeAction();
        }
    } else if (dot.tag == 1) {
        if (self.minimizeAction) {
            self.minimizeAction();
        }
    }
    // The green light (tag 2) has no action by design: the press
    // feedback above and the restarted auto-hide timer are all it
    // does.
}

@end

@interface DecoratedAppSceneViewController()
@property(nonatomic) NSArray* activatedVerticalConstraints;
@property(nonatomic) NSString* dataUUID;
@property(nonatomic) int pid;
@property(nonatomic) CGRect originalFrame;
@property(nonatomic) UIBarButtonItem *maximizeButton;
@property(nonatomic) bool isAppTerminationRequested;
/// The traffic lights over this window's top-leading corner. Only
/// the frontmost visible window's lights are ever up: they are the
/// focused window's close/minimize chrome, and a replacement for
/// the window bar when 隐藏窗口栏 hides it.
@property(nonatomic) LCTrafficLightsView *trafficLights;
/// Counts reveals of the traffic lights, so only the latest one's
/// auto-hide timer hides them.
@property(nonatomic) NSUInteger trafficLightsReveal;
@end

@implementation DecoratedAppSceneViewController
- (instancetype)initWindowName:(NSString*)windowName bundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID rootVC:(UIViewController*)rootVC {
    self = [super initWithNibName:nil bundle:nil];
    self.view = [[UIStackView alloc] initWithFrame:self.view.frame];
    [MultitaskDockManager.shared.windowHostingView addSubview:self.view];
    [rootVC addChildViewController:self];
    
    _dataUUID = dataUUID;
    _scaleRatio = 1.0;
    _isMaximized = [NSUserDefaults.lcUserDefaults boolForKey:@"LCLaunchMultitaskMaximized"];
    _appSceneVC = [[AppSceneViewController alloc] initWithBundleId:bundleId dataUUID:dataUUID delegate:self];
    self.title = windowName;
    [self setupDecoratedView];
    
    [MultitaskDockManager.shared addRunningApp:windowName appUUID:dataUUID view:self.view];
    
    NSArray *menuItems = @[
        [UIAction actionWithTitle:@"lc.multitask.copyPid".loc image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil handler:^(UIAction * _Nonnull action) {
            UIPasteboard.generalPasteboard.string = @(self.appSceneVC.pid).stringValue;
        }],
        [UIAction actionWithTitle:@"lc.multitask.enablePip".loc image:[UIImage systemImageNamed:@"pip.enter"] identifier:nil handler:^(UIAction * _Nonnull action) {
            if ([PiPManager.shared isPiPWithVC:self.appSceneVC]) {
                [PiPManager.shared stopPiP];
            } else {
                [PiPManager.shared startPiPWithVC:self.appSceneVC];
            }
        }],
        [UICustomViewMenuElement elementWithViewProvider:^UIView *(UICustomViewMenuElement *element) {
            return [self scaleSliderViewWithTitle:@"lc.multitask.scale".loc min:0.5 max:2.0 value:self.scaleRatio stepInterval:0.01];
        }]
    ];
    

    __weak typeof(self) weakSelf = self;
    [self.navigationItem setTitleMenuProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions){
        if(!weakSelf.appSceneVC.isAppRunning) {
            return [UIMenu menuWithTitle:NSLocalizedString(@"lc.multitaskAppWindow.appTerminated", nil) children:@[]];
        } else {
            NSString *pidText = [NSString stringWithFormat:@"PID: %d", weakSelf.pid];
            return [UIMenu menuWithTitle:pidText children:menuItems];
        }
    }];
    
    UIImage *minimizeImage = [UIImage systemImageNamed:@"minus.circle"];
    UIImageConfiguration *minimizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    minimizeImage = [minimizeImage imageWithConfiguration:minimizeConfig];
    UIBarButtonItem *minimizeButton = [[UIBarButtonItem alloc] initWithImage:minimizeImage style:UIBarButtonItemStylePlain target:self action:@selector(minimizeWindow)];
    minimizeButton.tintColor = [UIColor systemYellowColor];
    
    NSString *maximizeImageName = _isMaximized ? @"arrow.down.right.and.arrow.up.left.circle" : @"arrow.up.left.and.arrow.down.right.circle";
    UIImage *maximizeImage = [UIImage systemImageNamed:maximizeImageName];
    UIImageConfiguration *maximizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    maximizeImage = [maximizeImage imageWithConfiguration:maximizeConfig];
    self.maximizeButton = [[UIBarButtonItem alloc] initWithImage:maximizeImage style:UIBarButtonItemStylePlain target:self action:@selector(maximizeWindow)];
    self.maximizeButton.tintColor = [UIColor systemGreenColor];
    
    UIImage *closeImage = [UIImage systemImageNamed:@"xmark.circle"];
    UIImageConfiguration *closeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    closeImage = [closeImage imageWithConfiguration:closeConfig];
    UIBarButtonItem *closeButton = [[UIBarButtonItem alloc] initWithImage:closeImage style:UIBarButtonItemStylePlain target:self action:@selector(closeWindow)];
    closeButton.tintColor = [UIColor systemRedColor];
    
    NSArray *barButtonItems = @[closeButton, self.maximizeButton, minimizeButton];
    if([NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"]) {
        // resize handle overlaps the close button, so put the buttons on the left
        self.navigationItem.leftBarButtonItems = barButtonItems;
    } else {
        self.navigationItem.rightBarButtonItems = barButtonItems;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self adjustNavigationBarButtonSpacingWithNegativeSpacing:-8.0 rightMargin:-4.0];
    });

    // A new window opens frontmost: its traffic lights show, and
    // the window it covered loses its own.
    [DecoratedAppSceneViewController refreshTrafficLightsForFocusChange];

    return self;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self placeTrafficLights];
}

- (void)setupDecoratedView {
    CGFloat navBarHeight = 44;
    BOOL isLandscape = UIInterfaceOrientationIsLandscape(UIApp.statusBarOrientation);
    CGRect frame = CGRectMake(0, 0, isLandscape ? 480 : 320, (isLandscape ? 320 : 480) + navBarHeight);
    CGPoint rootViewCenter = self.view.superview.center;
    frame.origin = CGPointMake(rootViewCenter.x - frame.size.width / 2, rootViewCenter.y - frame.size.height / 2);
    
    if(_isMaximized) {
        CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
        // save origin as normalized coordinates
        frame.origin.x /= maxFrame.size.width;
        frame.origin.y /= maxFrame.size.height;
        self.originalFrame = frame;
    } else {
        self.view.frame = frame;
    }
    
    // Navigation bar
    UINavigationBar *navigationBar = [[UINavigationBar alloc] initWithFrame:CGRectMake(0, 0, self.view.frame.size.width, navBarHeight)];
    navigationBar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    UINavigationItem *navigationItem = [[UINavigationItem alloc] initWithTitle:self.title];
    navigationBar.items = @[navigationItem];
    
    self.view.axis = UILayoutConstraintAxisVertical;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.view.layer.cornerRadius = 10;
    self.view.layer.masksToBounds = YES;

    self.navigationBar = navigationBar;
    self.navigationItem = navigationBar.items.firstObject;
    if (!self.navigationBar.superview) {
        [self.view addArrangedSubview:self.navigationBar];
    }
    
    CGRect contentFrame = CGRectMake(0, 0, self.view.frame.size.width, self.view.frame.size.height - navBarHeight);
    UIView *fixedPositionContentView = [[UIView alloc] initWithFrame:contentFrame];
    self.contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    if([NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"]) {
        [self.view insertArrangedSubview:fixedPositionContentView atIndex:0];
    } else {
        [self.view addArrangedSubview:fixedPositionContentView];
    }
    [self.view sendSubviewToBack:fixedPositionContentView];
    
    self.contentView = [[UIView alloc] initWithFrame:contentFrame];
    self.contentView.layer.anchorPoint = self.contentView.layer.position = CGPointMake(0, 0);
    self.contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [fixedPositionContentView addSubview:self.contentView];
    
    UIPanGestureRecognizer *moveGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(moveWindow:)];
    moveGesture.minimumNumberOfTouches = 1;
    moveGesture.maximumNumberOfTouches = 1;
    [self.navigationBar addGestureRecognizer:moveGesture];

    // Resize handle in the bottom-right corner
    UIPanGestureRecognizer *resizeGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(resizeWindow:)];
    resizeGesture.minimumNumberOfTouches = 1;
    resizeGesture.maximumNumberOfTouches = 1;
    self.resizeHandle = [[ResizeHandleView alloc] initWithFrame:CGRectMake(self.view.frame.size.width - navBarHeight, self.view.frame.size.height - navBarHeight, navBarHeight, navBarHeight)];
    self.resizeHandle.alpha = _isMaximized ? 0.0 : 1.0;
    [self.resizeHandle addGestureRecognizer:resizeGesture];
    [self.view addSubview:self.resizeHandle];
    
    self.view.layer.borderWidth = _isMaximized ? 0.0 : 1.0;
    self.view.layer.borderColor = UIColor.secondarySystemBackgroundColor.CGColor;
    
    [self addChildViewController:_appSceneVC];
    [self.view insertSubview:_appSceneVC.view atIndex:0];
    _appSceneVC.view.translatesAutoresizingMaskIntoConstraints = NO;
    
    [self updateVerticalConstraints];
    [NSLayoutConstraint activateConstraints:@[
        [_appSceneVC.view.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_appSceneVC.view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];

    // The traffic lights, over the window's top-leading corner.
    // Red and yellow take the same paths as the window bar's close
    // and minimize buttons; green only answers the press.
    LCTrafficLightsView *trafficLights = [[LCTrafficLightsView alloc] initWithFrame:CGRectZero];
    __weak typeof(self) weakSelf = self;
    trafficLights.closeAction = ^{
        [weakSelf closeWindow];
    };
    trafficLights.minimizeAction = ^{
        [weakSelf minimizeWindow];
    };
    trafficLights.interactionAction = ^{
        [weakSelf revealTrafficLights];
    };
    [self.view addSubview:trafficLights];
    self.trafficLights = trafficLights;
    [self placeTrafficLights];

    NSUserDefaults *defaults = NSUserDefaults.lcSharedDefaults;

    [defaults addObserver:self forKeyPath:@"LCMultitaskBottomWindowBar" options:NSKeyValueObservingOptionNew context:NULL];
    [defaults addObserver:self forKeyPath:@"LCMultitaskHideWindowBar" options:NSKeyValueObservingOptionNew context:NULL];
    [self updateOriginalFrame];
}


// Scale slider shown in the window title menu
- (UIView *)scaleSliderViewWithTitle:(NSString *)title min:(CGFloat)minValue max:(CGFloat)maxValue value:(CGFloat)initialValue stepInterval:(CGFloat)step {
    UIView *containerView = [[UIView alloc] init];
    containerView.translatesAutoresizingMaskIntoConstraints = NO;
    containerView.exclusiveTouch = YES;

    UIStackView *stackView = [[UIStackView alloc] init];
    stackView.axis = UILayoutConstraintAxisVertical;
    stackView.spacing = 0.0;
    stackView.translatesAutoresizingMaskIntoConstraints = NO;
    [containerView addSubview:stackView];
    
    [NSLayoutConstraint activateConstraints:@[
        [stackView.topAnchor constraintEqualToAnchor:containerView.topAnchor constant:10.0],
        [stackView.bottomAnchor constraintEqualToAnchor:containerView.bottomAnchor constant:-8.0],
        [stackView.leadingAnchor constraintEqualToAnchor:containerView.leadingAnchor constant:16.0],
        [stackView.trailingAnchor constraintEqualToAnchor:containerView.trailingAnchor constant:-16.0]
    ]];
    
    UILabel *label = [[UILabel alloc] init];
    label.text = title;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.font = [UIFont boldSystemFontOfSize:12.0];
    [stackView addArrangedSubview:label];
    
    _UIPrototypingMenuSlider *slider = [[_UIPrototypingMenuSlider alloc] init];
    slider.minimumValue = minValue;
    slider.maximumValue = maxValue;
    slider.value = initialValue;
    slider.stepSize = step;
    
    NSLayoutConstraint *sliderHeight = [slider.heightAnchor constraintEqualToConstant:40.0];
    sliderHeight.active = YES;
    
    [stackView addArrangedSubview:slider];
    
    [slider addTarget:self action:@selector(scaleSliderChanged:) forControlEvents:UIControlEventValueChanged];
    
    return containerView;
}

- (void)scaleSliderChanged:(_UIPrototypingMenuSlider *)slider {
    self.scaleRatio = slider.value;
    self.appSceneVC.scaleRatio = _scaleRatio;
    if(self.appSceneVC.usesHostingControllerAPI) {
        self.appSceneVC.contentView.transform = CGAffineTransformMakeScale(_scaleRatio, _scaleRatio);
    } else {
        self.appSceneVC.contentView.layer.sublayerTransform = CATransform3DMakeScale(_scaleRatio, _scaleRatio, 1.0);
    }
    __weak typeof(self) weakSelf = self;
    [self.appSceneVC updateFrameWithSettingsBlock:^(UIMutableApplicationSceneSettings *settings) {
        if(weakSelf.isMaximized) {
            [weakSelf updateMaximizedSafeAreaWithSettings:settings];
        } else {
            // it seems some apps don't honor these settings so we don't cover the top of the app
            settings.peripheryInsets = UIEdgeInsetsZero;
            settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
        }
    }];
}

- (void)closeWindow {
    _isAppTerminationRequested = true;
    if([_appSceneVC isAppRunning]) {
        [_appSceneVC terminate];
    } else {
        [self appSceneVCAppDidExit:self.appSceneVC];
    }
}

- (void)minimizeWindow {
    if (self.view.hidden) return;
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.alpha = 0;
        self.view.transform = CGAffineTransformMakeScale(0.1, 0.1);
    } completion:^(BOOL finished) {
        if (!finished) return;
        self.view.hidden = YES;
        self.view.transform = CGAffineTransformIdentity;
        [self.view.superview sendSubviewToBack:self.view];
        // Focus passes to the window underneath: its lights show.
        [DecoratedAppSceneViewController refreshTrafficLightsForFocusChange];
    }];
}

- (void)minimizeWindowPiP {
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.alpha = 0;
    } completion:^(BOOL finished) {
        self.view.hidden = YES;
        [DecoratedAppSceneViewController refreshTrafficLightsForFocusChange];
    }];
}

- (void)unminimizeWindowPiP {
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.hidden = NO;
        self.view.alpha = 1;
    } completion:nil];
    [DecoratedAppSceneViewController refreshTrafficLightsForFocusChange];
}

- (void)maximizeWindow {
    void (^updateSettingsBlock)(UIMutableApplicationSceneSettings *settings);
    
    [self.view layoutIfNeeded];
    if (self.isMaximized) {
        updateSettingsBlock = ^(UIMutableApplicationSceneSettings *settings) {
            [self updateWindowedFrameWithSettings:settings];
        };
        CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
        CGRect newFrame = CGRectMake(self.originalFrame.origin.x * maxFrame.size.width, self.originalFrame.origin.y * maxFrame.size.height, self.originalFrame.size.width, self.originalFrame.size.height);
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            self.view.frame = newFrame;
            self.view.layer.borderWidth = 1;
            self.resizeHandle.alpha = 1;
            
            [self.appSceneVC updateSettingsWithBlock:updateSettingsBlock];
            
            [self.view layoutIfNeeded];
        } completion:^(BOOL finished) {
            self.isMaximized = NO;
            UIImage *maximizeImage = [UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right.circle"];
            UIImageConfiguration *maximizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
            self.maximizeButton.image = [maximizeImage imageWithConfiguration:maximizeConfig];
            [DecoratedAppSceneViewController refreshTrafficLightsForFocusChange];
        }];
    } else {
        updateSettingsBlock = ^(UIMutableApplicationSceneSettings *settings) {
            [self updateMaximizedFrameWithSettings:settings];
        };
        [self updateOriginalFrame];
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            self.isMaximized = YES;
            [self updateVerticalConstraints];
            
            self.view.layer.borderWidth = 0;
            self.resizeHandle.alpha = 0;
            
            [self.appSceneVC updateSettingsWithBlock:updateSettingsBlock];
            
            [self.view layoutIfNeeded];
        } completion:^(BOOL finished) {
            UIImage *restoreImage = [UIImage systemImageNamed:@"arrow.down.right.and.arrow.up.left.circle"];
            UIImageConfiguration *restoreConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
            self.maximizeButton.image = [restoreImage imageWithConfiguration:restoreConfig];
            [DecoratedAppSceneViewController refreshTrafficLightsForFocusChange];
        }];
    }
}

#pragma mark - Traffic lights

/// The frontmost window still on screen, or nil when every window
/// is minimized or closed. The host view's subview order is the
/// windows' stacking order, so the last visible one is focused.
+ (DecoratedAppSceneViewController *)frontmostVisibleWindow {
    for (UIView *view in MultitaskDockManager.shared.windowHostingView.subviews.reverseObjectEnumerator) {
        DecoratedAppSceneViewController *window = (id)view._viewDelegate;
        if (!view.hidden && [window isKindOfClass:DecoratedAppSceneViewController.class]) {
            return window;
        }
    }
    return nil;
}

/// After a focus change, the frontmost window's lights show with a
/// fresh auto-hide timer and every other window's hide: there is
/// one set of lights, belonging to the focused window. Runs on the
/// main queue so a burst of changes (minimize-all's completions)
/// settles into a single evaluation.
+ (void)refreshTrafficLightsForFocusChange {
    dispatch_async(dispatch_get_main_queue(), ^{
        DecoratedAppSceneViewController *frontmost = [self frontmostVisibleWindow];
        for (UIView *view in MultitaskDockManager.shared.windowHostingView.subviews) {
            DecoratedAppSceneViewController *window = (id)view._viewDelegate;
            if (![window isKindOfClass:DecoratedAppSceneViewController.class]) {
                continue;
            }
            if (window == frontmost) {
                [window revealTrafficLights];
            } else {
                [window hideTrafficLights];
            }
        }
    });
}

/// Shows the lights, then hides them again after
/// LCTrafficLightsAutoHideDelay, unless another reveal came in
/// meanwhile. Every reveal — a status-bar tap, a touch on the
/// lights, a focus change — restarts the delay.
- (void)revealTrafficLights {
    if (self.view.hidden) {
        [self hideTrafficLights];
        return;
    }
    NSUInteger reveal = ++self.trafficLightsReveal;
    [self.view bringSubviewToFront:self.trafficLights];
    // Placed for where the window stands now, before it shows, so
    // it never travels to its place in view.
    [self placeTrafficLights];
    self.trafficLights.hidden = NO;
    [UIView animateWithDuration:0.2 animations:^{
        self.trafficLights.alpha = 1;
    }];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(LCTrafficLightsAutoHideDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (!self || reveal != self.trafficLightsReveal) return;
        if ([DecoratedAppSceneViewController frontmostVisibleWindow] != self) return;
        [self hideTrafficLights];
    });
}

/// Hides the lights. Hidden, they take no touches at all.
- (void)hideTrafficLights {
    NSUInteger reveal = ++self.trafficLightsReveal;
    [UIView animateWithDuration:0.3 animations:^{
        self.trafficLights.alpha = 0;
    } completion:^(BOOL finished) {
        if (reveal == self.trafficLightsReveal) {
            self.trafficLights.hidden = YES;
        }
    }];
}

/// Puts the lights in the window's top-leading corner, where
/// LCTrafficLightsCurrentMetrics says. Over a window filling the
/// screen they go as far in from the screen's leading safe area,
/// and 2 points less than the status bar's height lower, as
/// SpringBoard moves its controls for a window at the top of the
/// screen — so a maximized window's lights sit at the screen's
/// top-left, under the clock.
- (void)placeTrafficLights {
    LCTrafficLightsView *lights = self.trafficLights;
    if (!lights) {
        return;
    }
    LCTrafficLightsMetrics metrics = LCTrafficLightsCurrentMetrics();
    BOOL rightToLeft = self.view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat width = self.view.bounds.size.width;
    CGFloat height = self.view.bounds.size.height;
    // A window filling the screen keeps them clear of the parts of
    // the screen it covers.
    UIEdgeInsets safeArea = self.isMaximized ? self.view.safeAreaInsets : UIEdgeInsetsZero;
    CGFloat x = (rightToLeft ? safeArea.right : safeArea.left) + metrics.origin.x;
    if (rightToLeft) {
        x = width - x - metrics.size.width;
    }
    CGFloat statusBarClearance = 0;
    UIStatusBarManager *statusBar = self.view.window.windowScene.statusBarManager;
    BOOL reachesTop = CGRectGetMinY([self.view convertRect:self.view.bounds toView:nil]) < 1;
    if (self.isMaximized && reachesTop && statusBar && !statusBar.isStatusBarHidden) {
        statusBarClearance = MAX(CGRectGetHeight(statusBar.statusBarFrame) - LCTrafficLightsStatusBarClearance, 0);
    }
    CGFloat y = statusBarClearance + metrics.origin.y;
    // LC windows can shrink far below zContainer's minimum size;
    // keep the capsule inside the window rather than clipped away
    // by its rounded corners.
    x = MAX(0, MIN(x, MAX(0, width - metrics.size.width)));
    y = MAX(0, MIN(y, MAX(0, height - metrics.size.height)));
    lights.frame = CGRectMake(x, y, metrics.size.width, metrics.size.height);
}

/// A tap on the status bar's leading half — the clock's — brings
/// the lights back; a tap on the other half still reaches the
/// guest as its scroll-to-top, as zContainer divides it. Without a
/// position, any tap shows them.
- (BOOL)revealTrafficLightsForStatusBarTap:(UIAction *)action {
    if ([DecoratedAppSceneViewController frontmostVisibleWindow] != self) {
        return NO;
    }
    SEL xPosition = NSSelectorFromString(@"xPosition");
    if ([action respondsToSelector:xPosition]) {
        CGFloat x = [[action valueForKey:@"xPosition"] doubleValue];
        CGFloat width = self.view.window ? self.view.window.bounds.size.width : UIScreen.mainScreen.bounds.size.width;
        BOOL leading = self.view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft ? x > width / 2 : x < width / 2;
        if (!leading) return NO;
    }
    [self revealTrafficLights];
    return YES;
}

- (void)appSceneVCAppDidExit:(AppSceneViewController*)vc {
    BOOL skipTerminationScreen = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCSkipTerminatedScreen"];
    BOOL isManual = _isAppTerminationRequested;
    if(isManual || skipTerminationScreen) {
        
        MultitaskDockManager *dock = [MultitaskDockManager shared];
        [dock removeRunningApp:self.dataUUID];
        
        self.view.layer.masksToBounds = NO;
        [UIView transitionWithView:self.view duration:0.4 options:UIViewAnimationOptionTransitionCurlUp animations:^{
            self.view.hidden = YES;
        } completion:^(BOOL b){
            [self.view removeFromSuperview];
            // Focus passes to the window underneath: its lights show.
            [DecoratedAppSceneViewController refreshTrafficLightsForFocusChange];
        }];
        
        if(skipTerminationScreen) {
            [MultitaskRelaunchManager scheduleRelaunchIfNeededWithBundleId:self.appSceneVC.bundleId dataUUID:self.dataUUID isManualTermination:isManual];
        }
    } else {
        UILabel *label = [[UILabel alloc] initWithFrame:self.view.bounds];
        label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        label.lineBreakMode = NSLineBreakByWordWrapping;
        label.numberOfLines = 0;
        label.text = NSLocalizedString(@"lc.multitaskAppWindow.appTerminated", @"");
        label.textAlignment = NSTextAlignmentCenter;
        [self.view insertSubview:label atIndex:0];
    }
}

- (void)appSceneVC:(AppSceneViewController*)vc didInitializeWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if(error) {
            [vc appTerminationCleanUp];
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"lc.common.error".loc message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"lc.common.ok".loc style:UIAlertActionStyleCancel handler:nil]];
            [alert addAction:[UIAlertAction actionWithTitle:@"lc.common.copy".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
                UIPasteboard.generalPasteboard.string = error.localizedDescription;
            }]];
            [self presentViewController:alert animated:YES completion:nil];
        } else {
            self.pid = vc.pid;
            [self updateOriginalFrame];
            if (self.pidAvailableHandler) {
                self.pidAvailableHandler(@(self.pid), nil);
            }
        }
    });
}

- (void)appSceneVCWillActivateScene:(AppSceneViewController *)vc {
    // Set up initial settings such as frame, safe area, etc
    [self appSceneVC:vc didUpdateFromSettings:vc.presenter.scene.settings.mutableCopy transitionContext:nil lifecycleActionType:0];
}

- (void)appSceneVC:(AppSceneViewController*)vc didUpdateFromSettings:(UIMutableApplicationSceneSettings *)baseSettings transitionContext:(id)newContext lifecycleActionType:(uint32_t)actionType {
    [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
        settings.userInterfaceStyle = baseSettings.userInterfaceStyle;
        settings.interfaceOrientation = baseSettings.interfaceOrientation;
        settings.deviceOrientation = baseSettings.deviceOrientation;
        settings.foreground = YES;
        
        if(self.isMaximized) {
            [self updateMaximizedFrameWithSettings:settings];
        } else {
            [self updateWindowedFrameWithSettings:settings];
        }
        CGRect newFrame = CGRectMake(0, 0, self.view.bounds.size.width, self.view.bounds.size.height - self.navigationBar.frame.size.height/self.scaleRatio);
        
        if(UIInterfaceOrientationIsLandscape(baseSettings.interfaceOrientation)) {
            settings.frame = CGRectMake(0, 0, newFrame.size.height, newFrame.size.width);
        } else {
            settings.frame = CGRectMake(0, 0, newFrame.size.width, newFrame.size.height);
        }
    }];
}

- (void)adjustNavigationBarButtonSpacingWithNegativeSpacing:(CGFloat)spacing rightMargin:(CGFloat)margin {
    if (!self.navigationBar) return;
    [self findAndAdjustButtonBarStackView:self.navigationBar withSpacing:spacing rightMargin:margin];
}

- (void)findAndAdjustButtonBarStackView:(UIView *)view withSpacing:(CGFloat)spacing rightMargin:(CGFloat)margin {
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:NSClassFromString(@"_UIButtonBarStackView")]) {
            if ([subview respondsToSelector:@selector(setSpacing:)]) {
                [(_UIButtonBarStackView *)subview setSpacing:spacing];
            }
            
            if (subview.superview) {
                for (NSLayoutConstraint *constraint in subview.superview.constraints) {
                    if ((constraint.firstItem == subview && constraint.firstAttribute == NSLayoutAttributeTrailing) ||
                        (constraint.secondItem == subview && constraint.secondAttribute == NSLayoutAttributeTrailing)) {
                        constraint.constant = (constraint.firstItem == subview) ? -margin : margin;
                        break;
                    }
                }
                
                [subview setNeedsLayout];
                [subview.superview setNeedsLayout];
            }
            
            return;
        }
        
        [self findAndAdjustButtonBarStackView:subview withSpacing:spacing rightMargin:margin];
    }
}


- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if([keyPath isEqualToString:@"LCMultitaskHideWindowBar"]) {
        [self updateVerticalConstraints];
        return;
    }
    [self.view layoutIfNeeded];
    [UIView animateWithDuration:0.3 animations:^{
        BOOL bottomWindowBar = [change[NSKeyValueChangeNewKey] boolValue];
        if(bottomWindowBar) {
            self.navigationItem.leftBarButtonItems = self.navigationItem.rightBarButtonItems;
            self.navigationItem.rightBarButtonItems = nil;
            [self.view addArrangedSubview:self.navigationBar];
        } else {
            self.navigationItem.rightBarButtonItems = self.navigationItem.leftBarButtonItems;
            self.navigationItem.leftBarButtonItems = nil;
            [self.view insertArrangedSubview:self.navigationBar atIndex:0];
        }
        
        [self updateVerticalConstraints];
        [self adjustNavigationBarButtonSpacingWithNegativeSpacing:-8.0 rightMargin:-4.0];
        
        if(_isMaximized) {
            [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                [self updateMaximizedFrameWithSettings:settings];
            }];
        }
        [self.view layoutIfNeeded];
    }];
}

- (void)moveWindow:(UIPanGestureRecognizer*)sender {
    if(_isMaximized) return;
    if(sender.state == UIGestureRecognizerStateBegan || sender.state == UIGestureRecognizerStateEnded) {
        // Handling the window is an interaction with the focused
        // window: its lights show and their timer restarts.
        [DecoratedAppSceneViewController refreshTrafficLightsForFocusChange];
    }

    CGPoint point = [sender translationInView:self.view];
    [sender setTranslation:CGPointZero inView:self.view];

    self.view.center = CGPointMake(self.view.center.x + point.x, self.view.center.y + point.y);
    [self updateOriginalFrame];
}

- (void)resizeWindow:(UIPanGestureRecognizer*)sender {
    if(_isMaximized) return;
    if(sender.state == UIGestureRecognizerStateBegan || sender.state == UIGestureRecognizerStateEnded) {
        [DecoratedAppSceneViewController refreshTrafficLightsForFocusChange];
    }

    CGPoint point = [sender translationInView:self.view];
    [sender setTranslation:CGPointZero inView:self.view];

    CGRect frame = self.view.frame;
    frame.size.width = MAX(50, frame.size.width + point.x);
    frame.size.height = MAX(50, frame.size.height + point.y);
    self.view.frame = frame;
    [self updateOriginalFrame];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    // FIXME: how to bring view to front when touching the passthrough view?
    [self.view.superview bringSubviewToFront:self.view];
    // This window is now focused: its lights show, the previously
    // frontmost window's hide.
    [DecoratedAppSceneViewController refreshTrafficLightsForFocusChange];
}

/// The floating button's wake from a guest touch, on the fixed name
/// every multitask guest posts (LC_GUEST_TOUCHED_NOTIFICATION in
/// TweakLoader's UIKit+GuestHooks.m). A touch on the app goes
/// straight to its own process, past this process's sendEvent and
/// hit testing, so this notification is the only way the host hears
/// it. The fixed name exists so the wake never depends on the
/// guest's home folder and the host's container UUID spelling the
/// same name — a silent disagreement there left zContainer's button
/// hidden for good in guests (2.0.0.44).
+ (uint32_t)registerGuestTouchWakeListener {
    static uint32_t status = UINT32_MAX;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        int token = 0;
        status = notify_register_dispatch(LC_GUEST_TOUCHED_NOTIFICATION, &token, dispatch_get_main_queue(), ^(int receivedToken) {
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCFloatingHomeButtonGuestTouch" object:nil];
        });
    });
    return status;
}

- (void)updateVerticalConstraints {
    [self.view layoutIfNeeded];
    [UIView animateWithDuration:0.3 animations:^{
        BOOL bottomWindowBar = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"];
        BOOL hideWindowBar = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskHideWindowBar"] ||
            (MultitaskDockManager.shared.isCollapsed && self.isMaximized);
        CGFloat navBarHeight = hideWindowBar ? 0 : 44;
        self.navigationBar.alpha = hideWindowBar ? 0 : 1;
        self.navigationBar.hidden = hideWindowBar;
        
        // Update safe area insets
        if(self.isMaximized) {
            self.appSceneVC.shouldSkipDebounceOnce = YES;
            __weak typeof(self) weakSelf = self;
            [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                [weakSelf updateMaximizedFrameWithSettings:settings];
            }];
        }
        
        [NSLayoutConstraint deactivateConstraints:self.activatedVerticalConstraints];
        if(bottomWindowBar) {
            self.activatedVerticalConstraints = @[
                [self.appSceneVC.view.topAnchor constraintEqualToAnchor:self.view.topAnchor],
                [self.appSceneVC.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-navBarHeight],
                [self.navigationBar.heightAnchor constraintEqualToConstant:navBarHeight]
            ];
        } else {
            self.activatedVerticalConstraints = @[
                [self.appSceneVC.view.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:navBarHeight],
                [self.appSceneVC.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
                [self.navigationBar.heightAnchor constraintEqualToConstant:navBarHeight]
            ];
        }
        [NSLayoutConstraint activateConstraints:self.activatedVerticalConstraints];

        [self.view layoutIfNeeded];
    }];
}

- (UIEdgeInsets)updateMaximizedSafeAreaWithSettings:(UIMutableApplicationSceneSettings *)settings {
    BOOL bottomWindowBar = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"];
    UIEdgeInsets safeAreaInsets = self.view.window.safeAreaInsets;
    if(self.navigationBar.hidden) {
        settings.peripheryInsets = safeAreaInsets;
        safeAreaInsets = UIEdgeInsetsZero;
    } else if(bottomWindowBar) {
        // allow the control bar to overlap the bottom safe area
        safeAreaInsets.bottom = 0;
        settings.peripheryInsets = safeAreaInsets;
        safeAreaInsets.top = safeAreaInsets.left = safeAreaInsets.right = 0;
    } else {
        settings.peripheryInsets = UIEdgeInsetsMake(0, safeAreaInsets.left, safeAreaInsets.bottom, safeAreaInsets.right);
        safeAreaInsets.bottom = safeAreaInsets.left = safeAreaInsets.right = 0;
    }
    
    // scale peripheryInsets to match the scale ratio
    settings.peripheryInsets = UIEdgeInsetsMake(settings.peripheryInsets.top/_scaleRatio, settings.peripheryInsets.left/_scaleRatio, settings.peripheryInsets.bottom/_scaleRatio, settings.peripheryInsets.right/_scaleRatio);
    if(UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad) {
        UIInterfaceOrientation currentOrientation = UIApp.statusBarOrientation;
        if(UIInterfaceOrientationIsLandscape(currentOrientation)) {
            safeAreaInsets.top = 0;
        }
        settings.safeAreaInsetsPortrait = LCUIEdgeInsetsRotateToOrientation(settings.peripheryInsets, currentOrientation);

    } else {
        settings.safeAreaInsetsPortrait = UIEdgeInsetsMake(settings.peripheryInsets.top, settings.peripheryInsets.left, settings.peripheryInsets.bottom, settings.peripheryInsets.right);
    }
    
    safeAreaInsets.bottom = 0;
    return safeAreaInsets;
}

- (void)updateMaximizedFrameWithSettings:(UIMutableApplicationSceneSettings *)settings {
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, [self updateMaximizedSafeAreaWithSettings:settings]);
    self.view.frame = maxFrame;
}

- (void)updateWindowedFrameWithSettings:(UIMutableApplicationSceneSettings *)settings {
    UIEdgeInsets safeAreaInsets = self.view.window.safeAreaInsets;
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, safeAreaInsets);
    settings.peripheryInsets = UIEdgeInsetsZero;
    settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
    
    CGRect newFrame = CGRectMake(self.originalFrame.origin.x * maxFrame.size.width, self.originalFrame.origin.y * maxFrame.size.height, self.originalFrame.size.width, self.originalFrame.size.height);
    CGPoint center = self.view.center;
    CGRect frame = CGRectZero;
    frame.size.width = MIN(newFrame.size.width, maxFrame.size.width);
    frame.size.height = MIN(newFrame.size.height, maxFrame.size.height);
    CGFloat oobOffset = MAX(30, frame.size.width - 30);
    frame.origin.x = MAX(maxFrame.origin.x - oobOffset, MIN(CGRectGetMaxX(maxFrame) - frame.size.width + oobOffset, center.x - frame.size.width / 2));
    frame.origin.y = MAX(maxFrame.origin.y, MIN(center.y - frame.size.height / 2, CGRectGetMaxY(maxFrame) - frame.size.height));
    [UIView animateWithDuration:0.3 animations:^{
        self.view.frame = frame;
    }];
}

- (void)updateOriginalFrame {
    if(_isMaximized) return;
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
    // save origin as normalized coordinates
    self.originalFrame = CGRectMake(self.view.frame.origin.x / maxFrame.size.width, self.view.frame.origin.y / maxFrame.size.height, self.view.frame.size.width, self.view.frame.size.height);
}

@end
