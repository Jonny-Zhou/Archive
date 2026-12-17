@import CommonCrypto;
@import MachO;

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "LCAppInfo.h"
#import "LCUtils.h"
#import "../codesign/CodeSigner.h"
#import "../../LiveContainer/LCSharedUtils.h"
#import "../../LiveContainer/Localization.h"


@interface LCAppInfo () {
    // Unarchived banner colors, memoized: the
    // getters below used to run NSKeyedUnarchiver
    // on every banner update. Invalidated by the
    // setters (clearIconCache goes through them).
    UIColor *_memoizedColor;
    UIColor *_memoizedColorDark;
}
- (bool)applyGameModePlistKeys;
@end

/// Clears the crash-during-signing markers: the
/// flag and the bundle it was signing, so the next
/// launch can verify that bundle instead of
/// declaring it corrupted sight unseen.
static void LCClearSigningInProgress(void) {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SigningInProgress"];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SigningInProgressApp"];
}

NSNotificationName const LCAppIconDidGenerateNotification = @"LCAppIconDidGenerateNotification";

// Icon generation runs on one serial background
// queue: extracting a guest's raw bundle artwork
// parses its asset catalog, and doing that for
// every guest synchronously on the App tab's
// first render is what made .31 die on launch.
// The set dedupes in-flight generations per
// bundle + appearance.
static dispatch_queue_t LCIconGenerationQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.kdt.livecontainer.icon-generation", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static NSMutableSet<NSString*>* LCIconGenerationsInFlight(void) {
    static NSMutableSet<NSString*>* inFlight;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inFlight = [NSMutableSet new];
    });
    return inFlight;
}

@implementation LCAppInfo

- (instancetype)initWithBundlePath:(NSString*)bundlePath {
    self = [super init];
    self.isShared = false;
	if(self) {
        _bundlePath = bundlePath;
        _infoPlist = [NSMutableDictionary dictionaryWithContentsOfFile:[NSString stringWithFormat:@"%@/Info.plist", bundlePath]];
        _info = [NSMutableDictionary dictionaryWithContentsOfFile:[NSString stringWithFormat:@"%@/LCAppInfo.plist", bundlePath]];
        if(!_info) {
            _info = [[NSMutableDictionary alloc] init];
        }
        if(!_infoPlist) {
            _infoPlist = [[NSMutableDictionary alloc] init];
        }
        
        // migrate old appInfo
        if(_infoPlist[@"LCPatchRevision"] && [_info count] == 0) {
            NSArray* lcAppInfoKeys = @[
                @"LCPatchRevision",
                @"LCOrignalBundleIdentifier",
                @"LCDataUUID",
                @"LCTweakFolder",
                @"LCJITLessSignID",
                @"LCSelectedLanguage",
                @"LCExpirationDate",
                @"LCTeamId",
                @"isJITNeeded",
                @"isLocked",
                @"isHidden",
                @"doUseLCBundleId",
                @"doSymlinkInbox",
                @"bypassAssertBarrierOnQueue",
                @"signer",
                @"LCOrientationLock",
                @"cachedColor",
                @"LCContainers",
                @"hideLiveContainer",
                @"jitLaunchScriptJs"
            ];
            for(NSString* key in lcAppInfoKeys) {
                _info[key] = _infoPlist[key];
                [_infoPlist removeObjectForKey:key];
            }
            [_infoPlist writeBinToFile:[NSString stringWithFormat:@"%@/Info.plist", bundlePath] atomically:YES];
            [self save];
        }
        
        // fix bundle id and execName if crash when signing
        if (_infoPlist[@"LCBundleIdentifier"]) {
            _infoPlist[@"CFBundleExecutable"] = _infoPlist[@"LCBundleExecutable"];
            _infoPlist[@"CFBundleIdentifier"] = _infoPlist[@"LCBundleIdentifier"];
            [_infoPlist removeObjectForKey:@"LCBundleExecutable"];
            [_infoPlist removeObjectForKey:@"LCBundleIdentifier"];
            [_infoPlist writeBinToFile:[NSString stringWithFormat:@"%@/Info.plist", bundlePath] atomically:YES];
        }

        // Materialize default-ON guest fixes into LCAppInfo.plist.
        // The guest bootstrap (LCBootstrap) reads the plist file
        // directly into guestAppInfo and TweakLoader checks the raw
        // keys, so an absent key would read NO guest-side even
        // though the getters above default to YES. Writing the
        // defaults here (explicit stored values untouched) makes
        // UI state and guest behavior agree.
        bool defaultsMaterialized = false;
        if(_info[@"fixFilePickerNew"] == nil) {
            _info[@"fixFilePickerNew"] = @YES;
            defaultsMaterialized = true;
        }
        if(_info[@"fixLocalNotification"] == nil) {
            _info[@"fixLocalNotification"] = @YES;
            defaultsMaterialized = true;
        }
        if(defaultsMaterialized) {
            [self save];
        }

        _autoSaveDisabled = false;
    }
    return self;
}

- (void)setBundlePath:(NSString*)newBundlePath {
    _bundlePath = newBundlePath;
}

- (NSMutableArray<NSString *>*)urlSchemes {
    // find all url schemes
    NSMutableArray* urlSchemes = [[NSMutableArray alloc] init];
    int nowSchemeCount = 0;
    if (_infoPlist[@"CFBundleURLTypes"]) {
        NSMutableArray* urlTypes = _infoPlist[@"CFBundleURLTypes"];

        for(int i = 0; i < [urlTypes count]; ++i) {
            NSMutableDictionary* nowUrlType = [urlTypes objectAtIndex:i];
            if (!nowUrlType[@"CFBundleURLSchemes"]){
                continue;
            }
            NSMutableArray *schemes = nowUrlType[@"CFBundleURLSchemes"];
            for(int j = 0; j < [schemes count]; ++j) {
                [urlSchemes insertObject:[schemes objectAtIndex:j] atIndex:nowSchemeCount];
                ++nowSchemeCount;
            }
        }
    }
    
    return urlSchemes;
}

- (NSString*)displayName {
    if (_infoPlist[@"CFBundleDisplayName"]) {
        return _infoPlist[@"CFBundleDisplayName"];
    } else if (_infoPlist[@"CFBundleName"]) {
        return _infoPlist[@"CFBundleName"];
    } else if (_infoPlist[@"CFBundleExecutable"]) {
        return _infoPlist[@"CFBundleExecutable"];
    } else {
        return @"lc.appInfo.corrupted".loc;
    }
}

- (NSString*)version {
    NSString* version = _infoPlist[@"CFBundleShortVersionString"];
    if (!version) {
        version = _infoPlist[@"CFBundleVersion"];
    }
    if(version) {
        return version;
    } else {
        return @"lc.common.unknown".loc;
    }
}

- (NSString*)bundleIdentifier {
    NSString* ans = nil;
    if([self doUseLCBundleId]) {
        ans = _info[@"LCOrignalBundleIdentifier"];
    } else {
        ans = _infoPlist[@"CFBundleIdentifier"];
    }
    if(ans) {
        return ans;
    } else {
        return @"Unknown";
    }
}

- (NSString*)dataUUID {
    return _info[@"LCDataUUID"];
}

- (NSString*)tweakFolder {
    return _info[@"LCTweakFolder"];
}

- (void)setDataUUID:(NSString *)uuid {
    _info[@"LCDataUUID"] = uuid;
    [self save];
}

- (void)setTweakFolder:(NSString *)tweakFolder {
    _info[@"LCTweakFolder"] = tweakFolder;
    [self save];
}

- (NSString*)selectedLanguage {
    return _info[@"LCSelectedLanguage"];
}

- (void)setSelectedLanguage:(NSString *)selectedLanguage {
    if([selectedLanguage isEqualToString: @""]) {
        _info[@"LCSelectedLanguage"] = nil;
    } else {
        _info[@"LCSelectedLanguage"] = selectedLanguage;
    }
    
    [self save];
}

- (NSString*)bundlePath {
    return _bundlePath;
}

- (NSMutableDictionary*)info {
    return _info;
}

// Alternate icon chosen inside the guest app. The guest-side hook
// stores the chosen icon as LCAltIcon.png in the guest bundle; when
// present it takes the place of the generated primary icon.
- (UIImage*)selectedAlternateIconWithBorder:(BOOL)hasBorder {
    NSString* path = [_bundlePath stringByAppendingPathComponent:@"LCAltIcon.png"];
    UIImage* image = [UIImage imageWithContentsOfFile:path];
    if(!image || !hasBorder) {
        return LCIconBitmapImage(image);
    }
    // Only the system squircle corner; the alternate icon
    // file is the guest's own raw artwork.
    return LCIconSystemCornerImage(image);
}

- (UIImage*)iconIsDarkIcon:(BOOL)isDarkIcon {
    // Cache-first and never blocking: memory, then
    // the V3 disk cache. A miss schedules background
    // generation and answers with an interim image
    // (the previous cache generation when one is
    // still on disk, else a placeholder) — icon
    // extraction parses the guest's asset catalog
    // and must stay off the launch path entirely.
    @synchronized(self) {
        if(_cachedIcon && !isDarkIcon) {
            return _cachedIcon;
        } else if (_cachedIconDark && isDarkIcon) {
            return _cachedIconDark;
        }
    }

    // V3 cache: V2 icons are IconServices renderings whose
    // inset artwork and baked shadow margin read as a dark
    // ring; V3 is the bundle's own raw artwork with only
    // the system corner. Legacy files are dropped only
    // once their V3 replacement exists (background
    // completion below), so an upgraded install keeps
    // showing real icons while V3 fills in.
    NSString* cachedIconPath = [_bundlePath stringByAppendingPathComponent:isDarkIcon ? @"LCAppIconDarkV3.png" : @"LCAppIconLightV3.png"];
    UIImage* uiIcon = [self lcIconFromDiskCacheAtPath:cachedIconPath];
    if(uiIcon) {
        @synchronized(self) {
            if(isDarkIcon) {
                _cachedIconDark = uiIcon;
            } else {
                _cachedIcon = uiIcon;
            }
        }
        return uiIcon;
    }

    [self lcScheduleIconGenerationDark:isDarkIcon];

    // Interim: the older cache generations still on
    // disk read fine; only a guest with no cache at
    // all gets the placeholder.
    for(NSString* legacyName in @[isDarkIcon ? @"LCAppIconDarkV2.png" : @"LCAppIconLightV2.png",
                                   isDarkIcon ? @"LCAppIconDark.png" : @"LCAppIconLight.png"]) {
        uiIcon = [self lcIconFromDiskCacheAtPath:[_bundlePath stringByAppendingPathComponent:legacyName]];
        if(uiIcon) return uiIcon;
    }
    return LCIconPlaceholderImage();
}

- (UIImage*)lcIconFromDiskCacheAtPath:(NSString*)path {
    if(![NSFileManager.defaultManager fileExistsAtPath:path]) return nil;
    CGImageRef imageRef = loadCGImageFromURL([NSURL fileURLWithPath:path]);
    if(!imageRef) return nil;
    UIImage* image = [UIImage imageWithCGImage:imageRef];
    CFRelease(imageRef);
    return image;
}

- (void)lcScheduleIconGenerationDark:(BOOL)isDarkIcon {
    NSString* key = [NSString stringWithFormat:@"%@|%d", _bundlePath, isDarkIcon];
    NSMutableSet<NSString*>* inFlight = LCIconGenerationsInFlight();
    @synchronized(inFlight) {
        if([inFlight containsObject:key]) return;
        [inFlight addObject:key];
    }
    NSString* bundlePath = _bundlePath;
    __weak LCAppInfo* weakSelf = self;
    dispatch_async(LCIconGenerationQueue(), ^{
        UIImage* generated = nil;
        @try {
            generated = [weakSelf selectedAlternateIconWithBorder:YES];
            if(!generated) {
                generated = [UIImage rawIconForBundleURL:[NSURL fileURLWithPath:bundlePath] isDarkIcon:isDarkIcon];
            }
        } @catch(NSException* e) {
            NSLog(@"LCIcon generate: %@ dark=%d exception %@", bundlePath.lastPathComponent, isDarkIcon, e.name);
            generated = nil;
        }
        @synchronized(inFlight) {
            [inFlight removeObject:key];
        }
        // Nothing without an imageRef may enter the
        // caches or reach the UI (SwiftUI throws
        // "Need an imageRef" for vector-backed art).
        generated = LCIconBitmapImage(generated);
        if(!generated) {
            NSLog(@"LCIcon generate: %@ dark=%d produced nothing, interim icon stays", bundlePath.lastPathComponent, isDarkIcon);
            return;
        }
        NSString* cachedIconPath = [bundlePath stringByAppendingPathComponent:isDarkIcon ? @"LCAppIconDarkV3.png" : @"LCAppIconLightV3.png"];
        if(!saveCGImage(generated.CGImage, [NSURL fileURLWithPath:cachedIconPath])) {
            NSLog(@"LCIcon generate: %@ dark=%d cache write failed", bundlePath.lastPathComponent, isDarkIcon);
        }
        // The V3 replacement exists now; the older
        // cache generations can go.
        for(NSString* legacyName in @[@"LCAppIconLight.png", @"LCAppIconDark.png", @"LCAppIconLightV2.png", @"LCAppIconDarkV2.png"]) {
            [NSFileManager.defaultManager removeItemAtPath:[bundlePath stringByAppendingPathComponent:legacyName] error:nil];
        }
        NSLog(@"LCIcon generate: %@ dark=%d done", bundlePath.lastPathComponent, isDarkIcon);
        dispatch_async(dispatch_get_main_queue(), ^{
            LCAppInfo* strongSelf = weakSelf;
            if(strongSelf) {
                @synchronized(strongSelf) {
                    if(isDarkIcon) {
                        strongSelf->_cachedIconDark = generated;
                    } else {
                        strongSelf->_cachedIcon = generated;
                    }
                }
            }
            [NSNotificationCenter.defaultCenter postNotificationName:LCAppIconDidGenerateNotification
                                                              object:nil
                                                            userInfo:@{@"bundlePath": bundlePath, @"dark": @(isDarkIcon)}];
        });
    });
}

- (void)clearIconCache {
    for(NSString* name in @[@"LCAppIconLightV3.png", @"LCAppIconDarkV3.png",
                            @"LCAppIconLightV2.png", @"LCAppIconDarkV2.png",
                            @"LCAppIconLight.png", @"LCAppIconDark.png"]) {
        [NSFileManager.defaultManager removeItemAtPath:[_bundlePath stringByAppendingPathComponent:name] error:nil];
    }
    [self setCachedColor:nil];
    [self setCachedColorDark:nil];
    _cachedIcon = nil;
    _cachedIconDark = nil;
}

- (UIImage *)generateLiveContainerWrappedIconWithStyle:(GeneratedIconStyle)style {
    UIImage* icon = [self selectedAlternateIconWithBorder:NO];
    if(!icon) {
        icon = [UIImage generateIconForBundleURL:[NSURL fileURLWithPath:_bundlePath] style:style hasBorder:NO];
    }
    if (![NSUserDefaults.standardUserDefaults boolForKey:@"LCFrameShortcutIcons"]) {
        return icon;
    }

    UIImage *lcIcon = [UIImage imageNamed:@"AppIcon60x60@2x"];
    CGFloat iconXY = (lcIcon.size.width - 40) / 2;
    UIGraphicsBeginImageContextWithOptions(lcIcon.size, NO, 0.0);
    [lcIcon drawInRect:CGRectMake(0, 0, lcIcon.size.width, lcIcon.size.height)];
    CGRect rect = CGRectMake(iconXY, iconXY, 40, 40);
    [[UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:7] addClip];
    [icon drawInRect:rect];
    UIImage *newIcon = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return newIcon;
}

- (NSDictionary *)generateWebClipConfigWithContainerId:(NSString*)containerId iconStyle:(GeneratedIconStyle)style{
    NSString* appClipUrl;
    if(containerId) {
        appClipUrl = [NSString stringWithFormat:@"livecontainer://livecontainer-launch?bundle-name=%@&container-folder-name=%@", self.bundlePath.lastPathComponent, containerId];
    } else {
        appClipUrl = [NSString stringWithFormat:@"livecontainer://livecontainer-launch?bundle-name=%@", self.bundlePath.lastPathComponent];
    }
    
    UIImage* icon = [self generateLiveContainerWrappedIconWithStyle:style];
    
    NSDictionary *payload = @{
        @"FullScreen": @YES,
        @"Icon": UIImagePNGRepresentation(icon),
        @"IgnoreManifestScope": @YES,
        @"IsRemovable": @YES,
        @"Label": self.displayName,
        @"PayloadDescription": [NSString stringWithFormat:@"lc.webClip.description %@ %@".loc, self.displayName, self.bundlePath.lastPathComponent],
        @"PayloadDisplayName": self.displayName,
        @"PayloadIdentifier": self.bundleIdentifier,
        @"PayloadType": @"com.apple.webClip.managed",
        @"PayloadUUID": NSUUID.UUID.UUIDString,
        @"PayloadVersion": @(1),
        @"Precomposed": @NO,
        @"toPayloadOrganization": @"LiveContainer",
        @"URL": appClipUrl
    };
    return @{
        @"ConsentText": @{
            @"default": [NSString stringWithFormat:@"lc.webClip.consent %@ %@".loc, self.displayName, self.bundlePath.lastPathComponent]
        },
        @"PayloadContent": @[payload],
        @"PayloadDescription": payload[@"PayloadDescription"],
        @"PayloadDisplayName": self.displayName,
        @"PayloadIdentifier": self.bundleIdentifier,
        @"PayloadOrganization": @"LiveContainer",
        @"PayloadRemovalDisallowed": @(NO),
        @"PayloadType": @"Configuration",
        @"PayloadUUID": @"345097fb-d4f7-4a34-ab90-2e3f1ad62eed",
        @"PayloadVersion": @(1),
    };
}

- (void)save {
    if(!_autoSaveDisabled) {
        [_info writeBinToFile:[NSString stringWithFormat:@"%@/LCAppInfo.plist", _bundlePath] atomically:YES];
    }

}

- (void)patchExecAndSignIfNeedWithCompletionHandler:(void(^)(bool success, NSString* errorInfo))completetionHandler progressHandler:(void(^)(NSProgress* progress))progressHandler forceSign:(BOOL)forceSign {
    [NSUserDefaults.standardUserDefaults setObject:@(YES) forKey:@"SigningInProgress"];
    [NSUserDefaults.standardUserDefaults setObject:self.bundlePath ?: @"" forKey:@"SigningInProgressApp"];
    NSString *appPath = self.bundlePath;

    NSMutableDictionary *info = _info;
    NSMutableDictionary *infoPlist = _infoPlist;
    if (!info) {
        LCClearSigningInProgress();
        completetionHandler(NO, @"Info.plist not found");
        return;
    }
    NSFileManager* fm = NSFileManager.defaultManager;
    NSString *execPath = [NSString stringWithFormat:@"%@/%@", appPath, _infoPlist[@"CFBundleExecutable"]];
    
    // A guest whose main executable carries a
    // foreign team (copied from another container
    // signed under a different Apple ID) was
    // patched by that container, not by LC: its
    // patch revision is meaningless here and dyld
    // kills its foreign-team libraries silently
    // at load. Force LC's own patch + full
    // re-sign so the guest reaches launch in a
    // known-good state.
    if (LCSharedUtils.certificatePassword && LCUtils.certificateData) {
        NSString *certTeam = [LCUtils getCertTeamIdWithKeyData:LCUtils.certificateData password:LCSharedUtils.certificatePassword];
        NSString *execTeam = [SecuritySigner teamIdentifierOfMachOAtURL:[NSURL fileURLWithPath:execPath]];
        if (certTeam.length && execTeam.length && ![execTeam isEqualToString:certTeam]) {
            info[@"LCPatchRevision"] = @0;
        }
    }

    // Update patch
    int currentPatchRev = 7;
    bool needPatch = [info[@"LCPatchRevision"] intValue] < currentPatchRev;
    if (needPatch || forceSign) {
        // copy-delete-move to avoid EXC_BAD_ACCESS (SIGKILL - CODESIGNING)
        NSString *backupPath = [NSString stringWithFormat:@"%@/%@_LiveContainerPatchBackUp", appPath, _infoPlist[@"CFBundleExecutable"]];
        NSError *err;
        [fm copyItemAtPath:execPath toPath:backupPath error:&err];
        [fm removeItemAtPath:execPath error:&err];
        [fm moveItemAtPath:backupPath toPath:execPath error:&err];
    }
    
    bool is32bit = false;
    if (needPatch) {
        __block bool has64bitSlice = NO;
        __block bool isEncrypted = false;
        NSString *error = LCParseMachO(execPath.UTF8String, false, ^(const char *path, struct mach_header_64 *header, int fd, void* filePtr, uint64_t size) {
            if(header->cputype == CPU_TYPE_ARM64) {
                has64bitSlice |= YES;
                int patchResult = LCPatchExecSlice(path, header, size, ![self dontInjectTweakLoader]);
                if(patchResult & PATCH_EXEC_RESULT_NO_SPACE_FOR_TWEAKLOADER) {
                    info[@"LCTweakLoaderCantInject"] = @YES;
                    info[@"dontInjectTweakLoader"] = @YES;
                }
                if(patchResult & (PATCH_EXEC_RESULT_SEG_COUNT_MISMATCH | PATCH_EXEC_RESULT_MISALIGNED_LINKEDIT_STRING_POOL)) {
                    info[@"segCountMismatch"] = @YES;
                }
            }
            isEncrypted |= LCIsMachOEncrypted(header);
        });
        is32bit = !has64bitSlice;
        if (isEncrypted) {
            error = @"lc.appInfo.encrypted".loc;
        }
        if (error) {
            LCClearSigningInProgress();
            completetionHandler(NO, error);
            return;
        }
        self.is32bit = is32bit;
        if (!is32bit) {
            LCPatchAppBundleFixupARM64eSlice([NSURL fileURLWithPath:appPath]);
        } else {
            self.isJITNeeded = YES;
            self.classicMode = YES;
            self.spoofSDKVersion = YES;
        }
        error = [self patchGuestExtensions];
        if (error) {
            LCClearSigningInProgress();
            completetionHandler(NO, error);
            return;
        }
        info[@"LCPatchRevision"] = @(currentPatchRev);
        forceSign = true;
        
        [self save];
    }

    // Apply the game mode keys before signing so a changed Info.plist is
    // covered by the signature below instead of invalidating it.
    if([self applyGameModePlistKeys] || [_info[@"LCGameModeNeedsResign"] boolValue]) {
        forceSign = true;
        [_info removeObjectForKey:@"LCGameModeNeedsResign"];
        [self save];
    }

    if (!LCSharedUtils.certificatePassword || self.is32bit || self.dontSign) {
        LCClearSigningInProgress();
        completetionHandler(YES, nil);
        return;
    }

    NSString* executablePath = [appPath stringByAppendingPathComponent:infoPlist[@"CFBundleExecutable"]];
    NSURL *appPathURL = [NSURL fileURLWithPath:appPath];
    if(!forceSign) {
        // Every Mach-O in the bundle must carry this
        // certificate's team before launch: dyld
        // refuses a library from another team and
        // kills the guest, so checking only the main
        // executable let foreign dylibs (a bundled
        // libsubstrate, say) reach launch signed by
        // someone else. Verify all of them, sign
        // what's foreign, verify again.
        [LCUtils verifyAndRepairAppBundleWithURL:appPathURL progressHandler:progressHandler completionHandler:^(BOOL success, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                LCClearSigningInProgress();
                completetionHandler(success, success ? nil : (error.localizedDescription ?: @"lc.signer.latestCertificateInvalidErr"));
            });
        }];
        return;
    }

    if (!LCUtils.certificateData) {
        LCClearSigningInProgress();
        completetionHandler(NO, @"lc.signer.noCertificateFoundErr");
        return;
    }

    NSProgress *progress = [LCUtils signAppBundleWithURL:appPathURL completionHandler:^(BOOL success, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!success) {
                LCClearSigningInProgress();
                completetionHandler(NO, error.localizedDescription);
                return;
            }
            // The signer already verifies each file;
            // this last pass checks the bundle as a
            // whole (main executable included) before
            // the guest is allowed to launch.
            [LCUtils verifyAndRepairAppBundleWithURL:appPathURL progressHandler:nil completionHandler:^(BOOL verified, NSError *verifyError) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    LCClearSigningInProgress();
                    completetionHandler(verified, verified ? nil : (verifyError.localizedDescription ?: @"lc.signer.latestCertificateInvalidErr"));
                });
            }];
        });
    }];
    if (progress) {
        progressHandler(progress);
    }
}

- (NSString *)patchGuestExtensions {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *pluginsPath = [self.bundlePath stringByAppendingPathComponent:@"PlugIns"];
    NSArray *plugins = [fm contentsOfDirectoryAtPath:pluginsPath error:nil];
    for (NSString *name in plugins) {
        if (![name.pathExtension isEqualToString:@"appex"]) continue;
        NSString *bundlePath = [pluginsPath stringByAppendingPathComponent:name];
        NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:[bundlePath stringByAppendingPathComponent:@"Info.plist"]];

        // copy remove rename
        NSString *executable = plist[@"CFBundleExecutable"];
        NSString *path = [bundlePath stringByAppendingPathComponent:executable];
        NSString *temporaryPath = [path stringByAppendingString:@".lcpatch"];
        NSError *fileError = nil;
        [fm removeItemAtPath:temporaryPath error:nil];
        if (![fm copyItemAtPath:path toPath:temporaryPath error:&fileError]) return fileError.localizedDescription;
        
        __block BOOL hasARM64 = NO;
        __block BOOL encrypted = NO;
        __block BOOL mismatch = NO;
        NSString *error = LCParseMachO(temporaryPath.fileSystemRepresentation, false, ^(const char *slicePath, struct mach_header_64 *header, int fd, void *filePtr, uint64_t size) {
            if (header->cputype != CPU_TYPE_ARM64) return;
            hasARM64 = YES;
            encrypted |= LCIsMachOEncrypted(header);
            if (!encrypted) {
                int patchResult = LCPatchExecSlice(path.fileSystemRepresentation, header, size, false);
                mismatch |= (patchResult & (PATCH_EXEC_RESULT_SEG_COUNT_MISMATCH | PATCH_EXEC_RESULT_MISALIGNED_LINKEDIT_STRING_POOL)) != 0;
            }
        });
        if (!error && (!hasARM64 || encrypted)) {
            error = [NSString stringWithFormat:@"lc.appInfo.extensionNeedsDecrypted %@".loc, name];
        }
        if (!error && ![fm replaceItemAtURL:[NSURL fileURLWithPath:path] withItemAtURL:[NSURL fileURLWithPath:temporaryPath] backupItemName:nil options:0 resultingItemURL:nil error:&fileError]) {
            error = fileError.localizedDescription;
        }
        [fm removeItemAtPath:temporaryPath error:nil];
        if (error) return error;
        // Keep extension-specific loader information separate from the app's.
        [@{@"segCountMismatch": @(mismatch)} writeToFile:[bundlePath stringByAppendingPathComponent:@"LCAppExtension.plist"] atomically:YES];
    }
    return nil;
}

- (bool)isJITNeeded {
    if(_info[@"isJITNeeded"] != nil) {
        return [_info[@"isJITNeeded"] boolValue];
    } else {
        return NO;
    }
}

- (bool)helperProcessesSupport {
    // Preserve settings saved before this feature was renamed.
    return [_info[@"helperProcessesSupport"] boolValue];
}

- (void)setHelperProcessesSupport:(bool)enabled {
    _info[@"helperProcessesSupport"] = @(enabled);
    [self save];
}
- (void)setIsJITNeeded:(bool)isJITNeeded {
    _info[@"isJITNeeded"] = [NSNumber numberWithBool:isJITNeeded];
    [self save];
    
}

- (bool)classicMode {
    return [_info[@"classicMode"] boolValue];
}

- (void)setClassicMode:(bool)classicMode {
    _info[@"classicMode"] = @(classicMode);

    if(classicMode) {
        [self defaultClassicMode];
    } else {
        _info[@"LCClassicModeCache"] = nil;
        [self save];
    }
}

- (NSUInteger)defaultClassicMode {
    if(!self.classicMode) {
        return 0;
    }

    NSInteger systemMajorVersion = NSProcessInfo.processInfo.operatingSystemVersion.majorVersion;
    NSDictionary *cache = _info[@"LCClassicModeCache"];
    NSNumber *cachedMode = cache[@"defaultClassicMode"];
    NSNumber *cachedSystemMajorVersion = cache[@"systemMajorVersion"];
    if([cachedMode isKindOfClass:NSNumber.class] &&
       [cachedSystemMajorVersion isKindOfClass:NSNumber.class] &&
       cachedSystemMajorVersion.integerValue == systemMajorVersion) {
        return cachedMode.unsignedIntegerValue;
    }

    NSError *error = nil;
    NSNumber *mode = LCGetDefaultClassicMode([NSURL fileURLWithPath:self.bundlePath]);

    _info[@"LCClassicModeCache"] = @{
        @"defaultClassicMode": mode,
        @"systemMajorVersion": @(systemMajorVersion),
    };
    [self save];
    return mode.unsignedIntegerValue;
}

- (bool)isLocked {
    if(_info[@"isLocked"] != nil) {
        return [_info[@"isLocked"] boolValue];
    } else {
        return NO;
    }
}
- (void)setIsLocked:(bool)isLocked {
    _info[@"isLocked"] = [NSNumber numberWithBool:isLocked];
    [self save];
    
}

- (bool)isHidden {
    if(_info[@"isHidden"] != nil) {
        return [_info[@"isHidden"] boolValue];
    } else {
        return NO;
    }
}
- (void)setIsHidden:(bool)isHidden {
    _info[@"isHidden"] = [NSNumber numberWithBool:isHidden];
    [self save];
    
}

- (bool)doSymlinkInbox {
    if(_info[@"doSymlinkInbox"] != nil) {
        return [_info[@"doSymlinkInbox"] boolValue];
    } else {
        return NO;
    }
}
- (void)setDoSymlinkInbox:(bool)doSymlinkInbox {
    _info[@"doSymlinkInbox"] = [NSNumber numberWithBool:doSymlinkInbox];
    [self save];
    
}

- (bool)hideLiveContainer {
    if(_info[@"hideLiveContainer"] != nil) {
        return [_info[@"hideLiveContainer"] boolValue];
    } else {
        return NO;
    }
}
- (void)setHideLiveContainer:(bool)hideLiveContainer {
    _info[@"hideLiveContainer"] = [NSNumber numberWithBool:hideLiveContainer];
    [self save];
}

- (bool)dontInjectTweakLoader {
    if(_info[@"dontInjectTweakLoader"] != nil) {
        return [_info[@"dontInjectTweakLoader"] boolValue];
    } else {
        return NO;
    }
}
- (void)setDontInjectTweakLoader:(bool)dontInjectTweakLoader {
    if([_info[@"dontInjectTweakLoader"] boolValue] == dontInjectTweakLoader) {
        return;
    }
    
    _info[@"dontInjectTweakLoader"] = [NSNumber numberWithBool:dontInjectTweakLoader];
    // we have to update patch to achieve this
    _info[@"LCPatchRevision"] = @(-1);
    [self save];
}

- (bool)dontLoadTweakLoader {
    if(_info[@"dontLoadTweakLoader"] != nil) {
        return [_info[@"dontLoadTweakLoader"] boolValue];
    } else {
        return NO;
    }
}
- (void)setDontLoadTweakLoader:(bool)dontLoadTweakLoader {
    _info[@"dontLoadTweakLoader"] = [NSNumber numberWithBool:dontLoadTweakLoader];
    [self save];
}

- (bool)doUseLCBundleId {
    if(_info[@"doUseLCBundleId"] != nil) {
        return [_info[@"doUseLCBundleId"] boolValue];
    } else {
        return NO;
    }
}
- (void)setDoUseLCBundleId:(bool)doUseLCBundleId {
    _info[@"doUseLCBundleId"] = [NSNumber numberWithBool:doUseLCBundleId];
    NSString *infoPath = [NSString stringWithFormat:@"%@/Info.plist", self.bundlePath];
    if(doUseLCBundleId) {
        _info[@"LCOrignalBundleIdentifier"] = _infoPlist[@"CFBundleIdentifier"];
        _infoPlist[@"CFBundleIdentifier"] = NSBundle.mainBundle.bundleIdentifier;
    } else if (_info[@"LCOrignalBundleIdentifier"]) {
        _infoPlist[@"CFBundleIdentifier"] = _info[@"LCOrignalBundleIdentifier"];
        [_info removeObjectForKey:@"LCOrignalBundleIdentifier"];
    }
    [_infoPlist writeBinToFile:infoPath atomically:YES];
    [self save];
}

- (bool)fixFilePickerNew {
    if(_info[@"fixFilePickerNew"] != nil) {
        return [_info[@"fixFilePickerNew"] boolValue];
    } else {
        // Default ON when the user never touched the toggle.
        // initWithBundlePath materializes this into _info so the
        // guest-side raw LCAppInfo.plist read sees it too.
        return YES;
    }
}

- (void)setFixFilePickerNew:(bool)fixFilePickerNew {
    _info[@"fixFilePickerNew"] = @(fixFilePickerNew);
    [self save];
}

- (bool)fixLocalNotification {
    if(_info[@"fixLocalNotification"] != nil) {
        return [_info[@"fixLocalNotification"] boolValue];
    } else {
        // Default ON when the user never touched the toggle.
        // initWithBundlePath materializes this into _info so the
        // guest-side raw LCAppInfo.plist read sees it too.
        return YES;
    }
}

- (void)setFixLocalNotification:(bool)fixLocalNotification {
    _info[@"fixLocalNotification"] = @(fixLocalNotification);
    [self save];
}

- (bool)fixBackgroundTaskIdentifiers {
    return [_info[@"fixBackgroundTaskIdentifiers"] boolValue];
}

- (void)setFixBackgroundTaskIdentifiers:(bool)fixBackgroundTaskIdentifiers {
    _info[@"fixBackgroundTaskIdentifiers"] = @(fixBackgroundTaskIdentifiers);
    [self save];
}

- (LCOrientationLock)orientationLock {
    return (LCOrientationLock) [((NSNumber*) _info[@"LCOrientationLock"]) intValue];
}
- (void)setOrientationLock:(LCOrientationLock)orientationLock {
    _info[@"LCOrientationLock"] = [NSNumber numberWithInt:(int) orientationLock];
    [self save];
}

- (MultitaskSpecified)multitaskSpecified {
    return (LCOrientationLock) [((NSNumber*) _info[@"MultitaskSpecified"]) intValue];
}
- (void)setMultitaskSpecified:(MultitaskSpecified)multitaskSpecified {
    _info[@"MultitaskSpecified"] = [NSNumber numberWithInt:(int) multitaskSpecified];
    [self save];
}

- (UIColor*)cachedColor {
    if(_memoizedColor) {
        return _memoizedColor;
    }
    if(_info[@"cachedColor"] != nil) {
        NSData *colorData = _info[@"cachedColor"];
        NSError* error;
        UIColor *color = [NSKeyedUnarchiver unarchivedObjectOfClass:UIColor.class fromData:colorData error:&error];
        if (!error) {
            _memoizedColor = color;
            return color;
        } else {
            NSLog(@"[LC] failed to get color %@", error);
            return nil;
        }
    } else {
        return nil;
    }
}

- (void)setCachedColor:(UIColor*) color {
    _memoizedColor = color;
    if(color == nil) {
        _info[@"cachedColor"] = nil;
    } else {
        NSError* error;
        NSData *colorData = [NSKeyedArchiver archivedDataWithRootObject:color requiringSecureCoding:YES error:&error];
        [_info setObject:colorData forKey:@"cachedColor"];
        if(error) {
            NSLog(@"[LC] failed to set color %@", error);
        }

    }
    [self save];
}

- (UIColor*)cachedColorDark {
    if(_memoizedColorDark) {
        return _memoizedColorDark;
    }
    if(_info[@"cachedColorDark"] != nil) {
        NSData *colorData = _info[@"cachedColorDark"];
        NSError* error;
        UIColor *color = [NSKeyedUnarchiver unarchivedObjectOfClass:UIColor.class fromData:colorData error:&error];
        if (!error) {
            _memoizedColorDark = color;
            return color;
        } else {
            NSLog(@"[LC] failed to get color %@", error);
            return nil;
        }
    } else {
        return nil;
    }
}

- (void)setCachedColorDark:(UIColor*)color {
    _memoizedColorDark = color;
    if(color == nil) {
        _info[@"cachedColorDark"] = nil;
    } else {
        NSError* error;
        NSData *colorData = [NSKeyedArchiver archivedDataWithRootObject:color requiringSecureCoding:YES error:&error];
        [_info setObject:colorData forKey:@"cachedColorDark"];
        if(error) {
            NSLog(@"[LC] failed to set color %@", error);
        }

    }
    [self save];
}

- (NSArray<NSDictionary*>* )containerInfo {
    return _info[@"LCContainers"];
}

- (void)setContainerInfo:(NSArray<NSDictionary *> *)containerInfo {
    _info[@"LCContainers"] = containerInfo;
    [self save];
}

- (bool)is32bit {
    if(_info[@"is32bit"] != nil) {
        return [_info[@"is32bit"] boolValue];
    } else {
        return NO;
    }
}
- (void)setIs32bit:(bool)is32bit {
    _info[@"is32bit"] = [NSNumber numberWithBool:is32bit];
    [self save];
    
}
- (bool)is32bitEmulator {
    return [_infoPlist[@"LC32BitTranslationLayer"] boolValue];
}

- (bool)dontSign {
    if(_info[@"dontSign"] != nil) {
        return [_info[@"dontSign"] boolValue];
    } else {
        return NO;
    }
}
- (void)setDontSign:(bool)dontSign {
    _info[@"dontSign"] = [NSNumber numberWithBool:dontSign];
    [self save];
    
}

- (NSString *)jitLaunchScriptJs {
    if (self.is32bit && LCUtils.isTXMScriptRequired) {
        return LCUtils.base64EncodedUniversalJITScript;
    }
    return _info[@"jitLaunchScriptJs"];
}

- (void)setJitLaunchScriptJs:(NSString *)jitLaunchScriptJs {
    if (jitLaunchScriptJs.length > 0) {
        _info[@"jitLaunchScriptJs"] = jitLaunchScriptJs;
    } else {
        [_info removeObjectForKey:@"jitLaunchScriptJs"];
    }
    if (!_autoSaveDisabled) [self save];
}

- (NSString *)selected32BitEmulator {
    return _info[@"selected32BitEmulator"];
}

- (void)setSelected32BitEmulator:(NSString *)selected32BitEmulator {
    if (selected32BitEmulator.length > 0) {
        _info[@"selected32BitEmulator"] = selected32BitEmulator;
    } else {
        [_info removeObjectForKey:@"selected32BitEmulator"];
    }
    if (!_autoSaveDisabled) [self save];
}

- (bool)spoofSDKVersion {
    if(!_info[@"spoofSDKVersion"]) {
        return false;
    } else {
        return [_info[@"spoofSDKVersion"] unsignedIntValue] != 0;
    }
}

- (void)setSpoofSDKVersion:(bool)doSpoof {
    if(!doSpoof) {
        _info[@"spoofSDKVersion"] = 0;
    } else {
        NSString *execPath = [NSString stringWithFormat:@"%@/%@", _bundlePath, _infoPlist[@"CFBundleExecutable"]];
        __block uint32_t sdkVersion = 0;
        LCParseMachO(execPath.UTF8String, true, ^(const char *path, struct mach_header_64 *header, int fd, void *filePtr, uint64_t size) {
            sdkVersion = dyld_get_sdk_version((const struct mach_header *)header);
        });
        // Hardcode spoofed SDK to iOS 11 if lower, as lower causes `Error in compatibility flow` crashes
        // for 32-bit apps, eg LiveExec32 has special hooks to fix issues, might cherry pick here later if needed
        uint32_t minSDK = self.is32bit ? 0x20000 : 0xb0000;
        if ((self.is32bit || sdkVersion) && sdkVersion < minSDK) {
            sdkVersion = minSDK;
        }
        NSLog(@"[LC] sdkversion = %8x", sdkVersion);
        _info[@"spoofSDKVersion"] = [NSNumber numberWithUnsignedInt:sdkVersion];
    }
    [self save];
}

- (bool)gameMode {
    return [_info[@"gameMode"] boolValue];
}

- (void)setGameMode:(bool)gameMode {
    _info[@"gameMode"] = @(gameMode);
    if([self applyGameModePlistKeys]) {
        _info[@"LCGameModeNeedsResign"] = @YES;
    }
    [self save];
}

// Writes or restores the game mode keys in the guest's Info.plist.
// Returns YES when the file changed. The guest's original values are
// recorded on first enable so turning the setting off restores them
// exactly (including "key absent").
- (bool)applyGameModePlistKeys {
    if(!_infoPlist || _infoPlist.count == 0) {
        return NO;
    }
    NSArray<NSString *> *keys = @[@"GCSupportsGameMode", @"LSSupportsGameMode"];
    bool changed = NO;
    if(self.gameMode) {
        if(!_info[@"LCGameModeOriginalValues"]) {
            NSMutableDictionary *originalValues = [NSMutableDictionary dictionary];
            for(NSString *key in keys) {
                originalValues[key] = _infoPlist[key] ?: [NSNull null];
            }
            _info[@"LCGameModeOriginalValues"] = originalValues;
        }
        for(NSString *key in keys) {
            if(![_infoPlist[key] isEqual:@YES]) {
                _infoPlist[key] = @YES;
                changed = YES;
            }
        }
    } else {
        NSDictionary *originalValues = _info[@"LCGameModeOriginalValues"];
        if(originalValues) {
            for(NSString *key in keys) {
                id originalValue = originalValues[key];
                if(!originalValue || originalValue == [NSNull null]) {
                    if(_infoPlist[key]) {
                        [_infoPlist removeObjectForKey:key];
                        changed = YES;
                    }
                } else if(![_infoPlist[key] isEqual:originalValue]) {
                    _infoPlist[key] = originalValue;
                    changed = YES;
                }
            }
            [_info removeObjectForKey:@"LCGameModeOriginalValues"];
        }
    }
    if(changed) {
        [_infoPlist writeBinToFile:[NSString stringWithFormat:@"%@/Info.plist", _bundlePath] atomically:YES];
    }
    return changed;
}

- (NSDate*)lastLaunched {
    return _info[@"lastLaunched"];
}

- (void)setLastLaunched:(NSDate*)lastLaunched {
    _info[@"lastLaunched"] = lastLaunched;
    [self save];
}

- (NSDate*)installationDate {
    return _info[@"installationDate"];
}

- (void)setInstallationDate:(NSDate*)installationDate {
    _info[@"installationDate"] = installationDate;
    [self save];
}

- (NSString*)remark {
    return _info[@"remark"];
}

- (void)setRemark:(NSString *)remark {
    if([remark isEqualToString: @""]) {
        _info[@"remark"] = nil;
    } else {
        _info[@"remark"] = remark;
    }
    [self save];
}

@end
