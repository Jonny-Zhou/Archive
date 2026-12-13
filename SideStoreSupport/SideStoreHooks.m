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
@import CoreData;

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
static void SSSetupAppsTabUpdateCards(UIViewController* myApps);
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

    // Classic-style update cards at the top of the page.
    SSSetupAppsTabUpdateCards(self);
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


/// MARK: - Apps tab: Classic-style update cards at the top
///
/// SideStore's UI ships as a prebuilt framework (the LC build
/// downloads vaeann's SideStore nightly and embeds it as
/// SideStoreApp.framework), so there is no SideStore UI source
/// in this repo to edit. Everything below is a runtime patch
/// against the Apps tab, mirroring AltStore Classic's update
/// presentation:
///
/// 1. When installed apps have updates, one update card per
///    app appears at the very top of the page (icon, name,
///    "Version x", an 更新 capsule, and the update's What's
///    New text below). The cards live in a container view
///    pinned above the collection view's content through a
///    matching top content inset — no data-source or
///    supplementary-view hooks, so the composite data
///    source's section mapping is never disturbed. When no
///    update is available the container collapses and the
///    page is stock.
/// 2. Tapping 更新 runs SideStore's own update flow: a
///    hidden AppViewController is wired to the app's
///    StoreApp and its performAppAction: fired — the exact
///    action the detail page's update button uses, ending
///    in AppManager.update — so the download/sign/install
///    pipeline, row progress, and failure states are
///    SideStore's own. While the job runs, the card's
///    capsule becomes a progress bar (fill tracks the row's
///    percent; spinner while indeterminate). The Active
///    row keeps its native progress display untouched.
/// 3. When the update finishes the card disappears (the
///    app no longer hasUpdate); on failure the card stays
///    with its 更新 capsule for retry, and the row carries
///    SideStore's native failure mark.
/// 4. The fork's inline row marker (red dot + "可更新到")
///    is suppressed so Active rows return to their stock
///    appearance — the top cards are the one place updates
///    are offered, as in Classic. The marker is the cell's
///    updateMarkerView/updateMarkerLabel ivars (there is
///    no ObjC setter to hook — Swift configures them
///    directly), so suppression hides the ivar view from
///    the cell's layout pass and a periodic sweep.
///
/// Update data comes from Core Data (InstalledApp.hasUpdate
/// + storeApp.latestVersion); the managed object context is
/// found by scanning the page's object graph for a fetched
/// results controller. Anything Core Data misses is filled
/// in from what the visible rows themselves report (the
/// marker label's version, the row's icon/tint), minus the
/// What's New text.
///
/// Every lookup is guarded and fails soft: if a future
/// SideStore binary renames a class or ivar, the patch
/// simply does nothing instead of crashing SideStore.
///
/// MARK: Card patch safety (kill switch, logging, auto-disable)
///
/// #98 crashed SideStore on open (black screen). #97's
/// card code was inert on device (its hooks targeted a
/// nonexistent selector and the wrong object), so #98
/// was the first build where the container, BFS context
/// scan, and tick paths actually ran — and one of them
/// takes SideStore down during first view setup. #99
/// therefore ships the card feature OFF by default
/// (minimal safe mode: only the inline-marker
/// suppression runs, through the simple ivar-hide path)
/// so SideStore definitely opens; the card returns in
/// #100 once the path is proven on device. Setting
/// LCSSCardPatchEnabled in defaults opts in early.
/// Independently, two caught exceptions anywhere in the
/// patch disable it for the rest of the session (hooks
/// become pass-through, timer stops, container and
/// inset are rolled back). Diagnostics land in
/// Documents/LCSSCard/log.txt inside the LC container.
static BOOL SSCardFeatureEnabled(void)
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LCSSCardPatchEnabled"];
}

static void SSCardLog(NSString* format, ...)
{
    @try {
        va_list args;
        va_start(args, format);
        NSString* message = [[NSString alloc] initWithFormat:format arguments:args];
        va_end(args);
        NSString* docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        if (!docs) {
            return;
        }
        NSString* dir = [docs stringByAppendingPathComponent:@"LCSSCard"];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        NSString* path = [dir stringByAppendingPathComponent:@"log.txt"];
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
            [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
        }
        NSFileHandle* handle = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!handle) {
            return;
        }
        unsigned long long size = [handle seekToEndOfFile];
        if (size > 256 * 1024) {
            [handle truncateFileAtOffset:0];
            [handle seekToEndOfFile];
        }
        NSString* line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], message];
        [handle writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [handle closeFile];
    } @catch (NSException* exception) {
    }
}

static BOOL SSPatchSessionDisabled = NO;
static NSInteger SSPatchExceptionCount = 0;
static void SSApplySessionDisable(void);

static void SSNotePatchException(NSException* exception, const char* where)
{
    SSCardLog(@"exception at %s: %@ (%@)", where, exception.name, exception.reason);
    if (++SSPatchExceptionCount >= 2 && !SSPatchSessionDisabled) {
        SSPatchSessionDisabled = YES;
        SSCardLog(@"patch auto-disabled for this session after %ld exceptions",
                  (long)SSPatchExceptionCount);
        SSApplySessionDisable();
    }
}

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

static Class SSPillButtonClass(void)
{
    static Class cls = Nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cls = SSClassByNames(@[@"SideStore.PillButton", @"PillButton",
                               @"_TtC9SideStore10PillButton"]);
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

/// Swift stored properties on NSObject subclasses live in
/// ObjC ivars but are not always KVC-visible; read them
/// through the runtime directly. Lazy vars get a
/// $__lazy_storage_$_ prefixed ivar, so try that too.
static id SSGetIvarObject(id object, NSString* name)
{
    if (!object) {
        return nil;
    }
    Class cls = [object class];
    while (cls) {
        for (NSString* candidate in @[name, [@"$__lazy_storage_$_" stringByAppendingString:name]]) {
            Ivar ivar = class_getInstanceVariable(cls, candidate.UTF8String);
            if (ivar) {
                const char* type = ivar_getTypeEncoding(ivar);
                if (type && type[0] == '@') {
                    return object_getIvar(object, ivar);
                }
            }
        }
        cls = class_getSuperclass(cls);
    }
    return nil;
}

static id SSGetPropertyObject(id object, NSString* name)
{
    id value = SSKVCValue(object, name);
    return value ?: SSGetIvarObject(object, name);
}

static BOOL SSSetIvarObject(id object, NSString* name, id value)
{
    if (!object) {
        return NO;
    }
    // KVC first: its direct-ivar fallback sets Swift stored
    // properties with correct retain semantics.
    @try {
        [object setValue:value forKey:name];
        if (SSKVCValue(object, name) == value) {
            return YES;
        }
    } @catch (NSException* exception) {
    }
    Class cls = [object class];
    while (cls) {
        Ivar ivar = class_getInstanceVariable(cls, name.UTF8String);
        if (ivar) {
            const char* type = ivar_getTypeEncoding(ivar);
            if (type && type[0] == '@') {
                object_setIvar(object, ivar, value);
                return object_getIvar(object, ivar) == value;
            }
        }
        cls = class_getSuperclass(cls);
    }
    return NO;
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

static BOOL SSIsPercentTitle(NSString* title)
{
    if (![title hasSuffix:@"%"] || title.length < 2) {
        return NO;
    }
    NSString* numberPart = [title substringToIndex:title.length - 1];
    return [numberPart rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound;
}

/// Row progress (install/update/refresh) paints the expiry
/// capsule with a percent and the label above it with a
/// stage word. Either one means a job is running.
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

/// 0...1 from the row's percent title, or -1 when the row
/// shows no percent (idle, or a stage without a number).
static CGFloat SSRowProgressFraction(UIView* banner)
{
    NSString* title = [SSBannerButton(banner) titleForState:UIControlStateNormal];
    if (!SSIsPercentTitle(title)) {
        return -1;
    }
    return MIN(MAX(title.doubleValue / 100.0, 0), 1);
}

/// A failed row job paints the capsule with ✗ on red.
static BOOL SSRowProgressFailed(UIView* banner)
{
    UIButton* button = SSBannerButton(banner);
    return [[button titleForState:UIControlStateNormal] isEqualToString:@"✗"];
}

static UICollectionView* SSMyAppsCollectionView(UIViewController* myApps)
{
    if ([myApps isKindOfClass:UICollectionViewController.class]) {
        return ((UICollectionViewController*)myApps).collectionView;
    }
    return nil;
}

/// The banner button of the Active row for a bundle ID,
/// plus its cell — matched by the cell's bundleIdentifier
/// ivar, falling back to the visible title.
static UICollectionViewCell* SSFindInstalledAppCell(UIViewController* myApps, NSString* bundleID, NSString* appName)
{
    Class cellClass = SSInstalledAppCellClass();
    if (!cellClass) {
        return nil;
    }
    UICollectionViewCell* titleMatch = nil;
    for (UICollectionViewCell* cell in SSMyAppsCollectionView(myApps).visibleCells) {
        if (![cell isKindOfClass:cellClass]) {
            continue;
        }
        NSString* cellBundleID = SSGetPropertyObject(cell, @"bundleIdentifier");
        if ([cellBundleID isEqualToString:bundleID]) {
            return cell;
        }
        if (!titleMatch && appName.length &&
            [SSBannerLabel(SSCellBannerView(cell), @"titleLabel").text isEqualToString:appName]) {
            titleMatch = cell;
        }
    }
    return titleMatch;
}

/// MARK: Inline update marker suppression

static const void* kSSCapturedMarkerVersionKey = &kSSCapturedMarkerVersionKey;

/// "可更新到 2.0.6 (13)" -> "2.0.6 (13)"; nil when the
/// text carries no update offer.
static NSString* SSMarkerVersionFromText(NSString* text)
{
    if (!text.length) {
        return nil;
    }
    NSRange range = [text rangeOfString:@"可更新到"];
    if (range.location == NSNotFound) {
        return nil;
    }
    NSString* rest = [[text substringFromIndex:range.location + range.length]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return rest.length ? rest : nil;
}

/// Fallback marker search (if the ivars ever rename): any
/// label in the cell subtree whose text offers an update.
static UILabel* SSFindMarkerLabel(UIView* view, NSUInteger depth)
{
    if (depth > 6) {
        return nil;
    }
    if ([view isKindOfClass:UILabel.class] &&
        SSMarkerVersionFromText(((UILabel*)view).text)) {
        return (UILabel*)view;
    }
    for (UIView* subview in view.subviews) {
        UILabel* label = SSFindMarkerLabel(subview, depth + 1);
        if (label) {
            return label;
        }
    }
    return nil;
}

/// Capture the version the marker would have shown (the
/// fallback data path reads it), then hide the marker so
/// the row stays stock. Runs from the cell's layout pass
/// and from the periodic sweep, so a marker configured
/// after layout is still caught within half a second.
static void SSProcessCellMarker(UICollectionViewCell* cell)
{
    if (SSPatchSessionDisabled) {
        return;
    }
    @try {
        UIView* markerView = SSGetIvarObject(cell, @"updateMarkerView");
        UILabel* markerLabel = SSGetIvarObject(cell, @"updateMarkerLabel");
        NSString* version = SSMarkerVersionFromText(
            [markerLabel isKindOfClass:UILabel.class] ? markerLabel.text : nil);
        if (!version) {
            UILabel* foundLabel = SSFindMarkerLabel(cell, 0);
            version = SSMarkerVersionFromText(foundLabel.text);
            if (foundLabel && ![markerView isKindOfClass:UIView.class]) {
                // Hide the label's container, stopping below
                // the banner/content view so the row's own
                // chrome is never hidden with it.
                UIView* candidate = foundLabel;
                UIView* banner = SSCellBannerView(cell);
                while (candidate.superview &&
                       candidate.superview != cell.contentView &&
                       candidate.superview != banner) {
                    candidate = candidate.superview;
                }
                markerView = candidate;
            }
        }
        objc_setAssociatedObject(cell, kSSCapturedMarkerVersionKey, version,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // Never hide the cell or its content view, whatever
        // the ivars resolve to.
        if ([markerView isKindOfClass:UIView.class] && !markerView.hidden &&
            markerView != (UIView*)cell && markerView != cell.contentView) {
            markerView.hidden = YES;
        }
    } @catch (NSException* exception) {
        SSNotePatchException(exception, "SSProcessCellMarker");
    }
}

/// MARK: Core Data discovery

static const void* kSSContextKey = &kSSContextKey;

/// Only read ivars whose declared type can plausibly
/// lead to a context: plain id, SideStore-module
/// classes, or known Foundation collection/context
/// classes. Everything else (UIKit object graphs, weak
/// delegates typed as UIKit classes, blocks) is never
/// touched — reading arbitrary Swift ivars with
/// object_getIvar and messaging the result is how a
/// dangling weak/unowned slot becomes a hard crash
/// that @try cannot catch.
static BOOL SSIvarTypeIsSafeToRead(const char* type)
{
    if (!type || type[0] != '@') {
        return NO;
    }
    if (type[1] == '?') {
        return NO; // block ivar: leads nowhere, skip
    }
    if (type[1] == '\0') {
        return YES; // plain id
    }
    if (type[1] != '"') {
        return NO;
    }
    NSString* encoding = [NSString stringWithUTF8String:type];
    if ([encoding containsString:@"SideStore"]) {
        return YES;
    }
    static NSArray<NSString*>* safeClasses = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        safeClasses = @[@"NSFetchedResultsController", @"NSManagedObjectContext",
                        @"NSArray", @"NSMutableArray", @"NSSet", @"NSMutableSet",
                        @"NSDictionary", @"NSMutableDictionary", @"NSOrderedSet",
                        @"NSMutableOrderedSet"];
    });
    for (NSString* name in safeClasses) {
        if ([encoding containsString:name]) {
            return YES;
        }
    }
    return NO;
}

/// Only follow values that can plausibly lead to a
/// context: the context/FRC themselves, collections,
/// or SideStore-module objects.
static BOOL SSGraphValueIsFollowable(id value)
{
    if (!value) {
        return NO;
    }
    if ([value isKindOfClass:NSFetchedResultsController.class] ||
        [value isKindOfClass:NSManagedObjectContext.class] ||
        [value isKindOfClass:NSArray.class] ||
        [value isKindOfClass:NSSet.class] ||
        [value isKindOfClass:NSDictionary.class]) {
        return YES;
    }
    return [NSStringFromClass([value class]) containsString:@"SideStore"];
}

/// Breadth-first scan of the page's object graph for a
/// fetched results controller or managed object context.
/// Fixed ivar names proved fragile (the data sources are
/// Swift generics with lazy storage), so walk ivars
/// generically — but only through the type/value
/// filters above, depth ≤ 3, at most 400 objects, each
/// object's processing individually guarded.
static NSManagedObjectContext* SSFindContextInGraph(NSArray* seeds)
{
    NSMutableArray* queue = [NSMutableArray array];
    NSMutableArray* depths = [NSMutableArray array];
    for (id seed in seeds) {
        if (seed && seed != NSNull.null) {
            [queue addObject:seed];
            [depths addObject:@0];
        }
    }
    NSMutableSet* visited = [NSMutableSet set];
    while (queue.count) {
        if (visited.count >= 400) {
            SSCardLog(@"BFS: visited cap reached, giving up");
            return nil;
        }
        id object = queue.firstObject;
        [queue removeObjectAtIndex:0];
        NSUInteger depth = ((NSNumber*)depths.firstObject).unsignedIntegerValue;
        [depths removeObjectAtIndex:0];
        NSValue* pointer = [NSValue valueWithPointer:(__bridge void*)object];
        if ([visited containsObject:pointer]) {
            continue;
        }
        [visited addObject:pointer];
        @try {
            if ([object isKindOfClass:NSFetchedResultsController.class]) {
                NSManagedObjectContext* context = [(NSFetchedResultsController*)object managedObjectContext];
                if (context) {
                    return context;
                }
            }
            if ([object isKindOfClass:NSManagedObjectContext.class]) {
                return object;
            }
            if (depth >= 3) {
                continue;
            }
            if ([object isKindOfClass:NSArray.class] || [object isKindOfClass:NSSet.class]) {
                for (id element in object) {
                    if (SSGraphValueIsFollowable(element)) {
                        [queue addObject:element];
                        [depths addObject:@(depth + 1)];
                    }
                }
                continue;
            }
            if ([object isKindOfClass:NSDictionary.class]) {
                for (id element in [(NSDictionary*)object allValues]) {
                    if (SSGraphValueIsFollowable(element)) {
                        [queue addObject:element];
                        [depths addObject:@(depth + 1)];
                    }
                }
                continue;
            }
            Class cls = [object class];
            while (cls && cls != NSObject.class) {
                unsigned int ivarCount = 0;
                Ivar* ivars = class_copyIvarList(cls, &ivarCount);
                for (unsigned int i = 0; i < ivarCount; i++) {
                    if (!SSIvarTypeIsSafeToRead(ivar_getTypeEncoding(ivars[i]))) {
                        continue;
                    }
                    id value = object_getIvar(object, ivars[i]);
                    if (SSGraphValueIsFollowable(value)) {
                        [queue addObject:value];
                        [depths addObject:@(depth + 1)];
                    }
                }
                free(ivars);
                cls = class_getSuperclass(cls);
            }
        } @catch (NSException* exception) {
            SSNotePatchException(exception, "SSFindContextInGraph");
        }
    }
    return nil;
}

static NSManagedObjectContext* SSGetManagedObjectContext(UIViewController* myApps)
{
    if (!SSCardFeatureEnabled() || SSPatchSessionDisabled) {
        return nil;
    }
    NSManagedObjectContext* cached = objc_getAssociatedObject(myApps, kSSContextKey);
    if ([cached isKindOfClass:NSManagedObjectContext.class]) {
        return cached;
    }
    UICollectionView* collectionView = SSMyAppsCollectionView(myApps);
    NSManagedObjectContext* context = nil;
    @try {
        context = SSFindContextInGraph(@[myApps,
                                         (id)collectionView.dataSource ?: NSNull.null,
                                         (id)collectionView.delegate ?: NSNull.null]);
    } @catch (NSException* exception) {
        SSNotePatchException(exception, "SSGetManagedObjectContext");
        context = nil;
    }
    SSCardLog(@"BFS context discovery: %@", context ? @"found" : @"not found");
    if (context) {
        objc_setAssociatedObject(myApps, kSSContextKey, context,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return context;
}

static UIColor* SSAdjustedTintColor(UIColor* tintColor)
{
    if (!tintColor) {
        return UIColor.systemBlueColor;
    }
    // Mirror SideStore's adjustedForDisplay closely enough:
    // lift dark tints so version text stays readable on
    // the tinted card in dark mode.
    CGFloat hue = 0, saturation = 0, brightness = 0, alpha = 0;
    if ([tintColor getHue:&hue saturation:&saturation brightness:&brightness alpha:&alpha]) {
        BOOL darkMode = UITraitCollection.currentTraitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
        if (darkMode && brightness < 0.65) {
            return [UIColor colorWithHue:hue
                              saturation:MIN(saturation, 0.75)
                              brightness:0.85
                                   alpha:alpha];
        }
    }
    return tintColor;
}

static NSString* SSLocalizedString(UIViewController* myApps, NSString* key)
{
    NSBundle* bundle = myApps ? [NSBundle bundleForClass:myApps.class] : NSBundle.mainBundle;
    return [bundle localizedStringForKey:key value:key table:nil];
}

@interface SSUpdateInfo : NSObject
@property (nonatomic, copy) NSString* bundleID;
@property (nonatomic, copy) NSString* name;
@property (nonatomic, copy) NSString* versionText;
@property (nonatomic, copy) NSString* notes;
@property (nonatomic, strong) NSURL* iconURL;
@property (nonatomic, strong) UIColor* tintColor;
@property (nonatomic, strong) id installedApp;
@property (nonatomic, strong) id storeApp;
@property (nonatomic) NSTimeInterval versionDate;
@end

@implementation SSUpdateInfo
@end

static NSArray<SSUpdateInfo*>* SSCurrentUpdateInfos = nil;
static NSString* SSCurrentUpdateSignature = nil;
static NSCache<NSString*, UIImage*>* SSIconCache = nil;

static NSString* SSUpdateSignatureForInfos(NSArray<SSUpdateInfo*>* infos)
{
    NSMutableString* signature = [NSMutableString string];
    for (SSUpdateInfo* info in infos) {
        [signature appendFormat:@"%@|%@|%lu;", info.bundleID, info.versionText,
         (unsigned long)info.notes.length];
    }
    return signature;
}

/// InstalledApp.hasUpdate is an ObjC-visible method in
/// this binary, so KVC normally answers; if it ever stops
/// answering, compare versions directly.
static BOOL SSInstalledAppHasUpdate(id installedApp, id storeApp, id latestVersion)
{
    NSNumber* hasUpdate = SSKVCValue(installedApp, @"hasUpdate");
    if (hasUpdate) {
        return hasUpdate.boolValue;
    }
    if (!storeApp || !latestVersion) {
        return NO;
    }
    NSString* installedVersion = SSKVCValue(installedApp, @"version") ?: @"";
    NSString* installedBuild = SSKVCValue(installedApp, @"buildVersion") ?: @"";
    NSString* latestVersionString = SSKVCValue(latestVersion, @"version") ?: @"";
    NSString* latestBuild = SSKVCValue(latestVersion, @"buildVersion") ?: @"";
    return ![installedVersion isEqualToString:latestVersionString] ||
           ![installedBuild isEqualToString:latestBuild];
}

static NSArray<SSUpdateInfo*>* SSFetchUpdateInfos(UIViewController* myApps)
{
    NSManagedObjectContext* context = SSGetManagedObjectContext(myApps);
    if (!context) {
        return nil;
    }
    NSFetchRequest* request = [NSFetchRequest fetchRequestWithEntityName:@"InstalledApp"];
    request.predicate = [NSPredicate predicateWithFormat:@"isActive == YES"];
    request.returnsObjectsAsFaults = NO;
    NSArray* installedApps = nil;
    @try {
        installedApps = [context executeFetchRequest:request error:nil];
    } @catch (NSException* exception) {
        return nil;
    }
    if (!installedApps) {
        return nil;
    }

    NSMutableArray<SSUpdateInfo*>* infos = [NSMutableArray array];
    for (id installedApp in installedApps) {
        id storeApp = SSKVCValue(installedApp, @"storeApp");
        id latestVersion = SSKVCValue(storeApp, @"latestVersion");
        if (!SSInstalledAppHasUpdate(installedApp, storeApp, latestVersion)) {
            continue;
        }
        if (!storeApp || !latestVersion) {
            continue;
        }
        SSUpdateInfo* info = [SSUpdateInfo new];
        info.bundleID = SSKVCValue(installedApp, @"bundleIdentifier") ?: SSKVCValue(storeApp, @"bundleIdentifier");
        info.name = SSKVCValue(storeApp, @"name") ?: SSKVCValue(installedApp, @"name");
        NSString* version = SSKVCValue(latestVersion, @"version") ?: @"";
        NSString* buildVersion = SSKVCValue(latestVersion, @"buildVersion");
        BOOL buildAlreadyInVersion = buildVersion.length &&
            [version hasSuffix:[@"." stringByAppendingString:buildVersion]];
        info.versionText = (buildVersion.length && !buildAlreadyInVersion)
            ? [NSString stringWithFormat:@"%@ (%@)", version, buildVersion]
            : version;
        info.notes = SSKVCValue(latestVersion, @"localizedDescription") ?: @"";
        info.iconURL = SSKVCValue(storeApp, @"iconURL");
        UIColor* tint = SSKVCValue(storeApp, @"tintColor");
        info.tintColor = [tint isKindOfClass:UIColor.class] ? tint : UIColor.systemBlueColor;
        NSDate* date = SSKVCValue(latestVersion, @"date");
        info.versionDate = date ? date.timeIntervalSince1970 : 0;
        info.installedApp = installedApp;
        info.storeApp = storeApp;
        if (info.bundleID.length && info.name.length) {
            [infos addObject:info];
        }
    }
    [infos sortUsingComparator:^NSComparisonResult(SSUpdateInfo* a, SSUpdateInfo* b) {
        if (a.versionDate != b.versionDate) {
            return a.versionDate > b.versionDate ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a.name localizedStandardCompare:b.name];
    }];
    return infos;
}

/// Fallback (and gap-filler): build the list from what
/// visible rows report — the marker label's captured
/// version, the row's name/icon/tint. No What's New text
/// on this path.
static NSArray<SSUpdateInfo*>* SSFallbackUpdateInfos(UIViewController* myApps)
{
    Class cellClass = SSInstalledAppCellClass();
    if (!cellClass) {
        return @[];
    }
    NSMutableArray<SSUpdateInfo*>* infos = [NSMutableArray array];
    for (UICollectionViewCell* cell in SSMyAppsCollectionView(myApps).visibleCells) {
        if (![cell isKindOfClass:cellClass]) {
            continue;
        }
        NSString* version = objc_getAssociatedObject(cell, kSSCapturedMarkerVersionKey);
        if (!version.length) {
            continue;
        }
        UIView* banner = SSCellBannerView(cell);
        SSUpdateInfo* info = [SSUpdateInfo new];
        info.bundleID = SSGetPropertyObject(cell, @"bundleIdentifier") ?: @"";
        info.name = SSBannerLabel(banner, @"titleLabel").text ?: @"";
        info.versionText = version;
        info.notes = @"";
        UIColor* tint = SSKVCValue(banner, @"tintColor");
        info.tintColor = [tint isKindOfClass:UIColor.class] ? tint
            : (cell.tintColor ?: UIColor.systemBlueColor);
        if (info.name.length) {
            [infos addObject:info];
        }
    }
    return infos;
}

/// The capsule: 更新 when idle; a progress bar while the
/// update runs (fill tracks the row percent, spinner
/// while indeterminate).
@interface SSUpdateCapsuleView : UIControl
@property (nonatomic, strong) UIColor* tintColorValue;
- (void)setIdleWithTitle:(NSString*)title;
- (void)setProgressFraction:(CGFloat)fraction;
@end

@implementation SSUpdateCapsuleView {
    BOOL _isIdle;
    UIView* _trackView;
    UIView* _fillView;
    NSLayoutConstraint* _fillWidthConstraint;
    UILabel* _label;
    UIActivityIndicatorView* _spinner;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _trackView = [UIView new];
        _trackView.translatesAutoresizingMaskIntoConstraints = NO;
        _trackView.userInteractionEnabled = NO;
        _trackView.clipsToBounds = YES;
        [self addSubview:_trackView];

        _fillView = [UIView new];
        _fillView.translatesAutoresizingMaskIntoConstraints = NO;
        _fillView.userInteractionEnabled = NO;
        [_trackView addSubview:_fillView];

        _label = [UILabel new];
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        _label.font = [UIFont boldSystemFontOfSize:14];
        _label.textColor = UIColor.whiteColor;
        _label.textAlignment = NSTextAlignmentCenter;
        [self addSubview:_label];

        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        _spinner.translatesAutoresizingMaskIntoConstraints = NO;
        _spinner.color = UIColor.whiteColor;
        _spinner.hidesWhenStopped = YES;
        [self addSubview:_spinner];

        _fillWidthConstraint = [_fillView.widthAnchor constraintEqualToConstant:0];
        [NSLayoutConstraint activateConstraints:@[
            [_trackView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_trackView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_trackView.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_trackView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [_fillView.leadingAnchor constraintEqualToAnchor:_trackView.leadingAnchor],
            [_fillView.topAnchor constraintEqualToAnchor:_trackView.topAnchor],
            [_fillView.bottomAnchor constraintEqualToAnchor:_trackView.bottomAnchor],
            _fillWidthConstraint,
            [_label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
            [_label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
            [_label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_spinner.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_spinner.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [self.heightAnchor constraintEqualToConstant:31],
            [self.widthAnchor constraintEqualToConstant:84],
        ]];
        self.accessibilityTraits |= UIAccessibilityTraitButton;
    }
    return self;
}

- (void)setTintColorValue:(UIColor*)tintColorValue
{
    _tintColorValue = tintColorValue ?: UIColor.systemBlueColor;
    _trackView.backgroundColor = [_tintColorValue colorWithAlphaComponent:0.35];
    _fillView.backgroundColor = _tintColorValue;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    _trackView.layer.cornerRadius = CGRectGetHeight(self.bounds) / 2;
    _trackView.layer.cornerCurve = kCACornerCurveContinuous;
    if (_isIdle) {
        _fillWidthConstraint.constant = CGRectGetWidth(_trackView.bounds);
    }
}

- (void)setIdleWithTitle:(NSString*)title
{
    _isIdle = YES;
    self.enabled = YES;
    [_spinner stopAnimating];
    _label.hidden = NO;
    _label.text = title;
    self.accessibilityLabel = title;
    [UIView animateWithDuration:0.25 animations:^{
        self->_fillWidthConstraint.constant = CGRectGetWidth(self->_trackView.bounds);
        [self->_trackView layoutIfNeeded];
    }];
}

- (void)setProgressFraction:(CGFloat)fraction
{
    _isIdle = NO;
    self.enabled = NO;
    if (fraction < 0) {
        _label.hidden = YES;
        [_spinner startAnimating];
        _fillWidthConstraint.constant = 0;
    } else {
        [_spinner stopAnimating];
        _label.hidden = NO;
        _label.text = [NSString stringWithFormat:@"%d%%", (int)lround(fraction * 100)];
        self.accessibilityLabel = _label.text;
        CGFloat width = CGRectGetWidth(_trackView.bounds) * fraction;
        [UIView animateWithDuration:0.3 delay:0
                            options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            self->_fillWidthConstraint.constant = width;
            [self->_trackView layoutIfNeeded];
        } completion:nil];
    }
}

@end

static UIFont* SSNotesFont(void)
{
    return [UIFont systemFontOfSize:15];
}

static CGFloat SSNotesHeight(NSString* notes, CGFloat width)
{
    if (!notes.length || width <= 0) {
        return 0;
    }
    CGRect rect = [notes boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX)
                                      options:NSStringDrawingUsesLineFragmentOrigin
                                   attributes:@{NSFontAttributeName: SSNotesFont()}
                                      context:nil];
    return ceil(CGRectGetHeight(rect));
}

/// Card metrics shared by the height calculation and the
/// card's own layout so the two can never drift apart.
static const CGFloat SSCardPadding = 16;
static const CGFloat SSCardIconSize = 60;
static const CGFloat SSCardNotesSpacing = 12;

static CGFloat SSUpdateCardHeight(SSUpdateInfo* info, CGFloat cardWidth)
{
    CGFloat innerWidth = cardWidth - SSCardPadding * 2;
    CGFloat notesHeight = SSNotesHeight(info.notes, innerWidth);
    CGFloat height = SSCardPadding + SSCardIconSize + SSCardPadding;
    if (notesHeight > 0) {
        height += SSCardNotesSpacing + notesHeight;
    }
    return height;
}

@interface SSUpdateCardView : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, strong) SSUpdateInfo* info;
@property (nonatomic, strong) SSUpdateCapsuleView* capsule;
@property (nonatomic, copy) void (^onCapsuleTap)(SSUpdateInfo* info);
@property (nonatomic, copy) void (^onCardTap)(SSUpdateInfo* info);
- (void)configureWithInfo:(SSUpdateInfo*)info updateTitle:(NSString*)updateTitle versionTitle:(NSString*)versionTitle;
- (void)setIconImage:(UIImage*)image;
@end

@implementation SSUpdateCardView {
    UIImageView* _iconView;
    UILabel* _nameLabel;
    UILabel* _versionLabel;
    UILabel* _notesLabel;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.layer.cornerRadius = 22;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;

        _iconView = [UIImageView new];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.contentMode = UIViewContentModeScaleAspectFill;
        _iconView.clipsToBounds = YES;
        _iconView.layer.cornerRadius = SSCardIconSize * 0.225;
        _iconView.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_iconView];

        _nameLabel = [UILabel new];
        _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _nameLabel.font = [UIFont systemFontOfSize:20 weight:UIFontWeightSemibold];
        _nameLabel.textColor = UIColor.labelColor;
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self addSubview:_nameLabel];

        _versionLabel = [UILabel new];
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _versionLabel.font = [UIFont systemFontOfSize:15];
        _versionLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self addSubview:_versionLabel];

        _capsule = [SSUpdateCapsuleView new];
        _capsule.translatesAutoresizingMaskIntoConstraints = NO;
        [_capsule addTarget:self action:@selector(capsuleTapped)
           forControlEvents:UIControlEventPrimaryActionTriggered];
        [self addSubview:_capsule];

        _notesLabel = [UILabel new];
        _notesLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _notesLabel.font = SSNotesFont();
        _notesLabel.textColor = UIColor.secondaryLabelColor;
        _notesLabel.numberOfLines = 0;
        [self addSubview:_notesLabel];

        UITapGestureRecognizer* tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(cardTapped)];
        tap.delegate = self;
        [self addGestureRecognizer:tap];

        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:SSCardPadding],
            [_iconView.topAnchor constraintEqualToAnchor:self.topAnchor constant:SSCardPadding],
            [_iconView.widthAnchor constraintEqualToConstant:SSCardIconSize],
            [_iconView.heightAnchor constraintEqualToConstant:SSCardIconSize],

            [_capsule.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-SSCardPadding],
            [_capsule.centerYAnchor constraintEqualToAnchor:_iconView.centerYAnchor],

            [_nameLabel.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:12],
            [_nameLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_capsule.leadingAnchor constant:-8],
            [_nameLabel.topAnchor constraintEqualToAnchor:_iconView.topAnchor constant:6],

            [_versionLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
            [_versionLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_capsule.leadingAnchor constant:-8],
            [_versionLabel.topAnchor constraintEqualToAnchor:_nameLabel.bottomAnchor constant:2],

            [_notesLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:SSCardPadding],
            [_notesLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-SSCardPadding],
            [_notesLabel.topAnchor constraintEqualToAnchor:_iconView.bottomAnchor constant:SSCardNotesSpacing],
            [_notesLabel.bottomAnchor constraintLessThanOrEqualToAnchor:self.bottomAnchor constant:-SSCardPadding],
        ]];
    }
    return self;
}

- (void)configureWithInfo:(SSUpdateInfo*)info updateTitle:(NSString*)updateTitle versionTitle:(NSString*)versionTitle
{
    self.info = info;
    self.backgroundColor = [info.tintColor colorWithAlphaComponent:0.5];
    _iconView.backgroundColor = [info.tintColor colorWithAlphaComponent:0.35];
    _nameLabel.text = info.name;
    _versionLabel.text = versionTitle;
    _versionLabel.textColor = SSAdjustedTintColor(info.tintColor);
    _notesLabel.text = info.notes;
    _notesLabel.hidden = !info.notes.length;
    _capsule.tintColorValue = info.tintColor;
    [_capsule setIdleWithTitle:updateTitle];
    self.accessibilityLabel = [NSString stringWithFormat:@"%@ %@", info.name, versionTitle];
}

- (void)setIconImage:(UIImage*)image
{
    if (image) {
        _iconView.image = image;
    }
}

- (void)capsuleTapped
{
    if (self.onCapsuleTap && self.info) {
        self.onCapsuleTap(self.info);
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer*)gestureRecognizer shouldReceiveTouch:(UITouch*)touch
{
    UIView* view = touch.view;
    while (view && view != self) {
        if (view == _capsule) {
            return NO;
        }
        view = view.superview;
    }
    return YES;
}

- (void)cardTapped
{
    if (self.onCardTap && self.info) {
        self.onCardTap(self.info);
    }
}

@end

/// MARK: Cards container (top content inset)

static const void* kSSCardsContainerKey = &kSSCardsContainerKey;
static const void* kSSCardsSignatureKey = &kSSCardsSignatureKey;
static const void* kSSCardsWidthKey = &kSSCardsWidthKey;
static const void* kSSBaseTopInsetKey = &kSSBaseTopInsetKey;
static const void* kSSAppliedCardsHeightKey = &kSSAppliedCardsHeightKey;

static void SSStartUpdateForInfo(SSUpdateInfo* info, UIViewController* myApps);
static void SSOpenDetailForInfo(SSUpdateInfo* info, UIViewController* myApps);
static void SSLoadIconForInfo(SSUpdateInfo* info, UIViewController* myApps);
static void SSUpdateCardStates(UIViewController* myApps);
static void SSLayoutCardsContainerInner(UIViewController* myApps);
static void SSRefreshUpdateInfosInner(UIViewController* myApps, BOOL forceReload);
static void SSUpdateTickInner(UIViewController* myApps);

static NSString* SSVersionTitleForInfo(UIViewController* myApps, SSUpdateInfo* info)
{
    NSString* format = SSLocalizedString(myApps, @"Version %@");
    return [NSString stringWithFormat:format, info.versionText];
}

static UIView* SSEnsureCardsContainer(UIViewController* myApps)
{
    if (!SSCardFeatureEnabled() || SSPatchSessionDisabled) {
        return nil;
    }
    UICollectionView* collectionView = SSMyAppsCollectionView(myApps);
    if (!collectionView) {
        return nil;
    }
    UIView* container = objc_getAssociatedObject(myApps, kSSCardsContainerKey);
    if (!container) {
        container = [UIView new];
        container.backgroundColor = UIColor.clearColor;
        objc_setAssociatedObject(myApps, kSSCardsContainerKey, container,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (container.superview != collectionView) {
        [collectionView addSubview:container];
    }
    return container;
}

static SSUpdateCardView* SSCardForBundleID(UIViewController* myApps, NSString* bundleID)
{
    UIView* container = objc_getAssociatedObject(myApps, kSSCardsContainerKey);
    for (UIView* subview in container.subviews) {
        if ([subview isKindOfClass:SSUpdateCardView.class] &&
            [((SSUpdateCardView*)subview).info.bundleID isEqualToString:bundleID]) {
            return (SSUpdateCardView*)subview;
        }
    }
    return nil;
}

static CGFloat SSCardsTotalHeight(UIViewController* myApps, CGFloat width)
{
    if (!SSCurrentUpdateInfos.count || width <= 0) {
        return 0;
    }
    CGFloat cardWidth = width - myApps.view.layoutMargins.left - myApps.view.layoutMargins.right;
    CGFloat height = 12;
    for (SSUpdateInfo* info in SSCurrentUpdateInfos) {
        height += SSUpdateCardHeight(info, cardWidth) + 12;
    }
    return height - 8;
}

/// Rebuild the cards when the update list or width
/// changes, and keep the top content inset matched to
/// the cards' height. The base inset (SideStore's own)
/// is re-read whenever no cards are applied, so a base
/// change on SideStore's side is absorbed.
static void SSLayoutCardsContainer(UIViewController* myApps)
{
    if (!SSCardFeatureEnabled() || SSPatchSessionDisabled) {
        return;
    }
    @try {
        SSLayoutCardsContainerInner(myApps);
    } @catch (NSException* exception) {
        SSNotePatchException(exception, "SSLayoutCardsContainer");
    }
}

static void SSLayoutCardsContainerInner(UIViewController* myApps)
{
    UICollectionView* collectionView = SSMyAppsCollectionView(myApps);
    UIView* container = SSEnsureCardsContainer(myApps);
    if (!collectionView || !container) {
        return;
    }
    CGFloat width = CGRectGetWidth(collectionView.bounds);
    if (width <= 0) {
        return;
    }
    CGFloat totalHeight = SSCardsTotalHeight(myApps, width);

    NSString* signature = SSUpdateSignatureForInfos(SSCurrentUpdateInfos ?: @[]);
    NSString* lastSignature = objc_getAssociatedObject(myApps, kSSCardsSignatureKey);
    NSNumber* lastWidth = objc_getAssociatedObject(myApps, kSSCardsWidthKey);
    BOOL rebuild = ![signature isEqualToString:lastSignature] ||
                   !lastWidth || fabs(lastWidth.doubleValue - width) > 0.5;
    if (rebuild) {
        objc_setAssociatedObject(myApps, kSSCardsSignatureKey, signature,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(myApps, kSSCardsWidthKey, @(width),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        for (UIView* subview in [container.subviews copy]) {
            [subview removeFromSuperview];
        }
        CGFloat marginLeft = myApps.view.layoutMargins.left;
        CGFloat cardWidth = width - marginLeft - myApps.view.layoutMargins.right;
        CGFloat y = 12;
        for (SSUpdateInfo* info in SSCurrentUpdateInfos) {
            SSUpdateCardView* card = [SSUpdateCardView new];
            CGFloat height = SSUpdateCardHeight(info, cardWidth);
            card.frame = CGRectMake(marginLeft, y, cardWidth, height);
            card.autoresizingMask = UIViewAutoresizingFlexibleWidth;
            [card configureWithInfo:info
                        updateTitle:SSLocalizedString(myApps, @"Update")
                       versionTitle:SSVersionTitleForInfo(myApps, info)];
            __weak UIViewController* weakMyApps = myApps;
            card.onCapsuleTap = ^(SSUpdateInfo* tappedInfo) {
                SSStartUpdateForInfo(tappedInfo, weakMyApps);
            };
            card.onCardTap = ^(SSUpdateInfo* tappedInfo) {
                SSOpenDetailForInfo(tappedInfo, weakMyApps);
            };
            [container addSubview:card];
            y += height + 12;
        }
        for (SSUpdateInfo* info in SSCurrentUpdateInfos) {
            SSLoadIconForInfo(info, myApps);
        }
    }

    container.frame = CGRectMake(0, -totalHeight, width, totalHeight);
    container.hidden = totalHeight <= 0;

    NSNumber* appliedNumber = objc_getAssociatedObject(myApps, kSSAppliedCardsHeightKey);
    CGFloat appliedHeight = appliedNumber ? appliedNumber.doubleValue : 0;
    NSNumber* baseNumber = objc_getAssociatedObject(myApps, kSSBaseTopInsetKey);
    CGFloat baseTopInset;
    if (appliedHeight <= 0 || !baseNumber) {
        baseTopInset = collectionView.contentInset.top - appliedHeight;
        objc_setAssociatedObject(myApps, kSSBaseTopInsetKey, @(baseTopInset),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else {
        baseTopInset = baseNumber.doubleValue;
    }
    CGFloat desiredTopInset = baseTopInset + totalHeight;
    if (fabs(collectionView.contentInset.top - desiredTopInset) > 0.5) {
        CGFloat delta = desiredTopInset - collectionView.contentInset.top;
        UIEdgeInsets insets = collectionView.contentInset;
        insets.top = desiredTopInset;
        collectionView.contentInset = insets;
        UIEdgeInsets indicatorInsets = collectionView.verticalScrollIndicatorInsets;
        indicatorInsets.top = desiredTopInset;
        collectionView.verticalScrollIndicatorInsets = indicatorInsets;
        // Keep the visible content steady when the user is
        // at (or near) the top; deeper scroll positions
        // keep their offset and simply gain headroom above.
        // Never fight an active scroll gesture.
        if (!collectionView.isTracking && !collectionView.isDragging &&
            collectionView.contentOffset.y <= -baseTopInset + 1) {
            collectionView.contentOffset = CGPointMake(collectionView.contentOffset.x,
                                                       collectionView.contentOffset.y - delta);
        }
    }
    objc_setAssociatedObject(myApps, kSSAppliedCardsHeightKey, @(totalHeight),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    SSUpdateCardStates(myApps);
}

static void SSLoadIconForInfo(SSUpdateInfo* info, UIViewController* myApps)
{
    if (!info.bundleID.length) {
        return;
    }
    if (!SSIconCache) {
        SSIconCache = [NSCache new];
    }
    UIImage* cached = [SSIconCache objectForKey:info.bundleID];
    if (cached) {
        [SSCardForBundleID(myApps, info.bundleID) setIconImage:cached];
        return;
    }
    // The Active row already holds the icon when visible.
    UICollectionViewCell* cell = SSFindInstalledAppCell(myApps, info.bundleID, info.name);
    UIImageView* iconView = SSKVCValue(SSCellBannerView(cell), @"iconImageView");
    if ([iconView isKindOfClass:UIImageView.class] && iconView.image) {
        [SSIconCache setObject:iconView.image forKey:info.bundleID];
        [SSCardForBundleID(myApps, info.bundleID) setIconImage:iconView.image];
        return;
    }
    if (!info.iconURL) {
        return;
    }
    NSString* bundleID = info.bundleID;
    __weak UIViewController* weakMyApps = myApps;
    [[[NSURLSession sharedSession] dataTaskWithURL:info.iconURL
                                 completionHandler:^(NSData* data, NSURLResponse* response, NSError* error) {
        UIImage* image = data ? [UIImage imageWithData:data] : nil;
        if (!image) {
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [SSIconCache setObject:image forKey:bundleID];
            [SSCardForBundleID(weakMyApps, bundleID) setIconImage:image];
        });
    }] resume];
}

@interface SSUpdateSession : NSObject
@property (nonatomic, copy) NSString* bundleID;
@property (nonatomic, weak) UIViewController* myApps;
@property (nonatomic, strong) UIViewController* appViewController;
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

static SSUpdateSession* SSSessionForBundleID(NSString* bundleID)
{
    for (SSUpdateSession* session in SSActiveUpdateSessions()) {
        if ([session.bundleID isEqualToString:bundleID]) {
            return session;
        }
    }
    return nil;
}

static void SSRefreshUpdateInfos(UIViewController* myApps, BOOL forceReload);

@implementation SSUpdateSession

- (void)finish
{
    UIViewController* appViewController = self.appViewController;
    [appViewController willMoveToParentViewController:nil];
    [appViewController.view removeFromSuperview];
    [appViewController removeFromParentViewController];
    self.appViewController = nil;
    [SSActiveUpdateSessions() removeObject:self];
    if (self.myApps) {
        // Success drops the card (no longer hasUpdate);
        // failure keeps it with its 更新 capsule for retry.
        SSRefreshUpdateInfos(self.myApps, YES);
    }
}

@end

/// Card state for one app: updating (with the row's
/// fraction, -1 indeterminate) when our session or the
/// row's own job is active; idle otherwise (including
/// after a failure — the capsule offers retry).
static void SSApplyCardState(SSUpdateCardView* card, SSUpdateInfo* info, UIViewController* myApps, NSString* updateTitle)
{
    UICollectionViewCell* cell = SSFindInstalledAppCell(myApps, info.bundleID, info.name);
    UIView* banner = SSCellBannerView(cell);
    BOOL sessionActive = SSSessionForBundleID(info.bundleID) != nil;
    BOOL rowActive = banner && SSRowProgressActive(banner) && !SSRowProgressFailed(banner);
    if (sessionActive || rowActive) {
        [card.capsule setProgressFraction:banner ? SSRowProgressFraction(banner) : -1];
    } else {
        [card.capsule setIdleWithTitle:updateTitle];
    }
}

static void SSUpdateCardStates(UIViewController* myApps)
{
    NSString* updateTitle = SSLocalizedString(myApps, @"Update");
    for (SSUpdateInfo* info in SSCurrentUpdateInfos) {
        SSUpdateCardView* card = SSCardForBundleID(myApps, info.bundleID);
        if (card) {
            SSApplyCardState(card, info, myApps, updateTitle);
        }
    }
}

static UIViewController* SSBuildAppViewController(UIViewController* myApps, SSUpdateInfo* info)
{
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
        return nil;
    }
    if (info.storeApp) {
        if (!SSSetIvarObject(appViewController, @"app", info.storeApp)) {
            return nil;
        }
    } else {
        // Fallback data path: let MyApps' own segue
        // preparation wire the StoreApp from the row cell.
        UICollectionViewCell* cell = SSFindInstalledAppCell(myApps, info.bundleID, info.name);
        if (!cell) {
            return nil;
        }
        @try {
            UIStoryboardSegue* segue = [[UIStoryboardSegue alloc] initWithIdentifier:@"showApp"
                                                                                source:myApps
                                                                           destination:appViewController];
            [myApps prepareForSegue:segue sender:cell];
        } @catch (NSException* exception) {
            return nil;
        }
    }
    return appViewController;
}

static void SSStartUpdateForInfo(SSUpdateInfo* info, UIViewController* myApps)
{
    if (!info || !myApps || SSSessionForBundleID(info.bundleID)) {
        return;
    }
    UICollectionViewCell* cell = SSFindInstalledAppCell(myApps, info.bundleID, info.name);
    UIView* banner = SSCellBannerView(cell);
    if (banner && SSRowProgressActive(banner) && !SSRowProgressFailed(banner)) {
        return;
    }
    UIViewController* appViewController = SSBuildAppViewController(myApps, info);
    if (!appViewController) {
        return;
    }

    // Host the detail controller invisibly so the update
    // pipeline gets a presenting controller inside the
    // window hierarchy (sign-in sheets, permission
    // alerts) while the user stays on the Apps tab.
    [myApps addChildViewController:appViewController];
    appViewController.view.frame = myApps.view.bounds;
    appViewController.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    appViewController.view.alpha = 0.0;
    appViewController.view.userInteractionEnabled = NO;
    [myApps.view addSubview:appViewController.view];
    [appViewController didMoveToParentViewController:myApps];
    [appViewController loadViewIfNeeded];

    SSUpdateSession* session = [SSUpdateSession new];
    session.bundleID = info.bundleID;
    session.myApps = myApps;
    session.appViewController = appViewController;
    [SSActiveUpdateSessions() addObject:session];

    // performAppAction: expects the detail page's
    // PillButton as sender; the row's banner button is
    // one, and a fresh PillButton stands in when the row
    // is off-screen.
    UIButton* sender = SSBannerButton(banner);
    if (!sender) {
        Class pillClass = SSPillButtonClass();
        if (pillClass && [pillClass isSubclassOfClass:UIButton.class]) {
            sender = [[pillClass alloc] initWithFrame:CGRectZero];
        }
    }
    SEL performAction = NSSelectorFromString(@"performAppAction:");
    IMP performImp = [appViewController methodForSelector:performAction];
    if (performImp) {
        ((void (*)(id, SEL, id))performImp)(appViewController, performAction, sender);
    }
    SSUpdateCardStates(myApps);
}

static void SSOpenDetailForInfo(SSUpdateInfo* info, UIViewController* myApps)
{
    UIViewController* appViewController = SSBuildAppViewController(myApps, info);
    if (appViewController && myApps.navigationController) {
        [myApps.navigationController pushViewController:appViewController animated:YES];
    }
}

static void SSRefreshUpdateInfos(UIViewController* myApps, BOOL forceReload)
{
    if (!SSCardFeatureEnabled() || SSPatchSessionDisabled) {
        return;
    }
    @try {
        SSRefreshUpdateInfosInner(myApps, forceReload);
    } @catch (NSException* exception) {
        SSNotePatchException(exception, "SSRefreshUpdateInfos");
    }
}

static void SSRefreshUpdateInfosInner(UIViewController* myApps, BOOL forceReload)
{
    if (!myApps || !SSMyAppsCollectionView(myApps)) {
        return;
    }
    NSArray<SSUpdateInfo*>* infos = SSFetchUpdateInfos(myApps);
    if (infos) {
        // Union: fill any gap Core Data left with what the
        // rows themselves report.
        NSMutableSet* seen = [NSMutableSet set];
        for (SSUpdateInfo* info in infos) {
            if (info.bundleID.length) {
                [seen addObject:info.bundleID];
            }
        }
        NSMutableArray* merged = [infos mutableCopy];
        for (SSUpdateInfo* info in SSFallbackUpdateInfos(myApps)) {
            if (info.bundleID.length && ![seen containsObject:info.bundleID]) {
                [merged addObject:info];
            }
        }
        infos = merged;
    } else {
        infos = SSFallbackUpdateInfos(myApps);
    }
    NSString* signature = SSUpdateSignatureForInfos(infos);
    BOOL changed = ![signature isEqualToString:SSCurrentUpdateSignature];
    SSCurrentUpdateInfos = infos;
    SSCurrentUpdateSignature = signature;

    if (changed || forceReload) {
        SSLayoutCardsContainer(myApps);
    }
    for (SSUpdateInfo* info in infos) {
        SSLoadIconForInfo(info, myApps);
    }
    SSUpdateCardStates(myApps);
}

static const void* kSSTickTimerKey = &kSSTickTimerKey;
static const void* kSSObserversKey = &kSSObserversKey;

static void SSUpdateTick(UIViewController* myApps)
{
    if (SSPatchSessionDisabled) {
        return;
    }
    @try {
        SSUpdateTickInner(myApps);
    } @catch (NSException* exception) {
        SSNotePatchException(exception, "SSUpdateTick");
    }
}

static void SSUpdateTickInner(UIViewController* myApps)
{
    if (!myApps.view.window) {
        return;
    }
    // Marker sweep: hide any marker configured after its
    // cell's layout pass, and keep captures fresh.
    Class cellClass = SSInstalledAppCellClass();
    if (cellClass) {
        for (UICollectionViewCell* cell in SSMyAppsCollectionView(myApps).visibleCells) {
            if ([cell isKindOfClass:cellClass]) {
                SSProcessCellMarker(cell);
            }
        }
    }
    if (!SSCardFeatureEnabled()) {
        // Minimal safe mode (#99): marker sweep only — no
        // sessions, no container layout, no data refresh.
        return;
    }
    // Retire sessions whose job has ended.
    for (SSUpdateSession* session in [SSActiveUpdateSessions() copy]) {
        session.ticks++;
        BOOL stillOffered = NO;
        for (SSUpdateInfo* info in SSCurrentUpdateInfos) {
            if ([info.bundleID isEqualToString:session.bundleID]) {
                stillOffered = YES;
                break;
            }
        }
        if (!stillOffered && session.ticks > 12) {
            [session finish];
            continue;
        }
        UICollectionViewCell* cell = SSFindInstalledAppCell(myApps, session.bundleID, nil);
        UIView* banner = SSCellBannerView(cell);
        if (banner) {
            BOOL rowActive = SSRowProgressActive(banner) && !SSRowProgressFailed(banner);
            if (rowActive) {
                session.inactiveTicks = 0;
            } else {
                session.inactiveTicks++;
            }
        }
        // Grace period for the pipeline to book its
        // progress, then retire once the row is idle
        // (finished or failed — the row carries the
        // failure state, the card offers retry). An
        // off-screen row never counts as idle.
        if ((session.ticks > 12 && session.inactiveTicks >= 3) || session.ticks > 3600) {
            [session finish];
        }
    }
    // Width/inset maintenance (rotation, SideStore-side
    // inset changes) and card progress.
    SSLayoutCardsContainer(myApps);

    // Catch source refreshes and completions that no
    // notification reached us about.
    static NSUInteger tickCount = 0;
    if (++tickCount % 6 == 0) {
        SSRefreshUpdateInfos(myApps, NO);
    }
}

static void SSStartUpdateTicking(UIViewController* myApps)
{
    if (objc_getAssociatedObject(myApps, kSSTickTimerKey)) {
        return;
    }
    __weak UIViewController* weakMyApps = myApps;
    NSTimer* timer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer* t) {
        if (weakMyApps) {
            SSUpdateTick(weakMyApps);
        }
    }];
    objc_setAssociatedObject(myApps, kSSTickTimerKey, timer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void SSStopUpdateTicking(UIViewController* myApps)
{
    NSTimer* timer = objc_getAssociatedObject(myApps, kSSTickTimerKey);
    [timer invalidate];
    objc_setAssociatedObject(myApps, kSSTickTimerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

/// Session kill switch rollback: stop the timer, take
/// the cards container out of the collection view, and
/// give back the top inset the cards had claimed. The
/// method hooks stay installed but become pass-through
/// (they check SSPatchSessionDisabled).
static void SSApplySessionDisable(void)
{
    @try {
        UIViewController* myApps = SSLastMyAppsViewController;
        if (!myApps) {
            return;
        }
        SSStopUpdateTicking(myApps);
        UICollectionView* collectionView = SSMyAppsCollectionView(myApps);
        UIView* container = objc_getAssociatedObject(myApps, kSSCardsContainerKey);
        NSNumber* appliedNumber = objc_getAssociatedObject(myApps, kSSAppliedCardsHeightKey);
        CGFloat appliedHeight = appliedNumber ? appliedNumber.doubleValue : 0;
        if (collectionView && appliedHeight > 0) {
            UIEdgeInsets insets = collectionView.contentInset;
            insets.top -= appliedHeight;
            collectionView.contentInset = insets;
            UIEdgeInsets indicatorInsets = collectionView.verticalScrollIndicatorInsets;
            indicatorInsets.top -= appliedHeight;
            collectionView.verticalScrollIndicatorInsets = indicatorInsets;
            objc_setAssociatedObject(myApps, kSSAppliedCardsHeightKey, @0,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [container removeFromSuperview];
        SSCardLog(@"session disable applied: timer stopped, container removed, inset restored");
    } @catch (NSException* exception) {
    }
}

static void SSInstallUpdateObservers(UIViewController* myApps)
{
    if (!SSCardFeatureEnabled()) {
        return;
    }
    if (objc_getAssociatedObject(myApps, kSSObserversKey)) {
        return;
    }
    objc_setAssociatedObject(myApps, kSSObserversKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIViewController* weakMyApps = myApps;
    [[NSNotificationCenter defaultCenter] addObserverForName:@"io.sidestore.AppManager.didFetchSource"
                                                      object:nil
                                                       queue:NSOperationQueue.mainQueue
                                                  usingBlock:^(NSNotification* note) {
        if (weakMyApps) {
            SSRefreshUpdateInfos(weakMyApps, NO);
        }
    }];
    NSManagedObjectContext* context = SSGetManagedObjectContext(myApps);
    if (context) {
        [[NSNotificationCenter defaultCenter] addObserverForName:NSManagedObjectContextObjectsDidChangeNotification
                                                          object:context
                                                           queue:NSOperationQueue.mainQueue
                                                      usingBlock:^(NSNotification* note) {
            if (weakMyApps) {
                SSRefreshUpdateInfos(weakMyApps, NO);
            }
        }];
    }
}

// MARK: Hooks

void (*SSMyApps_orig_viewDidAppear)(id self, SEL cmd, BOOL animated) = nil;
void SSMyApps_hook_viewDidAppear(id self, SEL cmd, BOOL animated)
{
    if (SSMyApps_orig_viewDidAppear) {
        SSMyApps_orig_viewDidAppear(self, cmd, animated);
    }
    @try {
        SSInstallUpdateObservers((UIViewController*)self);
        SSRefreshUpdateInfos((UIViewController*)self, NO);
        SSStartUpdateTicking((UIViewController*)self);
    } @catch (NSException* exception) {
        SSNotePatchException(exception, "viewDidAppear");
    }
}

void (*SSMyApps_orig_viewWillDisappear)(id self, SEL cmd, BOOL animated) = nil;
void SSMyApps_hook_viewWillDisappear(id self, SEL cmd, BOOL animated)
{
    if (SSMyApps_orig_viewWillDisappear) {
        SSMyApps_orig_viewWillDisappear(self, cmd, animated);
    }
    @try {
        SSStopUpdateTicking((UIViewController*)self);
    } @catch (NSException* exception) {
        SSNotePatchException(exception, "viewWillDisappear");
    }
}

void (*SSInstalledAppCell_orig_layoutSubviews)(id self, SEL cmd) = nil;
void SSInstalledAppCell_hook_layoutSubviews(id self, SEL cmd)
{
    // Original first, exactly once, outside any guard —
    // the cell's own layout must always complete.
    if (SSInstalledAppCell_orig_layoutSubviews) {
        SSInstalledAppCell_orig_layoutSubviews(self, cmd);
    }
    if (!SSPatchSessionDisabled) {
        SSProcessCellMarker((UICollectionViewCell*)self);
    }
}

void (*SSInstalledAppCell_orig_prepareForReuse)(id self, SEL cmd) = nil;
void SSInstalledAppCell_hook_prepareForReuse(id self, SEL cmd)
{
    if (SSInstalledAppCell_orig_prepareForReuse) {
        SSInstalledAppCell_orig_prepareForReuse(self, cmd);
    }
    objc_setAssociatedObject(self, kSSCapturedMarkerVersionKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

/// Install a method override on the target class itself:
/// class_addMethod first so an inherited method (e.g.
/// UIView's layoutSubviews) is never mutated in its
/// defining class; fall back to replacing the class's own
/// implementation when it defines the method. Refuses
/// to install twice — a second install would capture
/// the hook itself as the "original" and recurse.
static BOOL SSInstallMethodOverride(Class cls, SEL selector, IMP newIMP, IMP* origIMP)
{
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) {
        SSCardLog(@"override: %@ has no %@, skipped",
                  NSStringFromClass(cls), NSStringFromSelector(selector));
        return NO;
    }
    IMP currentIMP = method_getImplementation(method);
    if (currentIMP == newIMP) {
        SSCardLog(@"override: %@ %@ already installed, skipped",
                  NSStringFromClass(cls), NSStringFromSelector(selector));
        return NO;
    }
    *origIMP = currentIMP;
    const char* types = method_getTypeEncoding(method);
    if (!class_addMethod(cls, selector, newIMP, types)) {
        method_setImplementation(method, newIMP);
    }
    SSCardLog(@"override: %@ %@ installed",
              NSStringFromClass(cls), NSStringFromSelector(selector));
    return YES;
}

static void SSInstallAppsTabUpdateHooks(void)
{
    static BOOL installed = NO;
    if (installed) {
        return;
    }
    installed = YES;
    SSCardLog(@"installing Apps-tab hooks; card feature %@",
              SSCardFeatureEnabled() ? @"ENABLED" : @"disabled (safe mode)");
    Class myAppsClass = NSClassFromString(@"MyAppsViewController");
    if (!myAppsClass) {
        myAppsClass = NSClassFromString(@"SideStore.MyAppsViewController");
    }
    if (myAppsClass) {
        IMP orig = NULL;
        if (SSInstallMethodOverride(myAppsClass, @selector(viewDidAppear:),
                                    (IMP)SSMyApps_hook_viewDidAppear, &orig)) {
            SSMyApps_orig_viewDidAppear = (void (*)(id, SEL, BOOL))orig;
        }
        orig = NULL;
        if (SSInstallMethodOverride(myAppsClass, @selector(viewWillDisappear:),
                                    (IMP)SSMyApps_hook_viewWillDisappear, &orig)) {
            SSMyApps_orig_viewWillDisappear = (void (*)(id, SEL, BOOL))orig;
        }
    } else {
        SSCardLog(@"install: MyAppsViewController class not found");
    }
    Class cellClass = SSInstalledAppCellClass();
    if (cellClass) {
        IMP orig = NULL;
        if (SSInstallMethodOverride(cellClass, @selector(layoutSubviews),
                                    (IMP)SSInstalledAppCell_hook_layoutSubviews, &orig)) {
            SSInstalledAppCell_orig_layoutSubviews = (void (*)(id, SEL))orig;
        }
        orig = NULL;
        if (SSInstallMethodOverride(cellClass, @selector(prepareForReuse),
                                    (IMP)SSInstalledAppCell_hook_prepareForReuse, &orig)) {
            SSInstalledAppCell_orig_prepareForReuse = (void (*)(id, SEL))orig;
        }
    } else {
        SSCardLog(@"install: InstalledAppCollectionViewCell class not found");
    }
}

/// Called from the MyApps viewDidLoad hook: set up the
/// cards container and do a first data pass once the
/// page's own data sources are up.
static void SSSetupAppsTabUpdateCards(UIViewController* myApps)
{
    @try {
        SSCardLog(@"setup: card feature %@",
                  SSCardFeatureEnabled() ? @"ENABLED" : @"disabled (safe mode)");
        SSEnsureCardsContainer(myApps);
        SSInstallUpdateObservers(myApps);
        __weak UIViewController* weakMyApps = myApps;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakMyApps) {
                SSRefreshUpdateInfos(weakMyApps, NO);
            }
        });
    } @catch (NSException* exception) {
        SSNotePatchException(exception, "SSSetupAppsTabUpdateCards");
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

        // Apps tab: Classic-style update cards at the top
        // (see SSInstallAppsTabUpdateHooks).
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
