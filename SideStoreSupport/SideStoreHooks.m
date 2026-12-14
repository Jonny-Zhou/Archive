//
//  SideStoreHooks.m
//  LiveContainer
//
//  Created by s s on 2026/8/6.
//
#include "../LiveContainer/utils.h"
#include "../LiveContainer/LCSharedUtils.h"
#include "XPCServer.h"
#import <sys/sysctl.h>
#import <sys/utsname.h>
#import <objc/runtime.h>
@import UserNotifications;
@import UIKit;

@interface LCAuthorizedNotificationSettings : UNNotificationSettings
@end

@implementation LCAuthorizedNotificationSettings

- (UNAuthorizationStatus)authorizationStatus {
    return UNAuthorizationStatusAuthorized;
}

@end

@implementation UNUserNotificationCenter(SideStoreHooks)

- (void)lc_addNotificationRequest:(UNNotificationRequest*)request
            withCompletionHandler:(void (^)(NSError* error))completionHandler {
    LiveProcessSideStoreHandler* handler = [PrivClass(LiveProcessSideStoreHandler) shared];
    [handler.server addNotificationRequest:request];
    if (completionHandler) {
        completionHandler(nil);
    }
}

- (void)lc_removePendingNotificationRequestsWithIdentifiers:(NSArray<NSString*>*)identifiers {
    LiveProcessSideStoreHandler* handler = [PrivClass(LiveProcessSideStoreHandler) shared];
    [handler.server removePendingNotificationRequestsWithIdentifiers:identifiers];
}

- (void)lc_getNotificationSettingsWithCompletionHandler:(void (^)(UNNotificationSettings* settings))completionHandler {
    if (!completionHandler) {
        return;
    }

    UNNotificationSettings* settings = class_createInstance(LCAuthorizedNotificationSettings.class, 0);
    completionHandler(settings);
}

@end

@implementation NSBundle(SideStoreHooks)

+ (NSString*)hook_appbundleIdentifier {
    return @"com.kdt.livecontainer";
}

+ (NSString*)hook_storeAppBundleIdentifier {
    return @"com.kdt.livecontainer";
}

- (NSString*)hook_altstoreAppGroup {
    return LCSharedUtils.appGroupID;
}

+ (NSString*)hook_baseAltStoreAppGroupID {
    return @"group.com.SideStore.SideStore";
}

+ (NSBundle*)hook_activeBundle {
    if (!NSUserDefaults.isLiveProcess) return NSUserDefaults.lcMainBundle;
    
    static NSBundle* lcAppBundle = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        lcAppBundle = [NSBundle bundleWithURL: NSUserDefaults.lcMainBundle.bundleURL.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent];
    });
    return lcAppBundle;
}

@end

NSURL* SideStoreSource_hook_altStoreSourceURL(id self, SEL cmd) {
    static NSURL* sourceURL = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // Jonny's fork: the bundled SideStore's built-in source is
        // his own combined-build feed (Jonny-Zhou/LiveContainer,
        // release 1.0), so its update button installs his builds,
        // not vaeann's.
        sourceURL = [NSURL URLWithString:@"https://github.com/Jonny-Zhou/LiveContainer/releases/download/1.0/apps_ss_lc.json"];
    });
    return sourceURL;
}
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wundeclared-selector"
static __weak id SSLastMyAppsViewController = nil;
void (*SideStoreMyAppsViewController_orig_viewDidload)(UICollectionViewController* self, SEL cmd) = nil;
void SideStoreMyAppsViewController_hook_viewDidload(UICollectionViewController* self, SEL cmd) {
    if(!SideStoreMyAppsViewController_orig_viewDidload) return;
    SideStoreMyAppsViewController_orig_viewDidload(self, cmd);
    SSLastMyAppsViewController = self;
    
    UIImage *escapeImage = [UIImage systemImageNamed:@"escape"];
    UIBarButtonItem *escapeItem = [[UIBarButtonItem alloc] initWithImage:escapeImage
                                                                   style:UIBarButtonItemStylePlain
                                                                  target:self
                                                                  action:@selector(escapeButtonTapped:)];
        
    NSMutableArray* oldToolBarItems = [self.navigationItem.leftBarButtonItems mutableCopy];
    [oldToolBarItems addObject:escapeItem];
    self.navigationItem.leftBarButtonItems = oldToolBarItems;

    // The single-task handle (Ann 2026-12-05): this page
    // loading proves the takeover's UI is alive, so call
    // the LC-side keeper to raise the handle in its own
    // floating window (the Weizhu recipe). Soft-linked by
    // class name — the keeper lives in the main app, and
    // a missing class is a silent no-op.
    Class keeperClass = NSClassFromString(@"LCSingleTaskHandleKeeper");
    SEL keeperSelector = NSSelectorFromString(@"bootstrapSingleTaskHandle");
    IMP keeperImp = keeperClass ? [keeperClass methodForSelector:keeperSelector] : NULL;
    if (keeperImp) {
        ((void (*)(id, SEL))keeperImp)(keeperClass, keeperSelector);
    }
}

void SideStoreMyAppsViewController_hook_escapeButtonTapped(UICollectionViewController* self, SEL cmd, id target) {
    [LCSharedUtils launchToGuestAppWithClassicMode:0];
}





/// Both builds and the iOS build, as one plain
/// string: the text the settings page's version
/// label shows (styled below) and copies.
static NSString* SSCombinedVersionPlainString(void)
{
    NSString* LCVersion = [NSString stringWithFormat:@"%@-%@",
                         NSUserDefaults.lcMainBundle.infoDictionary[@"CFBundleShortVersionString"],
                         NSUserDefaults.lcMainBundle.infoDictionary[@"LCVersionInfo"]];
    NSString* SSVersion = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    // SideStore stamps its own LCVersionInfo-style provenance
    // (SSVersionInfo, e.g. "Release (LiveContainerSupport/xxxxxxx)")
    // into its Info.plist at build time; mirror the LC line's
    // format when it is there.
    NSString* SSVersionInfo = [NSBundle.mainBundle objectForInfoDictionaryKey:@"SSVersionInfo"];
    if (SSVersionInfo.length) {
        SSVersion = [NSString stringWithFormat:@"%@-%@", SSVersion, SSVersionInfo];
    }
    NSString* osVersion = UIDevice.currentDevice.systemVersion;
    size_t size = 32;
    char iosBuild[32];
    sysctlbyname("kern.osversion", iosBuild, &size, NULL, 0);
    struct utsname systemInfo;
    uname(&systemInfo);
    return [NSString stringWithFormat:@"LC %@\nSS %@\niOS %@ (%s), %s", LCVersion, SSVersion, osVersion, iosBuild, systemInfo.machine];
}

/// The combined version string in the settings
/// version label's own styles (Ann 2026-11-30):
/// upstream floated these versions over every page
/// in a passthrough window pinned above the tab
/// bar; she ordered the window out and the versions
/// merged into the one label at the bottom of the
/// settings page instead — one line per app, plus
/// the iOS line, all centred. The colours follow
/// the light/dark mode: the first cut used fixed
/// white (inherited from the purple-page design),
/// which vanished on the de-purpled light
/// background — the text was there, just invisible.
static NSAttributedString* SSCombinedVersionString(void)
{
    NSArray<NSString*>* lines = [SSCombinedVersionPlainString() componentsSeparatedByString:@"\n"];
    NSMutableParagraphStyle* paragraphStyle = [NSMutableParagraphStyle new];
    paragraphStyle.alignment = NSTextAlignmentCenter;
    paragraphStyle.lineSpacing = 4;
    NSMutableAttributedString* fullString = [NSMutableAttributedString new];
    for (NSUInteger i = 0; i < lines.count; i++) {
        NSString* piece = i == 0 ? lines[i] : [@"\n" stringByAppendingString:lines[i]];
        BOOL isOSLine = i + 1 == lines.count;
        [fullString appendAttributedString:[[NSAttributedString alloc] initWithString:piece
            attributes:@{
                NSFontAttributeName: [UIFont systemFontOfSize:isOSLine ? 12 : 14],
                NSForegroundColorAttributeName: isOSLine ? UIColor.secondaryLabelColor
                    : [UIColor.labelColor colorWithAlphaComponent:0.85],
                NSParagraphStyleAttributeName: paragraphStyle
            }]];
    }
    return fullString;
}

static UILabel* SSSettingsVersionLabel(id settingsController)
{
    if (![settingsController respondsToSelector:@selector(versionLabel)]) {
        return nil;
    }
    return [settingsController valueForKey:@"versionLabel"];
}

/// The settings storyboard sizes the table footer for a
/// one-line version label, so the third line of the combined
/// string is clipped (the text copies fine, it just isn't
/// visible). Grow the footer to the height its content asks
/// for, mirroring the same fix inside SideStore for its own
/// two-line string; this runs after it and grows it once more.
static void SSGrowSettingsFooterToFitVersionLabel(id settingsController)
{
    if (![settingsController isKindOfClass:UITableViewController.class]) {
        return;
    }
    UITableView* tableView = ((UITableViewController*)settingsController).tableView;
    UIView* footerView = tableView.tableFooterView;
    if (!footerView) {
        return;
    }
    // Lay out once at the current width so the multi-line label
    // settles on the width it will actually get.
    [footerView layoutIfNeeded];
    CGSize fittingSize = [footerView systemLayoutSizeFittingSize:CGSizeMake(CGRectGetWidth(footerView.bounds), 0)
        withHorizontalFittingPriority:UILayoutPriorityRequired
        verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if (fittingSize.height > CGRectGetHeight(footerView.frame) + 0.5) {
        CGRect frame = footerView.frame;
        frame.size.height = fittingSize.height;
        footerView.frame = frame;
        // Reassigning the footer makes the table pick up the new height.
        tableView.tableFooterView = footerView;
    }
}

void (*SideStoreSettingsViewController_orig_viewDidload)(id self, SEL cmd) = nil;
void SideStoreSettingsViewController_hook_viewDidload(id self, SEL cmd) {
    if (SideStoreSettingsViewController_orig_viewDidload) {
        SideStoreSettingsViewController_orig_viewDidload(self, cmd);
    }
    SSSettingsVersionLabel(self).attributedText = SSCombinedVersionString();
    SSGrowSettingsFooterToFitVersionLabel(self);
}

/// The label's tap-to-copy, re-pointed at the
/// combined text: the original copied only the
/// SideStore and iOS builds and restored the label
/// from its own (now unhooked) string builder, so
/// the feedback and the restore are mirrored here
/// with the merged text.
void SideStoreSettingsViewController_hook_copyVersionLabelTapped(id self, SEL cmd) {
    UIPasteboard.generalPasteboard.string = SSCombinedVersionPlainString();
    UILabel* versionLabel = SSSettingsVersionLabel(self);
    NSMutableParagraphStyle* paragraphStyle = [NSMutableParagraphStyle new];
    paragraphStyle.alignment = NSTextAlignmentCenter;
    NSMutableAttributedString* attributed = [[NSMutableAttributedString alloc]
        initWithString:@"Copied! "
        attributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:14],
            NSForegroundColorAttributeName: [UIColor.labelColor colorWithAlphaComponent:0.85],
            NSParagraphStyleAttributeName: paragraphStyle
        }];
    [attributed appendAttributedString:[[NSAttributedString alloc]
        initWithString:@"✓"
        attributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:14],
            NSForegroundColorAttributeName: UIColor.systemGreenColor
        }]];
    versionLabel.attributedText = attributed;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        versionLabel.attributedText = SSCombinedVersionString();
    });
}


/// MARK: - Apps tab: update marker placement + inline update capsule
///
/// SideStore's UI ships as a prebuilt framework (the LC build
/// downloads vaeann's SideStore nightly and embeds it as
/// SideStoreApp.framework), so there is no SideStore UI source
/// in this repo to edit. Everything below is a runtime patch
/// against the installed-app cards on the Apps tab:
///
/// 1. The inline update marker (red dot + "可更新到 x.y (n)")
///    that SideStore pins beside the app name is moved below
///    the name/version line (under the subtitle label).
/// 2. When an update is available, an extra "更新" capsule
///    appears immediately left of the expiry capsule. Tapping
///    it runs SideStore's own update flow in place: a hidden
///    AppViewController is built through MyApps' own showApp
///    segue preparation (which wires the StoreApp) and its
///    performAppAction: — the exact action the detail page's
///    update button fires, ending in AppManager.update — so
///    the download/sign/install pipeline, row progress, and
///    failure states are SideStore's own. The capsule hides
///    as soon as the update starts (the expiry capsule
///    already shows the row's percent); it only comes back
///    if the job ends with the update still available.
///
/// Every lookup is guarded and fails soft: if a future
/// SideStore binary renames a class or outlet, the patch
/// simply does nothing instead of crashing SideStore.

static Class SSClassByNames(NSArray<NSString*>* names)
{
    for (NSString* name in names) {
        Class cls = objc_lookUpClass(name.UTF8String);
        if (cls) {
            return cls;
        }
    }
    return Nil;
}

static Class SSInstalledAppCellClass(void)
{
    static Class cls = Nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cls = SSClassByNames(@[@"SideStore.InstalledAppCollectionViewCell",
                               @"InstalledAppCollectionViewCell",
                               @"_TtC9SideStore30InstalledAppCollectionViewCell"]);
    });
    return cls;
}

static Class SSAppBannerViewClass(void)
{
    static Class cls = Nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cls = SSClassByNames(@[@"SideStore.AppBannerView",
                               @"AppBannerView",
                               @"_TtC9SideStore13AppBannerView"]);
    });
    return cls;
}

static id SSKVCValue(id object, NSString* key)
{
    if (!object) {
        return nil;
    }
    @try {
        return [object valueForKey:key];
    } @catch (NSException* exception) {
        return nil;
    }
}

static UIView* SSCellBannerView(UICollectionViewCell* cell)
{
    UIView* banner = SSKVCValue(cell, @"bannerView");
    return [banner isKindOfClass:UIView.class] ? banner : nil;
}

static UIButton* SSBannerButton(UIView* banner)
{
    UIButton* button = SSKVCValue(banner, @"button");
    return [button isKindOfClass:UIButton.class] ? button : nil;
}

static UILabel* SSBannerLabel(UIView* banner, NSString* key)
{
    UILabel* label = SSKVCValue(banner, key);
    return [label isKindOfClass:UILabel.class] ? label : nil;
}

static UIStackView* SSBannerStackView(UIView* banner)
{
    UIStackView* stack = SSKVCValue(banner, @"stackView");
    return [stack isKindOfClass:UIStackView.class] ? stack : nil;
}

/// The update marker is a horizontal stack (red dot + label)
/// added directly to the cell in awakeFromNib. Find it by its
/// label text so a rename of the Swift property cannot break us.
static UIStackView* SSFindUpdateMarker(UIView* view, NSUInteger depth)
{
    if (depth > 3) {
        return nil;
    }
    if ([view isKindOfClass:UIStackView.class]) {
        for (UIView* subview in view.subviews) {
            if ([subview isKindOfClass:UILabel.class] &&
                [((UILabel*)subview).text hasPrefix:@"可更新到"]) {
                return (UIStackView*)view;
            }
        }
    }
    for (UIView* subview in view.subviews) {
        UIStackView* marker = SSFindUpdateMarker(subview, depth + 1);
        if (marker) {
            return marker;
        }
    }
    return nil;
}

static UILabel* SSUpdateMarkerLabel(UIStackView* marker)
{
    for (UIView* subview in marker.subviews) {
        if ([subview isKindOfClass:UILabel.class]) {
            return (UILabel*)subview;
        }
    }
    return nil;
}

static BOOL SSMarkerShowsUpdate(UIStackView* marker)
{
    if (!marker || marker.hidden) {
        return NO;
    }
    return [SSUpdateMarkerLabel(marker).text hasPrefix:@"可更新到"];
}

static UIView* SSUpdateMarkerDot(UIStackView* marker)
{
    for (UIView* subview in marker.arrangedSubviews) {
        if (![subview isKindOfClass:UILabel.class]) {
            return subview;
        }
    }
    for (UIView* subview in marker.subviews) {
        if (![subview isKindOfClass:UILabel.class]) {
            return subview;
        }
    }
    return nil;
}

static CGFloat SSLinearComponent(CGFloat component)
{
    return component <= 0.03928 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4);
}

static BOOL SSColorComponents(UIColor* color, CGFloat* red, CGFloat* green, CGFloat* blue, CGFloat* alpha)
{
    if (!color) {
        return NO;
    }
    if ([color getRed:red green:green blue:blue alpha:alpha]) {
        return YES;
    }
    CGFloat white = 0;
    if ([color getWhite:&white alpha:alpha]) {
        *red = *green = *blue = white;
        return YES;
    }
    return NO;
}

static CGFloat SSRelativeLuminance(UIColor* color)
{
    CGFloat red = 0, green = 0, blue = 0, alpha = 0;
    if (!SSColorComponents(color, &red, &green, &blue, &alpha)) {
        return 1.0;
    }
    return 0.2126 * SSLinearComponent(red) + 0.7152 * SSLinearComponent(green) + 0.0722 * SSLinearComponent(blue);
}

static CGFloat SSContrastRatio(UIColor* foreground, UIColor* background)
{
    CGFloat fgLuminance = SSRelativeLuminance(foreground);
    CGFloat bgLuminance = SSRelativeLuminance(background);
    CGFloat lighter = MAX(fgLuminance, bgLuminance);
    CGFloat darker = MIN(fgLuminance, bgLuminance);
    return (lighter + 0.05) / (darker + 0.05);
}

/// The card tint behind the marker: first non-clear
/// background color walking up from the marker, composited
/// over the page base (white in light mode, black in dark)
/// so translucent tints measure as they actually render.
static UIColor* SSCardBackgroundColor(UIView* view)
{
    BOOL dark = view.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    CGFloat base = dark ? 0.0 : 1.0;
    for (UIView* current = view; current; current = current.superview) {
        CGFloat red = 0, green = 0, blue = 0, alpha = 0;
        if (SSColorComponents(current.backgroundColor, &red, &green, &blue, &alpha) && alpha > 0.02) {
            return [UIColor colorWithRed:red * alpha + base * (1.0 - alpha)
                                   green:green * alpha + base * (1.0 - alpha)
                                    blue:blue * alpha + base * (1.0 - alpha)
                                   alpha:1.0];
        }
    }
    return [UIColor colorWithWhite:base alpha:1.0];
}

/// Hint color: deep green #0B6E35 at full opacity. The
/// card's own version text is the tint at reduced opacity,
/// so the hint must win on contrast: measured against the
/// raw card tints, #0B6E35 reaches only ~3.4-3.8:1, so
/// when it falls short of 4.5:1 the green itself is
/// darkened (light cards) or lightened (dark cards) in
/// small steps until it passes. Keeping the green hue
/// matters more than the exact shade, and the loop
/// guarantees >= 4.5:1 on any tint, greenish included.
static UIColor* SSReadableHintColor(UIColor* background)
{
    CGFloat red = 11.0 / 255.0, greenComponent = 110.0 / 255.0, blue = 53.0 / 255.0;
    UIColor* candidate = [UIColor colorWithRed:red green:greenComponent blue:blue alpha:1.0];
    if (SSContrastRatio(candidate, background) >= 4.5) {
        return candidate;
    }
    BOOL darken = SSRelativeLuminance(background) > SSRelativeLuminance(candidate);
    for (int step = 0; step < 80 && SSContrastRatio(candidate, background) < 4.5; step++) {
        if (darken) {
            red *= 0.9;
            greenComponent *= 0.9;
            blue *= 0.9;
        } else {
            red += (1.0 - red) * 0.12;
            greenComponent += (1.0 - greenComponent) * 0.12;
            blue += (1.0 - blue) * 0.12;
        }
        candidate = [UIColor colorWithRed:red green:greenComponent blue:blue alpha:1.0];
    }
    return candidate;
}

/// The hint text ("可更新到 x.y (n)") must always show in
/// full: single line, shrink-to-fit as a safety net, and
/// layout priorities that make the stack give the label
/// every point up to the trailing bound instead of
/// truncating it. Full-opacity semibold in a color
/// contrast-checked against the card tint (see
/// SSReadableHintColor); the dot keeps its native red.
static void SSStyleUpdateMarker(UIStackView* marker)
{
    UILabel* label = SSUpdateMarkerLabel(marker);
    if (!label) {
        return;
    }
    label.numberOfLines = 1;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.75;
    label.textColor = SSReadableHintColor(SSCardBackgroundColor(marker));
    CGFloat pointSize = label.font ? label.font.pointSize : 13;
    label.font = [UIFont systemFontOfSize:pointSize weight:UIFontWeightSemibold];
    [label setContentHuggingPriority:249 forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentCompressionResistancePriority:999 forAxis:UILayoutConstraintAxisHorizontal];
    UIView* dot = SSUpdateMarkerDot(marker);
    if (dot) {
        [dot setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
        [dot setContentCompressionResistancePriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
    }
}

static BOOL SSIsPercentTitle(NSString* title)
{
    if (![title hasSuffix:@"%"] || title.length < 2) {
        return NO;
    }
    NSString* numberPart = [title substringToIndex:title.length - 1];
    return [numberPart rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound;
}

/// Row progress (install/update/refresh) paints the expiry
/// capsule with a percent and the label above it with a stage
/// word. Either one means a job is running on this row.
static BOOL SSRowProgressActive(UIView* banner)
{
    UIButton* button = SSBannerButton(banner);
    if (SSIsPercentTitle([button titleForState:UIControlStateNormal])) {
        return YES;
    }
    NSString* stageText = SSBannerLabel(banner, @"buttonLabel").text;
    static NSSet<NSString*>* stageTexts = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        stageTexts = [NSSet setWithArray:@[@"准备中", @"正在下载", @"正在解包", @"正在签名",
                                           @"准备安装", @"正在安装", @"已暂停"]];
    });
    return stageText && [stageTexts containsObject:stageText];
}

static const void* kSSUpdateCapsuleKey = &kSSUpdateCapsuleKey;
static const void* kSSMarkerMovedKey = &kSSMarkerMovedKey;
static const void* kSSMarkerTrailingKey = &kSSMarkerTrailingKey;
static const void* kSSLayoutGuardKey = &kSSLayoutGuardKey;

/// Defined with SSUpdateSession below.
static BOOL SSUpdateSessionActiveForCell(UICollectionViewCell* cell);

static UIButton* SSUpdateCapsule(UICollectionViewCell* cell, BOOL create)
{
    UIButton* capsule = objc_getAssociatedObject(cell, kSSUpdateCapsuleKey);
    if (capsule || !create) {
        return capsule;
    }
    UIView* banner = SSCellBannerView(cell);
    UIStackView* stack = SSBannerStackView(banner);
    UIButton* expiryButton = SSBannerButton(banner);
    if (!banner || !stack || !expiryButton) {
        return nil;
    }

    Class pillClass = SSClassByNames(@[@"SideStore.PillButton", @"PillButton",
                                       @"_TtC9SideStore10PillButton"]);
    if (pillClass && [pillClass isSubclassOfClass:UIButton.class]) {
        capsule = [[pillClass alloc] initWithFrame:CGRectZero];
    } else {
        capsule = [UIButton buttonWithType:UIButtonTypeSystem];
        capsule.titleLabel.font = [UIFont boldSystemFontOfSize:14];
        [capsule setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        capsule.backgroundColor = cell.tintColor ?: UIColor.systemBlueColor;
        capsule.layer.cornerRadius = 15.5;
        capsule.layer.masksToBounds = YES;
        UIButtonConfiguration* config = [UIButtonConfiguration plainButtonConfiguration];
        config.contentInsets = NSDirectionalEdgeInsetsMake(0, 12, 0, 12);
        capsule.configuration = config;
    }
    capsule.translatesAutoresizingMaskIntoConstraints = NO;
    [capsule setTitle:@"更新" forState:UIControlStateNormal];
    capsule.tintColor = cell.tintColor;
    capsule.accessibilityLabel = @"更新";
    [capsule addTarget:cell action:@selector(ss_updateCapsuleTapped:)
      forControlEvents:UIControlEventPrimaryActionTriggered];
    [capsule.heightAnchor constraintEqualToConstant:31].active = YES;
    [capsule.widthAnchor constraintGreaterThanOrEqualToConstant:56].active = YES;

    NSUInteger buttonIndex = [stack.arrangedSubviews indexOfObject:expiryButton];
    if (buttonIndex == NSNotFound) {
        [stack addArrangedSubview:capsule];
    } else {
        [stack insertArrangedSubview:capsule atIndex:buttonIndex];
    }
    if ([stack respondsToSelector:@selector(setCustomSpacing:afterView:)]) {
        [stack setCustomSpacing:8 afterView:capsule];
    }
    objc_setAssociatedObject(cell, kSSUpdateCapsuleKey, capsule, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return capsule;
}

static void SSUpdateMarkerTrailing(UICollectionViewCell* cell, UIStackView* marker, UIView* targetView)
{
    NSLayoutConstraint* trailing = objc_getAssociatedObject(cell, kSSMarkerTrailingKey);
    if (trailing && trailing.secondItem == targetView) {
        return;
    }
    trailing.active = NO;
    NSLayoutConstraint* newTrailing =
        [marker.trailingAnchor constraintLessThanOrEqualToAnchor:targetView.leadingAnchor constant:-6];
    newTrailing.active = YES;
    objc_setAssociatedObject(cell, kSSMarkerTrailingKey, newTrailing, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void SSLayoutInstalledAppCell(UICollectionViewCell* cell)
{
    UIView* banner = SSCellBannerView(cell);
    if (!banner) {
        return;
    }
    // Changing capsule visibility relayouts the stack, which
    // re-enters here through the layout hooks; the guard
    // keeps one pass from recursing into itself.
    if (objc_getAssociatedObject(cell, kSSLayoutGuardKey)) {
        return;
    }
    objc_setAssociatedObject(cell, kSSLayoutGuardKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UIStackView* marker = SSFindUpdateMarker(cell, 0);
    BOOL hasUpdate = SSMarkerShowsUpdate(marker);

    // The capsule is purely an update button: it shows only
    // while an update is available and no job is running on
    // the row. Once an update starts it disappears (the
    // expiry capsule already carries the progress percent),
    // and it returns only if the job ends with the update
    // still available.
    UIButton* capsule = SSUpdateCapsule(cell, hasUpdate);
    BOOL showCapsule = hasUpdate && !SSRowProgressActive(banner) &&
                       !SSUpdateSessionActiveForCell(cell);
    if (capsule) {
        capsule.hidden = !showCapsule;
        if (showCapsule) {
            [capsule setTitle:@"更新" forState:UIControlStateNormal];
            capsule.enabled = YES;
            capsule.alpha = 1.0;
            capsule.tintColor = cell.tintColor;
        }
    }

    if (marker) {
        UILabel* subtitleLabel = SSBannerLabel(banner, @"subtitleLabel");
        UILabel* titleLabel = SSBannerLabel(banner, @"titleLabel");
        UIView* anchorLabel = subtitleLabel ?: titleLabel;
        if (anchorLabel && !objc_getAssociatedObject(cell, kSSMarkerMovedKey)) {
            // Drop SideStore's beside-the-name placement, then
            // pin the marker under the name/version line.
            // Width constraints living on the marker or its
            // label (nib-era caps) must go too, or the hint
            // text truncates no matter how much room the row
            // has.
            UILabel* markerLabel = SSUpdateMarkerLabel(marker);
            NSMutableArray<UIView*>* owners = [NSMutableArray arrayWithArray:
                @[cell, cell.contentView, banner, marker.superview ?: cell, marker]];
            if (markerLabel) {
                [owners addObject:markerLabel];
            }
            NSMutableArray<NSLayoutConstraint*>* stale = [NSMutableArray array];
            for (UIView* owner in owners) {
                for (NSLayoutConstraint* constraint in owner.constraints) {
                    BOOL involvesMarker = (constraint.firstItem == marker ||
                                           constraint.secondItem == marker);
                    BOOL labelWidth = (constraint.firstItem == markerLabel &&
                                       constraint.firstAttribute == NSLayoutAttributeWidth);
                    if (involvesMarker || labelWidth) {
                        [stale addObject:constraint];
                    }
                }
            }
            [NSLayoutConstraint deactivateConstraints:stale];
            // Shift the stack left by dot + spacing so the
            // hint text starts flush with the version text
            // above it; the dot sits in the icon/text gap.
            UIView* dot = SSUpdateMarkerDot(marker);
            CGFloat dotWidth = 8;
            if (dot) {
                CGFloat width = dot.intrinsicContentSize.width;
                if (width <= 0 || width == UIViewNoIntrinsicMetric) {
                    width = CGRectGetWidth(dot.frame);
                }
                if (width > 0) {
                    dotWidth = width;
                }
            }
            [marker.leadingAnchor constraintEqualToAnchor:anchorLabel.leadingAnchor
                                                 constant:-(dotWidth + marker.spacing)].active = YES;
            [marker.topAnchor constraintEqualToAnchor:anchorLabel.bottomAnchor constant:2].active = YES;
            objc_setAssociatedObject(cell, kSSMarkerMovedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (objc_getAssociatedObject(cell, kSSMarkerMovedKey)) {
            SSStyleUpdateMarker(marker);
            UIView* target = (showCapsule && capsule) ? (UIView*)capsule : (UIView*)SSBannerButton(banner);
            if (target) {
                SSUpdateMarkerTrailing(cell, marker, target);
            }
        }
    }

    objc_setAssociatedObject(cell, kSSLayoutGuardKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

@interface SSUpdateSession : NSObject
@property (nonatomic, weak) UICollectionViewCell* cell;
@property (nonatomic, strong) UIViewController* appViewController;
@property (nonatomic, strong) NSTimer* timer;
@property (nonatomic) NSUInteger ticks;
@property (nonatomic) NSUInteger inactiveTicks;
@end

static NSMutableArray<SSUpdateSession*>* SSActiveUpdateSessions(void)
{
    static NSMutableArray<SSUpdateSession*>* sessions = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sessions = [NSMutableArray array];
    });
    return sessions;
}

static BOOL SSUpdateSessionActiveForCell(UICollectionViewCell* cell)
{
    for (SSUpdateSession* session in SSActiveUpdateSessions()) {
        if (session.cell == cell) {
            return YES;
        }
    }
    return NO;
}

@implementation SSUpdateSession

- (void)finish
{
    [self.timer invalidate];
    self.timer = nil;
    UIViewController* appViewController = self.appViewController;
    [appViewController willMoveToParentViewController:nil];
    [appViewController.view removeFromSuperview];
    [appViewController removeFromParentViewController];
    self.appViewController = nil;
    [SSActiveUpdateSessions() removeObject:self];
    if (self.cell) {
        SSLayoutInstalledAppCell(self.cell);
    }
}

- (void)tick
{
    self.ticks++;
    UICollectionViewCell* cell = self.cell;
    if (!cell || !self.appViewController.parentViewController) {
        [self finish];
        return;
    }
    UIView* banner = SSCellBannerView(cell);
    if (SSRowProgressActive(banner)) {
        self.inactiveTicks = 0;
    } else {
        self.inactiveTicks++;
    }
    // Give the pipeline a few seconds to book its progress,
    // then retire once the row is idle again (finished or
    // failed — the row itself carries the failure state).
    if ((self.ticks > 3 && self.inactiveTicks >= 2) || self.ticks > 900) {
        [self finish];
    }
}

@end

static UIViewController* SSFindMyAppsViewController(UICollectionViewCell* cell)
{
    Class myAppsClass = NSClassFromString(@"MyAppsViewController");
    UIResponder* responder = cell.nextResponder;
    while (responder) {
        if (myAppsClass && [responder isKindOfClass:myAppsClass]) {
            return (UIViewController*)responder;
        }
        responder = responder.nextResponder;
    }
    if ([SSLastMyAppsViewController isKindOfClass:UIViewController.class]) {
        return SSLastMyAppsViewController;
    }
    return nil;
}

static void SSStartUpdate(UICollectionViewCell* cell)
{
    UIView* banner = SSCellBannerView(cell);
    UIStackView* marker = SSFindUpdateMarker(cell, 0);
    if (!banner || !SSMarkerShowsUpdate(marker) || SSRowProgressActive(banner)) {
        return;
    }
    for (SSUpdateSession* session in SSActiveUpdateSessions()) {
        if (session.cell == cell) {
            return;
        }
    }
    UIViewController* myApps = SSFindMyAppsViewController(cell);
    if (!myApps) {
        return;
    }

    UIViewController* appViewController = nil;
    @try {
        NSBundle* bundle = [NSBundle bundleForClass:myApps.class];
        UIStoryboard* storyboard = [UIStoryboard storyboardWithName:@"Main" bundle:bundle];
        appViewController = [storyboard instantiateViewControllerWithIdentifier:@"appViewController"];
    } @catch (NSException* exception) {
        appViewController = nil;
    }
    SEL performAction = NSSelectorFromString(@"performAppAction:");
    if (!appViewController ||
        ![NSStringFromClass(appViewController.class) containsString:@"AppViewController"] ||
        ![appViewController respondsToSelector:performAction]) {
        return;
    }

    // Let MyApps' own segue preparation wire the StoreApp
    // (it resolves the installed app from the sender cell),
    // exactly as tapping the card would.
    @try {
        UIStoryboardSegue* segue = [[UIStoryboardSegue alloc] initWithIdentifier:@"showApp"
                                                                            source:myApps
                                                                       destination:appViewController];
        [myApps prepareForSegue:segue sender:cell];
    } @catch (NSException* exception) {
        return;
    }

    // Host the detail controller invisibly so the update
    // pipeline gets a presenting controller inside the window
    // hierarchy (sign-in sheets, permission alerts) while the
    // user stays on the Apps tab watching the row progress.
    [myApps addChildViewController:appViewController];
    appViewController.view.frame = myApps.view.bounds;
    appViewController.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    appViewController.view.alpha = 0.0;
    appViewController.view.userInteractionEnabled = NO;
    [myApps.view addSubview:appViewController.view];
    [appViewController didMoveToParentViewController:myApps];
    [appViewController loadViewIfNeeded];

    SSUpdateSession* session = [SSUpdateSession new];
    session.cell = cell;
    session.appViewController = appViewController;
    [SSActiveUpdateSessions() addObject:session];
    session.timer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                       target:session
                                                     selector:@selector(tick)
                                                     userInfo:nil
                                                      repeats:YES];

    UIButton* capsule = SSUpdateCapsule(cell, NO);
    // Hide the capsule the moment the update starts; the
    // expiry capsule already carries the row progress. It
    // reappears only if the job ends with the update still
    // available (session finish re-runs the cell layout).
    capsule.hidden = YES;
    UIButton* sender = SSBannerButton(banner) ?: capsule;
    IMP performImp = [appViewController methodForSelector:performAction];
    if (performImp) {
        ((void (*)(id, SEL, id))performImp)(appViewController, performAction, sender);
    }
    SSLayoutInstalledAppCell(cell);
}

void SSUpdateCapsuleTapped(id self, SEL cmd, id sender)
{
    if ([self isKindOfClass:UICollectionViewCell.class]) {
        SSStartUpdate((UICollectionViewCell*)self);
    }
}

void (*SSInstalledAppCell_orig_layoutSubviews)(id self, SEL cmd) = nil;
void SSInstalledAppCell_hook_layoutSubviews(id self, SEL cmd)
{
    if (SSInstalledAppCell_orig_layoutSubviews) {
        SSInstalledAppCell_orig_layoutSubviews(self, cmd);
    }
    @try {
        SSLayoutInstalledAppCell((UICollectionViewCell*)self);
    } @catch (NSException* exception) {
    }
}

void (*SSInstalledAppCell_orig_prepareForReuse)(id self, SEL cmd) = nil;
void SSInstalledAppCell_hook_prepareForReuse(id self, SEL cmd)
{
    if (SSInstalledAppCell_orig_prepareForReuse) {
        SSInstalledAppCell_orig_prepareForReuse(self, cmd);
    }
    UIButton* capsule = SSUpdateCapsule((UICollectionViewCell*)self, NO);
    capsule.hidden = YES;
    [capsule setTitle:@"更新" forState:UIControlStateNormal];
    capsule.enabled = YES;
    capsule.alpha = 1.0;
}

void (*SSAppBannerView_orig_layoutSubviews)(id self, SEL cmd) = nil;
void SSAppBannerView_hook_layoutSubviews(id self, SEL cmd)
{
    if (SSAppBannerView_orig_layoutSubviews) {
        SSAppBannerView_orig_layoutSubviews(self, cmd);
    }
    @try {
        Class cellClass = SSInstalledAppCellClass();
        UIView* view = (UIView*)self;
        while (view) {
            if (cellClass && [view isKindOfClass:cellClass]) {
                SSLayoutInstalledAppCell((UICollectionViewCell*)view);
                break;
            }
            view = view.superview;
        }
    } @catch (NSException* exception) {
    }
}

static void SSInstallAppsTabUpdateHooks(void)
{
    Class cellClass = SSInstalledAppCellClass();
    if (cellClass) {
        Method layoutMethod = class_getInstanceMethod(cellClass, @selector(layoutSubviews));
        if (layoutMethod) {
            SSInstalledAppCell_orig_layoutSubviews =
                (void (*)(id, SEL))method_getImplementation(layoutMethod);
            method_setImplementation(layoutMethod, (IMP)SSInstalledAppCell_hook_layoutSubviews);
        }
        Method reuseMethod = class_getInstanceMethod(cellClass, @selector(prepareForReuse));
        if (reuseMethod) {
            SSInstalledAppCell_orig_prepareForReuse =
                (void (*)(id, SEL))method_getImplementation(reuseMethod);
            method_setImplementation(reuseMethod, (IMP)SSInstalledAppCell_hook_prepareForReuse);
        }
        class_addMethod(cellClass, @selector(ss_updateCapsuleTapped:),
                        (IMP)SSUpdateCapsuleTapped, "v@:@");
    }
    Class bannerClass = SSAppBannerViewClass();
    if (bannerClass) {
        Method bannerLayoutMethod = class_getInstanceMethod(bannerClass, @selector(layoutSubviews));
        if (bannerLayoutMethod) {
            SSAppBannerView_orig_layoutSubviews =
                (void (*)(id, SEL))method_getImplementation(bannerLayoutMethod);
            method_setImplementation(bannerLayoutMethod, (IMP)SSAppBannerView_hook_layoutSubviews);
        }
    }
}

void installSideStoreHooks(void) {

    swizzleClassMethod(NSBundle.class, @selector(appbundleIdentifier), @selector(hook_appbundleIdentifier));
    swizzleClassMethod(NSBundle.class, @selector(storeAppBundleIdentifier), @selector(hook_storeAppBundleIdentifier));
    swizzle(NSBundle.class, @selector(altstoreAppGroup), @selector(hook_altstoreAppGroup));
    swizzleClassMethod(NSBundle.class, @selector(activeBundle), @selector(hook_activeBundle));
    swizzleClassMethod(NSBundle.class, @selector(baseAltStoreAppGroupID), @selector(hook_baseAltStoreAppGroupID));
    
    // replace altStoreSourceURL
    Method altStoreSourceURLMethod = class_getClassMethod(PrivClass(Source), @selector(altStoreSourceURL));
    method_setImplementation(altStoreSourceURLMethod, (IMP)SideStoreSource_hook_altStoreSourceURL);
    
    if (!NSUserDefaults.isLiveProcess) {
        // add escape button
        Method viewDidLoadMethod = class_getInstanceMethod(PrivClass(MyAppsViewController), @selector(viewDidLoad));
        SideStoreMyAppsViewController_orig_viewDidload = (void (*)(UICollectionViewController *, SEL))method_getImplementation(viewDidLoadMethod);
        method_setImplementation(viewDidLoadMethod, (IMP)SideStoreMyAppsViewController_hook_viewDidload);
        class_addMethod(PrivClass(MyAppsViewController), @selector(escapeButtonTapped:), (IMP)SideStoreMyAppsViewController_hook_escapeButtonTapped, "v@:@");

        // Apps tab: update marker below the name/version line
        // plus an inline 更新 capsule (see SSInstallAppsTabUpdateHooks).
        SSInstallAppsTabUpdateHooks();
        
        // name both builds in the settings page's own
        // version label, at the bottom of that page —
        // no floating version window (Ann 2026-11-30).
        // The SwiftUI settings page builds its own footer
        // and cannot be reached by the label hooks below,
        // so the same combined string is also seeded into
        // the guest's defaults for it to show verbatim
        // (Ann 2026-12-01: the new page's footer showed
        // only the SideStore and iOS lines).
        [NSUserDefaults.standardUserDefaults setObject:SSCombinedVersionPlainString()
                                                forKey:@"vaeann.combinedVersionString"];
        Class settingsClass = objc_lookUpClass("SideStore.SettingsViewController");
        if (!settingsClass) {
            settingsClass = objc_lookUpClass("SettingsViewController");
        }
        Method settingsViewDidLoadMethod = settingsClass
            ? class_getInstanceMethod(settingsClass, @selector(viewDidLoad)) : nil;
        if (settingsViewDidLoadMethod) {
            SideStoreSettingsViewController_orig_viewDidload = (void (*)(id, SEL))method_getImplementation(settingsViewDidLoadMethod);
            method_setImplementation(settingsViewDidLoadMethod, (IMP)SideStoreSettingsViewController_hook_viewDidload);
        }
        Method copyVersionMethod = settingsClass
            ? class_getInstanceMethod(settingsClass, @selector(copyVersionLabelTapped)) : nil;
        if (copyVersionMethod) {
            method_setImplementation(copyVersionMethod, (IMP)SideStoreSettingsViewController_hook_copyVersionLabelTapped);
        }

        
    }
    

}
#pragma clang diagnostic pop

void ensureSideStoreHooksInstalled(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        installSideStoreHooks();
    });
}

void installSideStoreNotificationHooks(void) {
    swizzle(UNUserNotificationCenter.class,
            @selector(addNotificationRequest:withCompletionHandler:),
            @selector(lc_addNotificationRequest:withCompletionHandler:));
    swizzle(UNUserNotificationCenter.class,
            @selector(removePendingNotificationRequestsWithIdentifiers:),
            @selector(lc_removePendingNotificationRequestsWithIdentifiers:));
    swizzle(UNUserNotificationCenter.class,
            @selector(getNotificationSettingsWithCompletionHandler:),
            @selector(lc_getNotificationSettingsWithCompletionHandler:));
}
