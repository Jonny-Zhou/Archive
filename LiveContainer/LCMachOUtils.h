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

// Refreshes as above, then makes sure the copy is signed with the
// tweaks' identity: a fresh copy from the bundle is always re-signed,
// because the bundle's signature passes the check in the host process
// (whose provisioning relaxes library validation) yet fails it in a
// guest process, where validation is enforced — the exact failure that
// used to send users to sign TweakLoader by hand after every update.
// A copy that was already there is re-signed when its signature does
// not validate here. Guest launch calls this before dlopen, whose load
// command names this file; the host calls it at launch too, so the copy
// is ready before any guest asks. Returns whether the copy is valid
// (or no signing identity is available, in which case there is nothing
// better to do than proceed). Each step is logged to
// .TweakLoader.signlog in the folder.
bool LCEnsureTweakLoaderSigned(NSString *tweakFolder);
