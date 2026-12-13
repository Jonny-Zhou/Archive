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
///    New text below). The cards live in section 0's header
///    supplementary view — that section is permanently empty
///    in this SideStore fork (its header size is .zero), so
///    hosting the cards there needs no data-source surgery
///    and cannot disturb the composite data source's section
///    mapping. When no update is available the header is
///    zero-height again and the page is stock.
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
///    are offered, as in Classic.
///
/// Update data comes from Core Data (InstalledApp.hasUpdate
/// + storeApp.latestVersion) reached through the page's
/// own fetched-results controller; if that path ever
/// breaks, the cards fall back to what the visible rows
/// themselves report (captured marker version, icon,
/// tint), minus the What's New text.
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

/// The inline update marker is a horizontal stack (red dot
/// + label) added directly to the cell in awakeFromNib.
/// Find it by its label text so a rename of the Swift
/// property cannot break us.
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

static NSManagedObjectContext* SSGetManagedObjectContext(UIViewController* myApps)
{
    // MyApps -> activeAppsDataSource -> fetchedResultsController
    id dataSource = SSGetPropertyObject(myApps, @"activeAppsDataSource");
    id frc = SSGetPropertyObject(dataSource, @"fetchedResultsController");
    NSManagedObjectContext* context = SSKVCValue(frc, @"managedObjectContext");
    if ([context isKindOfClass:NSManagedObjectContext.class]) {
        return context;
    }
    // MyApps -> composite dataSource -> children
    id composite = SSGetPropertyObject(myApps, @"dataSource");
    NSArray* children = SSGetPropertyObject(composite, @"dataSources");
    if ([children isKindOfClass:NSArray.class]) {
        for (id child in children) {
            id childFRC = SSGetPropertyObject(child, @"fetchedResultsController");
            context = SSKVCValue(childFRC, @"managedObjectContext");
            if ([context isKindOfClass:NSManagedObjectContext.class]) {
                return context;
            }
        }
    }
    // Any visible row's storeApp would do, but rows do not
    // link back to their managed objects; give up soft.
    return nil;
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
        NSNumber* hasUpdate = SSKVCValue(installedApp, @"hasUpdate");
        if (![hasUpdate boolValue]) {
            continue;
        }
        id storeApp = SSKVCValue(installedApp, @"storeApp");
        id latestVersion = SSKVCValue(storeApp, @"latestVersion");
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

static const void* kSSCapturedMarkerVersionKey = &kSSCapturedMarkerVersionKey;

/// Fallback when Core Data is unreachable: build the list
/// from what visible rows report (the marker version the
/// setUpdateMarker hook captured, the row's icon/tint).
/// No What's New text on this path.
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
        info.tintColor = cell.tintColor ?: UIColor.systemBlueColor;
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

@interface SSUpdatesHeaderView : UICollectionReusableView
@property (nonatomic, copy) void (^onCapsuleTap)(SSUpdateInfo* info);
@property (nonatomic, copy) void (^onCardTap)(SSUpdateInfo* info);
- (void)configureWithInfos:(NSArray<SSUpdateInfo*>*)infos
               updateTitle:(NSString*)updateTitle
            versionTitleFor:(NSString* (^)(SSUpdateInfo* info))versionTitleFor
                     width:(CGFloat)width
               marginLeft:(CGFloat)marginLeft
              marginRight:(CGFloat)marginRight;
- (SSUpdateCardView*)cardForBundleID:(NSString*)bundleID;
@end

@implementation SSUpdatesHeaderView {
    NSMutableDictionary<NSString*, SSUpdateCardView*>* _cardsByBundleID;
    NSString* _configuredSignature;
    CGFloat _configuredWidth;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _cardsByBundleID = [NSMutableDictionary dictionary];
    }
    return self;
}

- (SSUpdateCardView*)cardForBundleID:(NSString*)bundleID
{
    return _cardsByBundleID[bundleID];
}

- (void)configureWithInfos:(NSArray<SSUpdateInfo*>*)infos
               updateTitle:(NSString*)updateTitle
            versionTitleFor:(NSString* (^)(SSUpdateInfo* info))versionTitleFor
                     width:(CGFloat)width
               marginLeft:(CGFloat)marginLeft
              marginRight:(CGFloat)marginRight
{
    NSString* signature = SSUpdateSignatureForInfos(infos);
    BOOL rebuild = ![signature isEqualToString:_configuredSignature] || fabs(width - _configuredWidth) > 0.5;
    _configuredSignature = signature;
    _configuredWidth = width;
    if (!rebuild) {
        return;
    }

    for (SSUpdateCardView* card in _cardsByBundleID.allValues) {
        [card removeFromSuperview];
    }
    [_cardsByBundleID removeAllObjects];

    CGFloat cardWidth = width - marginLeft - marginRight;
    CGFloat y = 12;
    for (SSUpdateInfo* info in infos) {
        SSUpdateCardView* card = [SSUpdateCardView new];
        CGFloat height = SSUpdateCardHeight(info, cardWidth);
        card.frame = CGRectMake(marginLeft, y, cardWidth, height);
        card.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        [card configureWithInfo:info updateTitle:updateTitle versionTitle:versionTitleFor(info)];
        __weak typeof(self) weakSelf = self;
        card.onCapsuleTap = ^(SSUpdateInfo* tappedInfo) {
            if (weakSelf.onCapsuleTap) {
                weakSelf.onCapsuleTap(tappedInfo);
            }
        };
        card.onCardTap = ^(SSUpdateInfo* tappedInfo) {
            if (weakSelf.onCardTap) {
                weakSelf.onCardTap(tappedInfo);
            }
        };
        [self addSubview:card];
        if (info.bundleID.length) {
            _cardsByBundleID[info.bundleID] = card;
        }
        y += height + 12;
    }
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    _configuredSignature = nil;
}

@end

static CGFloat SSUpdatesHeaderHeight(UIViewController* myApps)
{
    if (!SSCurrentUpdateInfos.count) {
        return 0;
    }
    UICollectionView* collectionView = SSMyAppsCollectionView(myApps);
    CGFloat width = CGRectGetWidth(collectionView.bounds);
    CGFloat marginLeft = myApps.view.layoutMargins.left;
    CGFloat marginRight = myApps.view.layoutMargins.right;
    CGFloat cardWidth = width - marginLeft - marginRight;
    CGFloat height = 12;
    for (SSUpdateInfo* info in SSCurrentUpdateInfos) {
        height += SSUpdateCardHeight(info, cardWidth) + 12;
    }
    return height - 8;
}

static SSUpdatesHeaderView* SSVisibleUpdatesHeader(UIViewController* myApps)
{
    UICollectionView* collectionView = SSMyAppsCollectionView(myApps);
    UICollectionReusableView* header = [collectionView supplementaryViewForElementKind:UICollectionElementKindSectionHeader
                                                                           atIndexPath:[NSIndexPath indexPathForItem:0 inSection:0]];
    return [header isKindOfClass:SSUpdatesHeaderView.class] ? (SSUpdatesHeaderView*)header : nil;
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
        [[SSVisibleUpdatesHeader(myApps) cardForBundleID:info.bundleID] setIconImage:cached];
        return;
    }
    // The Active row already holds the icon when visible.
    UICollectionViewCell* cell = SSFindInstalledAppCell(myApps, info.bundleID, info.name);
    UIImageView* iconView = SSKVCValue(SSCellBannerView(cell), @"iconImageView");
    if ([iconView isKindOfClass:UIImageView.class] && iconView.image) {
        [SSIconCache setObject:iconView.image forKey:info.bundleID];
        [[SSVisibleUpdatesHeader(myApps) cardForBundleID:info.bundleID] setIconImage:iconView.image];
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
            [[SSVisibleUpdatesHeader(weakMyApps) cardForBundleID:bundleID] setIconImage:image];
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
static void SSUpdateCardStates(UIViewController* myApps);
static void SSConfigureUpdatesHeader(SSUpdatesHeaderView* header, UIViewController* myApps);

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
    SSUpdatesHeaderView* header = SSVisibleUpdatesHeader(myApps);
    if (!header) {
        return;
    }
    // Rotation/resize: rebuild card frames for the new width.
    static const void* kSSHeaderWidthKey = &kSSHeaderWidthKey;
    CGFloat width = CGRectGetWidth(header.bounds);
    NSNumber* lastWidth = objc_getAssociatedObject(header, kSSHeaderWidthKey);
    if (width > 0 && (!lastWidth || fabs(lastWidth.doubleValue - width) > 0.5)) {
        objc_setAssociatedObject(header, kSSHeaderWidthKey, @(width), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (lastWidth) {
            SSConfigureUpdatesHeader(header, myApps);
            return;
        }
    }
    NSString* updateTitle = SSLocalizedString(myApps, @"Update");
    for (SSUpdateInfo* info in SSCurrentUpdateInfos) {
        SSUpdateCardView* card = [header cardForBundleID:info.bundleID];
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
    if (!myApps || !SSMyAppsCollectionView(myApps)) {
        return;
    }
    NSArray<SSUpdateInfo*>* infos = SSFetchUpdateInfos(myApps);
    if (!infos) {
        infos = SSFallbackUpdateInfos(myApps);
    }
    NSString* signature = SSUpdateSignatureForInfos(infos);
    BOOL changed = ![signature isEqualToString:SSCurrentUpdateSignature];
    SSCurrentUpdateInfos = infos;
    SSCurrentUpdateSignature = signature;

    if (changed || forceReload) {
        UICollectionView* collectionView = SSMyAppsCollectionView(myApps);
        @try {
            [collectionView reloadSections:[NSIndexSet indexSetWithIndex:0]];
        } @catch (NSException* exception) {
            [collectionView reloadData];
        }
        [collectionView.collectionViewLayout invalidateLayout];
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
    if (!myApps.view.window) {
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
    SSUpdateCardStates(myApps);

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

static void SSInstallUpdateObservers(UIViewController* myApps)
{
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

static NSString* SSVersionTitleForInfo(UIViewController* myApps, SSUpdateInfo* info)
{
    NSString* format = SSLocalizedString(myApps, @"Version %@");
    return [NSString stringWithFormat:format, info.versionText];
}

static void SSConfigureUpdatesHeader(SSUpdatesHeaderView* header, UIViewController* myApps)
{
    UICollectionView* collectionView = SSMyAppsCollectionView(myApps);
    __weak UIViewController* weakMyApps = myApps;
    header.onCapsuleTap = ^(SSUpdateInfo* info) {
        SSStartUpdateForInfo(info, weakMyApps);
    };
    header.onCardTap = ^(SSUpdateInfo* info) {
        SSOpenDetailForInfo(info, weakMyApps);
    };
    [header configureWithInfos:SSCurrentUpdateInfos ?: @[]
                   updateTitle:SSLocalizedString(myApps, @"Update")
                versionTitleFor:^NSString*(SSUpdateInfo* info) {
        return SSVersionTitleForInfo(weakMyApps, info);
    }
                         width:CGRectGetWidth(collectionView.bounds)
                   marginLeft:myApps.view.layoutMargins.left
                  marginRight:myApps.view.layoutMargins.right];
    NSString* updateTitle = SSLocalizedString(myApps, @"Update");
    for (SSUpdateInfo* info in SSCurrentUpdateInfos) {
        SSLoadIconForInfo(info, myApps);
        SSUpdateCardView* card = [header cardForBundleID:info.bundleID];
        if (card) {
            UIImage* icon = info.bundleID.length ? [SSIconCache objectForKey:info.bundleID] : nil;
            [card setIconImage:icon];
            SSApplyCardState(card, info, myApps, updateTitle);
        }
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
    }
}

CGSize (*SSMyApps_orig_referenceSizeForHeader)(id self, SEL cmd, UICollectionView* cv, UICollectionViewLayout* layout, NSInteger section) = nil;
CGSize SSMyApps_hook_referenceSizeForHeader(id self, SEL cmd, UICollectionView* cv, UICollectionViewLayout* layout, NSInteger section)
{
    if (section == 0 && SSCurrentUpdateInfos.count) {
        @try {
            return CGSizeMake(CGRectGetWidth(cv.bounds), SSUpdatesHeaderHeight((UIViewController*)self));
        } @catch (NSException* exception) {
        }
    }
    if (SSMyApps_orig_referenceSizeForHeader) {
        return SSMyApps_orig_referenceSizeForHeader(self, cmd, cv, layout, section);
    }
    return CGSizeZero;
}

UICollectionReusableView* (*SSMyApps_orig_viewForSupplementary)(id self, SEL cmd, UICollectionView* cv, NSString* kind, NSIndexPath* indexPath) = nil;
UICollectionReusableView* SSMyApps_hook_viewForSupplementary(id self, SEL cmd, UICollectionView* cv, NSString* kind, NSIndexPath* indexPath)
{
    if (indexPath.section == 0 &&
        [kind isEqualToString:UICollectionElementKindSectionHeader] &&
        SSCurrentUpdateInfos.count) {
        @try {
            SSUpdatesHeaderView* header = [cv dequeueReusableSupplementaryViewOfKind:kind
                                                                    withReuseIdentifier:@"SSUpdatesHeader"
                                                                           forIndexPath:indexPath];
            SSConfigureUpdatesHeader(header, (UIViewController*)self);
            return header;
        } @catch (NSException* exception) {
        }
    }
    if (SSMyApps_orig_viewForSupplementary) {
        return SSMyApps_orig_viewForSupplementary(self, cmd, cv, kind, indexPath);
    }
    return [UICollectionReusableView new];
}

/// Suppress the fork's inline row marker: capture the
/// version it would have shown (the fallback data path
/// reads it), then let the original run with nil so the
/// row stays stock.
void (*SSInstalledAppCell_orig_setUpdateMarker)(id self, SEL cmd, NSString* version) = nil;
void SSInstalledAppCell_hook_setUpdateMarker(id self, SEL cmd, NSString* version)
{
    objc_setAssociatedObject(self, kSSCapturedMarkerVersionKey, version, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (SSInstalledAppCell_orig_setUpdateMarker) {
        SSInstalledAppCell_orig_setUpdateMarker(self, cmd, nil);
    }
}

void (*SSInstalledAppCell_orig_layoutSubviews)(id self, SEL cmd) = nil;
void SSInstalledAppCell_hook_layoutSubviews(id self, SEL cmd)
{
    if (SSInstalledAppCell_orig_layoutSubviews) {
        SSInstalledAppCell_orig_layoutSubviews(self, cmd);
    }
    @try {
        // Belt and braces: if the marker hook ever misses
        // (selector renamed), still keep the row stock.
        UIStackView* marker = SSFindUpdateMarker((UIView*)self, 0);
        if (marker && !marker.hidden) {
            marker.hidden = YES;
        }
    } @catch (NSException* exception) {
    }
}

static void SSInstallAppsTabUpdateHooks(void)
{
    Class myAppsClass = NSClassFromString(@"MyAppsViewController");
    if (myAppsClass) {
        Method appearMethod = class_getInstanceMethod(myAppsClass, @selector(viewDidAppear:));
        if (appearMethod) {
            SSMyApps_orig_viewDidAppear =
                (void (*)(id, SEL, BOOL))method_getImplementation(appearMethod);
            method_setImplementation(appearMethod, (IMP)SSMyApps_hook_viewDidAppear);
        }
        Method disappearMethod = class_getInstanceMethod(myAppsClass, @selector(viewWillDisappear:));
        if (disappearMethod) {
            SSMyApps_orig_viewWillDisappear =
                (void (*)(id, SEL, BOOL))method_getImplementation(disappearMethod);
            method_setImplementation(disappearMethod, (IMP)SSMyApps_hook_viewWillDisappear);
        }
        Method headerSizeMethod = class_getInstanceMethod(myAppsClass,
            @selector(collectionView:layout:referenceSizeForHeaderInSection:));
        if (headerSizeMethod) {
            SSMyApps_orig_referenceSizeForHeader =
                (CGSize (*)(id, SEL, UICollectionView*, UICollectionViewLayout*, NSInteger))method_getImplementation(headerSizeMethod);
            method_setImplementation(headerSizeMethod, (IMP)SSMyApps_hook_referenceSizeForHeader);
        }
        Method supplementaryMethod = class_getInstanceMethod(myAppsClass,
            @selector(collectionView:viewForSupplementaryElementOfKind:atIndexPath:));
        if (supplementaryMethod) {
            SSMyApps_orig_viewForSupplementary =
                (UICollectionReusableView* (*)(id, SEL, UICollectionView*, NSString*, NSIndexPath*))method_getImplementation(supplementaryMethod);
            method_setImplementation(supplementaryMethod, (IMP)SSMyApps_hook_viewForSupplementary);
        }
    }
    Class cellClass = SSInstalledAppCellClass();
    if (cellClass) {
        SEL markerSelector = NSSelectorFromString(@"setUpdateMarkerWithVersion:");
        Method markerMethod = class_getInstanceMethod(cellClass, markerSelector);
        if (markerMethod) {
            SSInstalledAppCell_orig_setUpdateMarker =
                (void (*)(id, SEL, NSString*))method_getImplementation(markerMethod);
            method_setImplementation(markerMethod, (IMP)SSInstalledAppCell_hook_setUpdateMarker);
        }
        Method layoutMethod = class_getInstanceMethod(cellClass, @selector(layoutSubviews));
        if (layoutMethod) {
            SSInstalledAppCell_orig_layoutSubviews =
                (void (*)(id, SEL))method_getImplementation(layoutMethod);
            method_setImplementation(layoutMethod, (IMP)SSInstalledAppCell_hook_layoutSubviews);
        }
    }
}

/// Called from the MyApps viewDidLoad hook: register the
/// updates header and do a first data pass once the page's
/// own data sources are up.
static void SSSetupAppsTabUpdateCards(UIViewController* myApps)
{
    @try {
        UICollectionView* collectionView = SSMyAppsCollectionView(myApps);
        [collectionView registerClass:SSUpdatesHeaderView.class
            forSupplementaryViewOfKind:UICollectionElementKindSectionHeader
                   withReuseIdentifier:@"SSUpdatesHeader"];
        SSInstallUpdateObservers(myApps);
        __weak UIViewController* weakMyApps = myApps;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakMyApps) {
                SSRefreshUpdateInfos(weakMyApps, NO);
            }
        });
    } @catch (NSException* exception) {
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
