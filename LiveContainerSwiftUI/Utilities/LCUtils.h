#import <Foundation/Foundation.h>
#import "LCMachOUtils.h"
#import "utils.h"
@import UIKit;

typedef NS_ENUM(NSInteger, Store){
    SideStore = 0,
    AltStore = 1,
    ADP = 2,
    Unknown = -1
};

int dyld_get_program_sdk_version(void);
uint32_t dyld_get_sdk_version(const struct mach_header* mh);

@interface PKZipArchiver : NSObject

- (NSData *)zippedDataForURL:(NSURL *)url;

@end

@interface UIDevice(private)
@property(readonly) NSString* buildVersion;
@end

@interface LCUtils : NSObject

+ (void)validateJITLessSetupWithCompletionHandler:(void (^)(BOOL success, NSError *error))completionHandler;
+ (NSURL *)archiveIPAWithBundleName:(NSString*)newBundleName includingExtraInfoDict:(NSDictionary *)extraInfoDict error:(NSError **)error;
+ (NSData *)certificateData;
+ (void)launchMultitaskGuestApp:(NSString *)displayName completionHandler:(void (^)(NSNumber *pid, NSError *error))completionHandler API_AVAILABLE(ios(16.0));


+ (NSProgress *)signAppBundleWithURL:(NSURL *)path completionHandler:(void (^)(BOOL success, NSError *error))completionHandler;
+ (NSProgress *)signFilesWithURLs:(NSArray<NSURL*>*)urls completionHandler:(void (^)(BOOL success, NSError *error))completionHandler;
/// Verifies every Mach-O in the bundle carries an
/// intact signature from the signing certificate's
/// team, signing any that don't, then verifies
/// again. Success means the whole bundle is safe
/// to launch; failure names the offending file.
+ (void)verifyAndRepairAppBundleWithURL:(NSURL *)url progressHandler:(nullable void (^)(NSProgress * _Nullable progress))progressHandler completionHandler:(void (^)(BOOL success, NSError * _Nullable error))completionHandler;
+ (NSString*)getCertTeamIdWithKeyData:(NSData*)keyData password:(NSString*)password;
+ (void)validateCertificateWithCompletionHandler:(void(^)(int status, NSDate *expirationDate, NSString *organizationalUnitName, NSString *error))completionHandler;

+ (BOOL)isTXMScriptRequired;
+ (NSString *)base64EncodedUniversalJITScript;

+ (BOOL)isAppGroupAltStoreLike;
+ (Store)store;
+ (NSString *)appUrlScheme;
+ (NSString *)getVersionInfo;
+ (NSString *)liveProcessBundleIdentifier;
+ (NSData*)bookmarkForURL:(NSURL*) url;
@end

@interface NSUserDefaults(LiveContainer)
+ (bool)sideStoreExist;
@end

typedef NS_ENUM(NSInteger, GeneratedIconStyle){
    Original = -1,
    Light = 0,
    Dark = 1
};

@interface UIImage(LiveContainer)
+ (instancetype)generateIconForBundleURL:(NSURL*)url style:(GeneratedIconStyle)style hasBorder:(BOOL)hasBorder;
// The bundle's own icon artwork with only the system
// squircle corner applied; IconServices only as fallback.
+ (instancetype)rawIconForBundleURL:(NSURL*)url isDarkIcon:(BOOL)isDarkIcon;
@end
// Applies the standard iOS squircle corner to full-bleed
// square art; art with its own rounded alpha shape passes
// through untouched.
UIImage * _Nonnull LCIconSystemCornerImage(UIImage * _Nullable image);
// A CGImage-backed bitmap of the image, redrawing
// vector/CIImage-backed art (asset-catalog renditions
// can carry no CGImage until drawn). nil when the
// image cannot be rendered at all. Every icon handed
// to the UI must pass through here: SwiftUI/UIKit
// throw "Need an imageRef" for images without one.
UIImage * _Nullable LCIconBitmapImage(UIImage * _Nullable image);
// Posted on the main queue after an icon finishes its
// background generation and lands in the caches.
// userInfo: @"bundlePath" (NSString), @"dark" (NSNumber).
extern NSNotificationName const LCAppIconDidGenerateNotification;
// Neutral stand-in shown while a guest's icon is still
// being generated in the background.
UIImage * _Nonnull LCIconPlaceholderImage(void);
BOOL saveCGImage(CGImageRef image, NSURL *url);
CGImageRef loadCGImageFromURL(NSURL *url);
NSNumber *LCGetDefaultClassicMode(NSURL *appURL);
