//
//  CodeSigner.h
//  codesign
//
//  Created by s s on 1/15/26.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface SecuritySigner : NSObject
+ (NSProgress *)signWithAppURL:(NSURL *)appURL key:(nullable NSData *)key pass:(nullable NSString *)pass completionHandler:(void (^)(BOOL success, NSError * _Nullable error))completionHandler;
+ (NSProgress *)signWithFileURLs:(NSArray<NSURL *> *)fileURLs key:(nullable NSData *)key pass:(nullable NSString *)pass completionHandler:(void (^)(BOOL success, NSError * _Nullable error))completionHandler;
+ (BOOL)adhocSignMachOAtPath:(NSURL *)fileURL bundleId:(nullable NSString *)bundleId entitlementData:(NSData *)entitlementData;
/// Every Mach-O file in the bundle, deepest first:
/// the main executable, loose dylibs at any depth
/// (the app root included), frameworks, extensions.
+ (nullable NSArray<NSURL *> *)machOFilesInBundleAtURL:(NSURL *)bundleURL error:(NSError **)error;
/// The bundle's Mach-O files whose signature is
/// missing, invalid, or not from `team` (nil team
/// accepts any valid signature). An empty result
/// means the whole bundle loads under library
/// validation with that team — the check that must
/// pass before a guest is launched, since one
/// foreign-team dylib is enough for dyld to refuse
/// the load and kill the guest.
+ (NSArray<NSURL *> *)invalidlySignedFilesInBundleAtURL:(NSURL *)bundleURL team:(nullable NSString *)team;
/// The team identifier in a Mach-O's CodeDirectory
/// (nil for adhoc/unsigned). Used to detect
/// foreign-signed guests whose main executable
/// was patched and signed by another container.
+ (nullable NSString *)teamIdentifierOfMachOAtURL:(NSURL *)url;
@end

@interface LCCertWrapper : NSObject
@property(nonatomic, readonly, nullable) NSString *organizationalUnit;
@property(nonatomic, readonly) NSDate *notValidAfter;
- (instancetype)init NS_UNAVAILABLE;
+ (nullable instancetype)certificateWithPKCS12Data:(nullable NSData *)data password:(nullable NSString *)password error:(NSError **)error;
- (BOOL)checkValidityWithError:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
