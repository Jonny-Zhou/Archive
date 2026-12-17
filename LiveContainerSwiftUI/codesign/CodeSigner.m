//
//  CodeSigner.m
//  codesign
//
//  Created by samsam on 1/15/26.
//

#import "CodeSigner.h"
#import <Security/Security.h>
#import "SecCodeSigner.h"
#import "SecStaticCode.h"
#import "LiveContainerSwiftUI-Swift.h"
#import <libkern/OSByteOrder.h>
#import <mach-o/fat.h>
#import <mach-o/loader.h>
#import <errno.h>
#import <stdio.h>
#import "AppleCerts.h"

CFArrayRef SecCertificateCopyOrganizationalUnit(SecCertificateRef certificate);
CFAbsoluteTime SecCertificateNotValidAfter(SecCertificateRef certificate);

// NOTE: signature verification below deliberately
// avoids SecCodeCopySigningInformation /
// kSecCodeInfoTeamIdentifier. That private path
// failed at runtime on device (team came back
// nil for every file), so verification rejected
// every Mach-O and no guest could launch. Team
// identity is read by parsing the CodeDirectory
// directly — plain file bytes, no private API.

static NSError *securityError(OSStatus status, NSString *operation) {
    NSString *message = CFBridgingRelease(SecCopyErrorMessageString(status, NULL));
    NSString *description = [NSString stringWithFormat:@"%@ (%@)", operation, message ?: @(status)];
    return [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:@{NSLocalizedDescriptionKey: description}];
}

static bool appleG3Installed = false;
static void installAppleDevelopmentIntermediate(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        id intermediate;
        
        CFDataRef data = (__bridge CFDataRef)(CFBridgingRelease(CFDataCreateWithBytesNoCopy(NULL, Apple_Worldwide_Developer_Relations_Certification_Authority_G3, sizeof(Apple_Worldwide_Developer_Relations_Certification_Authority_G3), kCFAllocatorNull)));

        intermediate = CFBridgingRelease(SecCertificateCreateWithData(NULL, data));

        if (intermediate) {
            NSDictionary *query = @{
                (__bridge id)kSecClass: (__bridge id)kSecClassCertificate,
                (__bridge id)kSecValueRef: intermediate
            };
            OSStatus status = SecItemAdd((__bridge CFDictionaryRef)query, NULL);
            if (status != errSecSuccess && status != errSecDuplicateItem) {
                NSLog(@"[LC] %@", securityError(status, @"Could not import the Apple development intermediate"));
            }
        }
        appleG3Installed = true;
    });
}

static SecIdentityRef copyPKCS12Identity(NSData *data, NSString *password, NSError **error) CF_RETURNS_RETAINED {
    if (!data.length) {
        if (error) *error = securityError(errSecParam, @"Missing PKCS#12 data");
        return NULL;
    }

    NSError *parseError;
    SecIdentityRef identity = [LCPKCS12Parser identityWithData:data password:password ?: @"" error:&parseError];
    if (!identity && password.length) {
        // Existing certificate imports can have an empty password even when the store provides one.
        identity = [LCPKCS12Parser identityWithData:data password:@"" error:nil];
    }
    if (identity) {
        CFRetain(identity);
    } else if (error) {
        *error = parseError ?: securityError(errSecDecode, @"Could not parse the PKCS#12 signing identity");
    }
    return identity;
}

static BOOL isMachOExecutable(NSURL *url) {
    FILE *file = fopen(url.fileSystemRepresentation, "rb");
    if (!file) return NO;

    struct mach_header_64 header;
    size_t len = fread(&header, 1, sizeof(header), file);
    fclose(file);

    if (len >= sizeof(uint32_t) && (header.magic == FAT_CIGAM || header.magic == FAT_CIGAM_64)) {
        return true;
    }
    // Thin Mach-O for a CPU only: GPU binaries such as Metal archives
    // (cputype applegpu, 0x01000013) are data, not code, and have no
    // room for a code signature. Every CPU slice a guest bundle can
    // carry must be covered — arm64_32 (watch apps) and 32-bit ARM
    // included: one nested Mach-O the enumeration misses keeps a
    // foreign signature, and dyld kills the guest on it silently.
    if (len == sizeof(header) && header.magic == MH_MAGIC_64) {
        return header.cputype == CPU_TYPE_ARM64 || header.cputype == CPU_TYPE_ARM64_32;
    }
    if (len >= sizeof(struct mach_header) && header.magic == MH_MAGIC) {
        return header.cputype == CPU_TYPE_ARM;
    }
    return false;

}

static NSArray<NSURL *> *nestedMachOFiles(NSURL *bundleURL, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    __block NSError *enumerationError;
    // No hidden-file skip: a Mach-O under a hidden
    // directory is still loadable code and must not
    // slip past verification.
    NSDirectoryEnumerator<NSURL *> *enumerator = [fm enumeratorAtURL:bundleURL
                                        includingPropertiesForKeys:@[NSURLIsRegularFileKey, NSURLIsSymbolicLinkKey]
                                                           options:0
                                                      errorHandler:^BOOL(__unused NSURL *url, NSError *directoryError) {
        enumerationError = directoryError;
        return NO;
    }];
    NSMutableArray<NSURL *> *files = [NSMutableArray array];
    for (NSURL *url in enumerator) {
        NSNumber *isRegularFile;
        NSNumber *isSymbolicLink;
        if (![url getResourceValue:&isRegularFile forKey:NSURLIsRegularFileKey error:error]) return nil;
        if (![url getResourceValue:&isSymbolicLink forKey:NSURLIsSymbolicLinkKey error:error]) return nil;
        // A symlink to a Mach-O inside the bundle is
        // signed through its link path (signing
        // replaces the link with the signed file), so
        // a linked dylib can't slip past unsigned.
        BOOL candidate = isRegularFile.boolValue;
        if (!candidate && isSymbolicLink.boolValue) {
            NSURL *resolved = url.URLByResolvingSymlinksInPath;
            NSNumber *resolvedRegular;
            candidate = [resolved getResourceValue:&resolvedRegular forKey:NSURLIsRegularFileKey error:nil] && resolvedRegular.boolValue
                && [resolved.path hasPrefix:bundleURL.URLByResolvingSymlinksInPath.path];
        }
        if (candidate && isMachOExecutable(url)) [files addObject:url];
    }
    if (enumerationError) {
        *error = enumerationError;
        return nil;
    }

    [files sortUsingComparator:^NSComparisonResult(NSURL *left, NSURL *right) {
        NSComparisonResult depthOrder = [@(right.pathComponents.count) compare:@(left.pathComponents.count)];
        return depthOrder == NSOrderedSame ? [left.path compare:right.path] : depthOrder;
    }];
    return files;
}

static NSError *applySignature(NSURL *url, NSDictionary *parameters) {
    SecCodeSignerRef signer = NULL;
    OSStatus status = SecCodeSignerCreate((__bridge CFDictionaryRef)parameters, kSecCSDefaultFlags, &signer);
    if (status != errSecSuccess) return securityError(status, @"Could not create the code signer");

    SecStaticCodeRef code = NULL;
    status = SecStaticCodeCreateWithPathAndAttributes((__bridge CFURLRef)url, kSecCSDefaultFlags, (__bridge CFDictionaryRef)@{}, &code);
    if (status != errSecSuccess) {
        CFRelease(signer);
        return securityError(status, @"Could not open the executable for signing");
    }

    CFErrorRef signingError = NULL;
    status = SecCodeSignerAddSignatureWithErrors(signer, code, kSecCSDefaultFlags, &signingError);
    if(status == errSecInternalComponent && !appleG3Installed) {
        installAppleDevelopmentIntermediate();
        signingError = NULL;
        status = SecCodeSignerAddSignatureWithErrors(signer, code, kSecCSDefaultFlags, &signingError);
    }
    NSError *error = CFBridgingRelease(signingError);
    CFRelease(code);
    CFRelease(signer);
    return status == errSecSuccess ? nil : (error ?: securityError(status, @"Could not sign the executable"));
}

static NSError *signFile(NSURL *url, NSDictionary *parameters) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *directory = [url.URLByDeletingLastPathComponent URLByAppendingPathComponent:
                        [@".lc-sign-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    NSError *error;
    if (![fm createDirectoryAtURL:directory withIntermediateDirectories:NO attributes:nil error:&error]) return error;

    // Replace the original with a newly signed inode so the kernel discards its cached signature.
    NSURL *copy = [directory URLByAppendingPathComponent:url.lastPathComponent isDirectory:NO];
    if ([fm copyItemAtURL:url toURL:copy error:&error]) {
        error = applySignature(copy, parameters);
        if (!error && rename(copy.fileSystemRepresentation, url.fileSystemRepresentation) != 0) {
            error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        }
    }
    [fm removeItemAtURL:directory error:nil];
    return error;
}

static void fixMachO(NSURL *file) {
    LCParseMachO(file.fileSystemRepresentation, NO, ^(const char *path, struct mach_header_64 *header, int fd, void *filePtr, uint64_t sliceSize) {
        struct load_command *command = (struct load_command *)((uint8_t*)header + sizeof(struct mach_header_64));
        for(int i = 0; i < header->ncmds; i++) {
            if (command->cmd == LC_CODE_SIGNATURE) {
                // fix #1794, malformed mach-o file, LC_CODE_SIGNATURE does not point to end of file
                // https://github.com/apple-oss-distributions/Security/blob/db15acbe6a7f257a859ad9a3bb86097bfe0679d9/OSX/include/security_codesigning/codesign_alloc.cpp#L244
                struct linkedit_data_command* csCmd = (struct linkedit_data_command* )command;
                if(csCmd->dataoff + csCmd->datasize < sliceSize - 7 || csCmd->dataoff + csCmd->datasize > sliceSize) {
                    csCmd->datasize = (uint32_t)sliceSize - csCmd->dataoff;
                }
                
            }
            
            command = (struct load_command *)((void *)command + command->cmdsize);
        }
    });
}

/// The team identifier recorded in one Mach-O
/// slice's CodeDirectory, parsed straight from
/// the signature blob (CS_CodeDirectory.teamOffset).
/// nil when the slice is unsigned or carries no
/// team (adhoc). No Security-framework calls:
/// this is the same team string dyld compares
/// when it refuses a foreign-team library.
static NSString *sliceTeamIdentifier(struct mach_header_64 *header, uint64_t sliceSize) {
    struct load_command *command = (struct load_command *)((uint8_t *)header + sizeof(struct mach_header_64));
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if (command->cmd == LC_CODE_SIGNATURE) {
            struct linkedit_data_command *csCmd = (struct linkedit_data_command *)command;
            if (csCmd->dataoff + 12 <= sliceSize) {
                const uint8_t *blob = (const uint8_t *)header + csCmd->dataoff;
                uint32_t blobMagic = OSSwapBigToHostInt32(*(const uint32_t *)blob);
                if (blobMagic == 0xFADE0CC0) { // CSMAGIC_EMBEDDED_SIGNATURE
                    uint32_t count = OSSwapBigToHostInt32(*(const uint32_t *)(blob + 8));
                    for (uint32_t j = 0; j < count; j++) {
                        const uint8_t *index = blob + 12 + j * 8;
                        if (index + 8 > blob + csCmd->datasize) break;
                        uint32_t type = OSSwapBigToHostInt32(*(const uint32_t *)index);
                        uint32_t offset = OSSwapBigToHostInt32(*(const uint32_t *)(index + 4));
                        // CSSLOT_CODEDIRECTORY (0) or alternate (0x1000+)
                        if ((type == 0 || (type >= 0x1000 && type < 0x1010)) && offset + 52 <= csCmd->datasize) {
                            const uint8_t *cd = blob + offset;
                            uint32_t cdLength = OSSwapBigToHostInt32(*(const uint32_t *)(cd + 4));
                            uint32_t teamOffset = OSSwapBigToHostInt32(*(const uint32_t *)(cd + 48));
                            if (teamOffset && teamOffset < cdLength && offset + teamOffset < csCmd->datasize) {
                                NSString *team = [NSString stringWithUTF8String:(const char *)(cd + teamOffset)];
                                return team.length ? team : nil;
                            }
                            break;
                        }
                    }
                }
            }
            break;
        }
        command = (struct load_command *)((uint8_t *)command + command->cmdsize);
    }
    return nil;
}

static NSString *fileTeamIdentifier(NSURL *url) {
    __block NSString *team = nil;
    LCParseMachO(url.fileSystemRepresentation, NO, ^(const char *path, struct mach_header_64 *header, int fd, void *filePtr, uint64_t sliceSize) {
        if (team) return;
        team = sliceTeamIdentifier(header, sliceSize);
    });
    return team;
}

/// Whether EVERY slice of the file carries `team`.
/// A fat binary whose first slice is ours but
/// whose arm64 slice is foreign passes a
/// first-slice check and still dies in dyld, so
/// validity is per-slice: any slice without the
/// reference team (unsigned, adhoc, or foreign)
/// makes the file invalid.
static BOOL fileAllSlicesTeamValid(NSURL *url, NSString *team) {
    __block BOOL valid = YES;
    __block BOOL sawSlice = NO;
    LCParseMachO(url.fileSystemRepresentation, NO, ^(const char *path, struct mach_header_64 *header, int fd, void *filePtr, uint64_t sliceSize) {
        sawSlice = YES;
        NSString *sliceTeam = sliceTeamIdentifier(header, sliceSize);
        if (!sliceTeam || ![sliceTeam isEqualToString:team]) {
            valid = NO;
        }
    });
    return sawSlice && valid;
}

/// Whether SecStaticCodeCheckValidity can be
/// trusted in this process: it must accept LC's
/// own main executable, which is certainly
/// validly signed. If even that fails, the API
/// is unreliable here and the validity leg is
/// skipped rather than bricking every launch
/// (the team-consistency leg still applies).
static BOOL validityCheckUsable(void) {
    static BOOL usable;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *ownPath = NSBundle.mainBundle.executablePath;
        SecStaticCodeRef code = NULL;
        OSStatus status = SecStaticCodeCreateWithPathAndAttributes((__bridge CFURLRef)[NSURL fileURLWithPath:ownPath], kSecCSDefaultFlags, (__bridge CFDictionaryRef)@{}, &code);
        if (status == errSecSuccess && code) {
            usable = SecStaticCodeCheckValidity(code, kSecCSCheckAllArchitectures, NULL) == errSecSuccess;
            CFRelease(code);
        }
        if (!usable) {
            NSLog(@"[LC] signature validity API self-test failed; verifying team consistency only");
        }
    });
    return usable;
}

/// Whether a file's signature is intact and from
/// `team` (nil accepts any intact signature).
/// dyld refuses a library whose team differs
/// from the process loading it, so "signed" is
/// not enough — it must be signed by the same
/// team as the rest of the guest.
static BOOL fileSignatureValid(NSURL *url, NSString *team) {
    if (validityCheckUsable()) {
        SecStaticCodeRef code = NULL;
        OSStatus status = SecStaticCodeCreateWithPathAndAttributes((__bridge CFURLRef)url, kSecCSDefaultFlags, (__bridge CFDictionaryRef)@{}, &code);
        if (status != errSecSuccess || !code) return NO;
        status = SecStaticCodeCheckValidity(code, kSecCSCheckAllArchitectures, NULL);
        CFRelease(code);
        if (status != errSecSuccess) return NO;
    }
    if (!team.length) return YES;
    // Every slice must carry the team: no team
    // string means adhoc or unsigned (dyld refuses
    // adhoc libraries in a team-signed process),
    // and a foreign slice hides behind a valid
    // first slice in a first-slice-only check.
    // (A file this signer just signed always
    // carries a team string on every slice, so the
    // post-sign verification cannot false-fail.)
    return fileAllSlicesTeamValid(url, team);
}

static void signFiles(NSArray<NSURL *> *files, NSData *data, NSString *password, NSProgress *progress,
                      void (^completion)(BOOL, NSError *)) {
    NSError *error;
    SecIdentityRef identity = copyPKCS12Identity(data, password, &error);
    if (!identity) {
        completion(NO, error);
        return;
    }

    SecCertificateRef certificate = NULL;
    NSString *team = nil;
    if (SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess && certificate) {
        NSArray *units = CFBridgingRelease(SecCertificateCopyOrganizationalUnit(certificate));
        team = [units.firstObject isKindOfClass:NSString.class] ? units.firstObject : nil;
        CFRelease(certificate);
    }

    NSDictionary *parameters = @{
        (__bridge id)kSecCodeSignerIdentity: CFBridgingRelease(identity),
        (__bridge id)kSecCodeSignerIdentifier: NSBundle.mainBundle.bundleIdentifier
    };
    progress.totalUnitCount = files.count;
    NSMutableArray<NSString *> *failures = [NSMutableArray array];
    for (NSURL *url in files) {
        @autoreleasepool {
            fixMachO(url);
            NSError *fileError = signFile(url, parameters);
            if (fileError) {
                [failures addObject:[NSString stringWithFormat:@"%@: %@", url.path, fileError.localizedDescription]];
            }
            progress.completedUnitCount++;
        }
    }

    // Verify what was just signed: every file must
    // carry an intact signature from this identity's
    // team. A file the signer silently left foreign
    // (or failed on) would otherwise reach dyld,
    // which refuses the load and kills the guest.
    // One retry per failing file, then fail closed
    // naming the file.
    for (NSURL *url in files) {
        @autoreleasepool {
            if (fileSignatureValid(url, team)) continue;
            fixMachO(url);
            NSError *fileError = signFile(url, parameters);
            if (!fileSignatureValid(url, team)) {
                NSString *reason = fileError.localizedDescription ?: @"signature verification failed";
                NSString *entry = [NSString stringWithFormat:@"%@: %@", url.path, reason];
                if (![failures containsObject:entry]) {
                    [failures addObject:entry];
                }
            }
        }
    }

    if (failures.count) {
        completion(NO, [NSError errorWithDomain:NSOSStatusErrorDomain code:errSecCSUnsigned
                                        userInfo:@{NSLocalizedDescriptionKey: [failures componentsJoinedByString:@"\n"]}]);
    } else {
        completion(YES, nil);
    }
}

@implementation SecuritySigner

+ (NSProgress *)signWithAppURL:(NSURL *)appURL key:(NSData *)key pass:(NSString *)pass completionHandler:(void (^)(BOOL, NSError *))completionHandler {
    NSProgress *progress = [NSProgress progressWithTotalUnitCount:1];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error;
        NSArray<NSURL *> *files = nestedMachOFiles(appURL, &error);
        if (!files.count) {
            completionHandler(NO, error ?: securityError(errSecCSNoMainExecutable, @"No Mach-O executables found"));
            return;
        }
        signFiles(files, key, pass, progress, completionHandler);
    });
    return progress;
}

+ (NSProgress *)signWithFileURLs:(NSArray<NSURL *> *)fileURLs key:(NSData *)key pass:(NSString *)pass completionHandler:(void (^)(BOOL, NSError *))completionHandler {
    NSProgress *progress = [NSProgress progressWithTotalUnitCount:fileURLs.count];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        signFiles(fileURLs, key, pass, progress, completionHandler);
    });
    return progress;
}

+ (NSArray<NSURL *> *)machOFilesInBundleAtURL:(NSURL *)bundleURL error:(NSError **)error {
    return nestedMachOFiles(bundleURL, error);
}

+ (NSArray<NSURL *> *)invalidlySignedFilesInBundleAtURL:(NSURL *)bundleURL team:(NSString *)team {
    NSError *error;
    NSArray<NSURL *> *files = nestedMachOFiles(bundleURL, &error);
    if (!files) {
        // Fail closed: an enumeration failure must
        // never read as "everything is valid" — that
        // would launch a guest whose nested code was
        // never checked. Report the main executable
        // so the repair path runs (and fails loudly
        // if it cannot enumerate either).
        NSLog(@"[LC] Mach-O enumeration failed for %@: %@", bundleURL.path, error);
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:[bundleURL URLByAppendingPathComponent:@"Info.plist"]];
        NSString *execName = info[@"CFBundleExecutable"];
        if (execName.length) {
            return @[[bundleURL URLByAppendingPathComponent:execName]];
        }
        return @[bundleURL];
    }
    // dyld compares every loaded library's team
    // against the HOST process team (LC's own
    // certificate team), not against the guest
    // main executable's team. A bundle that is
    // internally consistent but signed by a
    // foreign team (e.g. copied from another
    // container signed under a different Apple
    // ID) passes a bundle-internal check yet
    // dyld kills it silently at load. The
    // reference is therefore always the
    // certificate team; anything else gets
    // re-signed before launch.
    // The process team is read from LC's own main
    // executable — the exact identity dyld checks
    // against. The certificate team is the
    // fallback (they match unless the user
    // imported a different certificate than the
    // one AltStore signed LC with).
    NSString *referenceTeam = fileTeamIdentifier([NSURL fileURLWithPath:NSBundle.mainBundle.executablePath]);
    if (!referenceTeam.length) {
        referenceTeam = team;
    }
    if (!referenceTeam.length) {
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:[bundleURL URLByAppendingPathComponent:@"Info.plist"]];
        NSString *execName = info[@"CFBundleExecutable"];
        if (execName.length) {
            referenceTeam = fileTeamIdentifier([bundleURL URLByAppendingPathComponent:execName]);
        }
    }
    NSMutableArray<NSURL *> *invalid = [NSMutableArray array];
    for (NSURL *url in files) {
        @autoreleasepool {
            if (!fileSignatureValid(url, referenceTeam)) {
                [invalid addObject:url];
            }
        }
    }
    return invalid;
}

+ (NSString *)teamIdentifierOfMachOAtURL:(NSURL *)url {
    return fileTeamIdentifier(url);
}

+ (BOOL)adhocSignMachOAtPath:(NSURL *)fileURL bundleId:(NSString *)bundleId entitlementData:(NSData *)entitlementData {
    uint32_t header[] = {OSSwapHostToBigInt32(0xFADE7171), OSSwapHostToBigInt32((uint32_t)(2 * sizeof(uint32_t) + entitlementData.length))};
    NSMutableData *blob = [NSMutableData dataWithBytes:header length:sizeof(header)];
    [blob appendData:entitlementData];

    NSError *error = applySignature(fileURL, @{
        (__bridge id)kSecCodeSignerIdentifier: bundleId ?: @"",
        (__bridge id)kSecCodeSignerIdentity: NSNull.null,
        (__bridge id)kSecCodeSignerEntitlements: blob
    });
    if (error) NSLog(@"[LC] %@", error);
    return error == nil;
}

@end

@implementation LCCertWrapper {
    id _certificate;
}

+ (instancetype)certificateWithPKCS12Data:(NSData *)data password:(NSString *)password error:(NSError **)error {
    SecIdentityRef identity = copyPKCS12Identity(data, password, error);
    if (!identity) return nil;

    SecCertificateRef certificate = NULL;
    OSStatus status = SecIdentityCopyCertificate(identity, &certificate);
    CFRelease(identity);
    if (status != errSecSuccess) {
        if (error) *error = securityError(status, @"Could not read the signing certificate");
        return nil;
    }

    LCCertWrapper *wrapper = [self alloc];
    wrapper->_certificate = CFBridgingRelease(certificate);
    return wrapper;
}

- (NSString *)organizationalUnit {
    NSArray *units = CFBridgingRelease(SecCertificateCopyOrganizationalUnit((__bridge SecCertificateRef)_certificate));
    return [units.firstObject isKindOfClass:NSString.class] ? units.firstObject : nil;
}

- (NSDate *)notValidAfter {
    return [NSDate dateWithTimeIntervalSinceReferenceDate:SecCertificateNotValidAfter((__bridge SecCertificateRef)_certificate)];
}

- (BOOL)checkValidityWithError:(NSError **)error {
    CFDataRef data = (__bridge CFDataRef)(CFBridgingRelease(CFDataCreateWithBytesNoCopy(NULL, Apple_Worldwide_Developer_Relations_Certification_Authority_G3, sizeof(Apple_Worldwide_Developer_Relations_Certification_Authority_G3), kCFAllocatorNull)));

    id intermediate = CFBridgingRelease(SecCertificateCreateWithData(NULL, data));
    
    NSArray *certificates = intermediate ? @[_certificate, intermediate] : @[_certificate];
    id basicPolicy = CFBridgingRelease(SecPolicyCreateBasicX509());
    // 1 << 5 = kSecRevocationOnlineCheck
    id revocationPolicy = CFBridgingRelease(SecPolicyCreateRevocation(kSecRevocationRequirePositiveResponse | (1 << 5)));
    NSArray *policies = @[basicPolicy, revocationPolicy];
    SecTrustRef trust = NULL;
    OSStatus status = SecTrustCreateWithCertificates((__bridge CFArrayRef)certificates, (__bridge CFArrayRef)policies, &trust);
    if (status != errSecSuccess) {
        if (error) *error = securityError(status, @"Could not create the signing certificate trust");
        return NO;
    }

    SecTrustSetNetworkFetchAllowed(trust, true);
    CFErrorRef trustError = NULL;
    BOOL valid = SecTrustEvaluateWithError(trust, &trustError);
    NSError *evaluationError = CFBridgingRelease(trustError);
    CFRelease(trust);
    if (!valid && error) *error = evaluationError;
    return valid;
}

@end
