@import Foundation;
@import MachO;

typedef void (^LCParseMachOCallback)(const char *path, struct mach_header_64 *header, int fd, void* filePtr);

#define PATCH_EXEC_RESULT_NO_SPACE_FOR_TWEAKLOADER 1
#define PATCH_EXEC_RESULT_SEG_COUNT_MISMATCH 2

void LCPatchAppBundleFixupARM64eSlice(NSURL *bundleURL);
NSString *LCParseMachO(const char *path, bool readOnly, NS_NOESCAPE LCParseMachOCallback callback);
void LCPatchAddRPath(const char *path, struct mach_header_64 *header);
int LCPatchExecSlice(const char *path, struct mach_header_64 *header, bool doInject);
void LCChangeMachOUUID(struct mach_header_64 *header);
const uint8_t* LCGetMachOUUID(struct mach_header_64 *header);
bool LCIsMachOEncrypted(struct mach_header_64 *header);
uint64_t LCFindSymbolOffset(const char *basePath, const char *symbol);
struct mach_header_64 *LCGetLoadedImageHeader(int i0, const char* name);
NSString* getEntitlementXML(struct mach_header_64* header, void** entitlementXMLPtrOut);
NSString* getExecutableEntitlementXML(NSString* path);
bool checkCodeSignature(const char* path);

// Keeps a real, correctly signed copy of the bundle's TweakLoader.dylib in
// a global Tweaks folder. Refresh is keyed to a sidecar hash of the bundle
// copy, never to a byte compare against the destination: signing changes
// the destination's bytes, so comparing bytes would re-copy the bundle's
// copy over the signed one on every launch and dyld would reject it.
// Returns whether it copied a fresh file.
bool LCRefreshTweakLoaderCopy(NSString *tweakFolder);

// Refreshes as above, then makes sure the copy passes library validation
// in this process, re-signing it synchronously when it does not. Guest
// launch calls this before dlopen, whose load command names this file.
// Returns whether the copy is valid (or no signing identity is available,
// in which case there is nothing better to do than proceed).
bool LCEnsureTweakLoaderSigned(NSString *tweakFolder);
