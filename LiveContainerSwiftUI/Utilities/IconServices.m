//
//  IconServices.m
//  LiveContainer
//
//  Created by s s on 2026/1/15.
//

@import UIKit;
@import ObjectiveC;
@import UniformTypeIdentifiers;
#include <dlfcn.h>
#import "LCUtils.h"

#define PrivClass(name) ((Class)objc_lookUpClass(#name))

@interface IFColor : NSObject
- (instancetype)initWithRed:(CGFloat)red green:(CGFloat)green blue:(CGFloat)blue alpha:(CGFloat)alpha;
- (instancetype)initWithCGColor:(CGColorRef)color;
@end

@interface IFBundle : NSObject
- (instancetype)initWithURL:(NSURL*)url;
- (NSDictionary*)iconDictionary;
@end

@interface IFImage : NSObject
- (CGImageRef)CGImage;
@end

@interface ISImageDescriptor : NSObject
@property (nonatomic, assign, readwrite) NSInteger appearance;
@property (nonatomic, assign, readwrite) NSInteger appearanceVariant NS_AVAILABLE_IOS(18_0);
@property (nonatomic, assign, readwrite) NSUInteger specialIconOptions NS_AVAILABLE_IOS(18_0);
@property (nonatomic, assign, readwrite) BOOL drawBorder;
@property (nonatomic, assign, readwrite) BOOL shouldApplyMask;
@property (atomic, assign, readwrite) BOOL ignoreCache;
@property (nonatomic, assign) CGFloat scale;
@property (nonatomic, strong, readwrite) IFColor *tintColor;
@property (nonatomic, assign, readwrite) NSUInteger variantOptions;
+ (instancetype)imageDescriptorNamed:(NSString *)name;
@end

@interface ISIcon : NSObject
- (CGImageRef)CGImageForImageDescriptor:(ISImageDescriptor *)imageDescriptor;
@end

@interface ISConcreteIcon : ISIcon
@end

@interface ISBundleIcon : ISIcon

@property (readonly) NSString *tag;
@property (readonly) NSString *tagClass;
@property (readonly) NSString *type;
@property (readonly) NSURL *url;

+ (bool)supportsSecureCoding;

- (double)_aspectRatio;
- (id)_makeAppResourceProvider;
- (id)_makeDocumentResourceProvider;
- (id)description;
- (void)encodeWithCoder:(id)arg1;
- (id)initWithBundleURL:(id)arg1;
- (id)initWithBundleURL:(id)arg1 fileExtension:(id)arg2;
- (id)initWithBundleURL:(id)arg1 type:(id)arg2;
- (id)initWithBundleURL:(id)arg1 type:(id)arg2 tag:(id)arg3 tagClass:(id)arg4;
- (id)initWithCoder:(id)arg1;
- (id)makeResourceProvider;
- (id)tag;
- (id)tagClass;
- (id)type;
- (id)url;

@end

@interface ISGenerationRequest : NSObject
@property (retain) ISConcreteIcon *icon;
@property (retain) ISImageDescriptor *imageDescriptor;
@property unsigned long long lsDatabaseSequenceNumber;
@property (retain) NSUUID *lsDatabaseUUID;

+ (bool)supportsSecureCoding;

- (id)_decorationRecipeKeyFromType:(id)arg1;
- (void)encodeWithCoder:(id)arg1;
- (id)generateImage;
- (id)generateImageReturningRecordIdentifiers:(id*)arg1;
- (id)icon;
- (id)imageDescriptor;
- (id)init;
- (id)initWithCoder:(id)arg1;
- (unsigned long long)lsDatabaseSequenceNumber;
- (id)lsDatabaseUUID;
- (void)setIcon:(ISConcreteIcon*)arg1;
- (void)setImageDescriptor:(ISImageDescriptor*)arg1;
- (void)setLsDatabaseSequenceNumber:(unsigned long long)arg1;
- (void)setLsDatabaseUUID:(NSUUID*)arg1;

@end

@interface ISRecordResourceProvider : NSObject
-(id)initWithRecord:(id)arg1 options:(unsigned long long)arg2 ;
-(void)resolveResources;
-(id)suggestedRecipe;
-(void)setSuggestedRecipe:(id)suggestedRecipe;
-(void)setResourceType:(NSUInteger)type;
-(void)setIconShape:(NSUInteger)type; // below ios 17
@end

@interface ISBundleResourceProvider : NSObject
- (id)initWithBundle:(id)arg1 options:(unsigned long long)arg2;
@end

@interface ISiOSAppRecipe : NSObject
- (instancetype)init;
@end


@interface LSApplicationRecordFake : NSObject
@property NSBundle* bundle;
@end

@interface UIImageAsset(private)
+(instancetype)_dynamicAssetNamed:(NSString*)arg1 generator:(UIImage* (^)(UIImageAsset *asset, UIImageConfiguration *config, UIImage *image))arg2 ;
@end

@interface UIImageConfiguration(private)
+(instancetype)_unspecifiedConfiguration;
@end


@implementation LSApplicationRecordFake
- (instancetype)initWithBundle:(NSBundle *)bundle {
    self.bundle = bundle;
    return self;
}
- (BOOL)_is_canProvideIconResources {
    return YES;
}
- (NSDictionary *)iconDictionary {
    IFBundle* ifBundle = [[PrivClass(IFBundle) alloc] initWithURL:self.bundle.bundleURL];
    return [ifBundle iconDictionary];
}
- (NSURL *)iconResourceBundleURL {
    return self.bundle.bundleURL;
}
- (NSData *)persistentIdentifier {
    return [NSData data];
}
- (NSUInteger) _IS_platformToIFPlatform {
    return 4;
}
- (id)appClipMetadata {
    return nil;
}

-(BOOL)isKindOfClass:(Class)aClass {
    const char* className = class_getName(aClass);
    if(strcmp(className, "LSBundleRecord") == 0) {
        return true;
    } else if (strcmp(className, "LSApplicationRecord") == 0) {
        return true;
    } else {
        return [super isKindOfClass:aClass];
    }
}

-(id)initWithURL:(id)arg1 allowPlaceholder:(BOOL)arg2 error:(id*)arg3 {
    return nil;
}

- (int)developerType {
    return 0;
}

@end


NSMutableSet<ISBundleIcon*>* iconsNeedToGenerateOriginalIcon;
@interface ISBundleIconFake : NSObject
@end

@implementation ISBundleIconFake

- (id)makeResourceProvider {
    NSURL* url = [(ISBundleIcon*)self url];
    NSBundle* bundle = [[NSBundle alloc] initWithURL:url];
    
    if([iconsNeedToGenerateOriginalIcon containsObject:(ISBundleIcon *)self]) {
//        return [[PrivClass(ISBundleResourceProvider) alloc] initWithBundle:bundle options:0];
        return [self makeResourceProviderOrignal];
    }
    
    // to make IconServices generate an app icon, we need ISRecordResourceProvider instead of ISBundleResourceProvider, but it requires a LSApplicationRecord, so we create a fake LSApplicationRecordFake with necessary methods to make it initialize correctly
    LSApplicationRecordFake* record = [[LSApplicationRecordFake alloc] initWithBundle:bundle];
    ISRecordResourceProvider* provider = [[PrivClass(ISRecordResourceProvider) alloc] initWithRecord:record options:0];
    
    if(@available(iOS 17.0, *)) {
        // set suggestedRecipe so -[ISRecipeFactory _recipe] skips all checks and directly use ISiOSAppRecipe
        [provider setSuggestedRecipe:[[PrivClass(ISiOSAppRecipe) alloc] init]];
        [provider setResourceType:1];
    } else {
        // force IconShape to 7 so a ISiOSAppRecipe will eventually generate in -[ISGenerationRequest generateImageReturningRecordIdentifiers:]
        // 0x1a04c116c(x26, &sel_setShape:, 0x1a04c116c(x0_37, &sel_iconShape))
        // shape - 1 > 5 -> ISiOSAppRecipe
        [provider setIconShape:7];
    }
    return provider;
}

- (id)makeResourceProviderOrignal {
    return nil;
}

@end

@interface IFBundleFake : NSObject
@end

@implementation IFBundleFake
- (NSUInteger)platform {
    return 4;
}
@end

BOOL saveCGImage(CGImageRef image, NSURL *url) {
    // 1. Define the file type (PNG is lossless)
    // For older systems, use kUTTypePNG
    CFStringRef type = (__bridge CFStringRef)(UTTypePNG.identifier);

    // 2. Create the image destination
    // We specify the URL, the file type, and a count of 1 image
    CGImageDestinationRef destination = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, type, 1, NULL);
    
    if (!destination) {
        NSLog(@"Failed to create image destination");
        return NO;
    }

    // 3. Add the image to the destination
    // The third parameter is for options (like metadata or compression settings)
    CGImageDestinationAddImage(destination, image, NULL);

    // 4. Finalize the writing process
    BOOL success = CGImageDestinationFinalize(destination);
    
    // 5. Release the destination (Core Foundation objects require manual release)
    CFRelease(destination);
    
    return success;
}

CGImageRef loadCGImageFromURL(NSURL *url) {
    // 1. Create an image source from the URL
    // Passing NULL for options; you can pass a dictionary to hint at the file type
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    
    if (!source) {
        NSLog(@"Failed to create image source at: %@", url);
        return NULL;
    }

    // 2. Create the CGImage from the source at index 0
    // (Index 0 is the standard for single-image files like PNG/JPG)
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    
    // 3. Cleanup the source
    // Even though we created the image, we must release the source reference
    CFRelease(source);
    
    if (!image) {
        NSLog(@"Failed to create image from source");
        return NULL;
    }

    // Note: The caller is responsible for calling CFRelease(image) when finished!
    return image;
}

// Minimal CoreUI catalog interface used only for the fallback path
// below. Everything is resolved at runtime so a missing class or
// selector simply yields no fallback icon.
@interface CUICatalog : NSObject
- (instancetype)initWithURL:(NSURL*)url error:(NSError**)error;
- (UIImage*)imageWithName:(NSString*)name scaleFactor:(CGFloat)scaleFactor;
@end

// Reads the primary icon name declared by a bundle, falling back to
// the conventional asset name when the plist does not declare one.
static NSString* LCPrimaryIconNameForBundleURL(NSURL* url) {
    NSDictionary* info = [NSDictionary dictionaryWithContentsOfURL:[url URLByAppendingPathComponent:@"Info.plist"]];
    for(NSString* key in @[@"CFBundleIcons", @"CFBundleIcons~ipad"]) {
        NSDictionary* icons = info[key];
        if(![icons isKindOfClass:NSDictionary.class]) continue;
        NSDictionary* primary = icons[@"CFBundlePrimaryIcon"];
        if(![primary isKindOfClass:NSDictionary.class]) continue;
        NSString* name = primary[@"CFBundleIconName"];
        if([name isKindOfClass:NSString.class] && name.length > 0) return name;
        NSArray* files = primary[@"CFBundleIconFiles"];
        if([files isKindOfClass:NSArray.class]) {
            for(id file in files) {
                if([file isKindOfClass:NSString.class] && [file length] > 0) return file;
            }
        }
    }
    NSString* topLevelName = info[@"CFBundleIconName"];
    if([topLevelName isKindOfClass:NSString.class] && topLevelName.length > 0) return topLevelName;
    return @"AppIcon";
}

// Extracts an icon image from a bundle's Assets.car by asset name.
// Returns nil when the catalog or the named asset is unavailable.
static UIImage* LCIconImageFromAssetsCar(NSURL* bundleURL, NSString* iconName) {
    if(!bundleURL || iconName.length == 0) return nil;
    NSURL* catalogURL = [bundleURL URLByAppendingPathComponent:@"Assets.car"];
    if(![NSFileManager.defaultManager fileExistsAtPath:catalogURL.path]) return nil;

    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/CoreUI.framework/CoreUI", RTLD_LAZY|RTLD_GLOBAL);
    });
    Class catalogClass = PrivClass(CUICatalog);
    if(!catalogClass) return nil;
    if(![catalogClass instancesRespondToSelector:@selector(initWithURL:error:)] ||
       ![catalogClass instancesRespondToSelector:@selector(imageWithName:scaleFactor:)]) {
        return nil;
    }
    CUICatalog* catalog = [[catalogClass alloc] initWithURL:catalogURL error:nil];
    if(!catalog) return nil;
    UIImage* image = [catalog imageWithName:iconName scaleFactor:UIScreen.mainScreen.scale];
    return image;
}

// Pixel size of an image's CGImage (0 when there is none).
static CGSize LCIconPixelSize(UIImage* image) {
    CGImageRef cg = image.CGImage;
    if(!cg) return CGSizeZero;
    return CGSizeMake(CGImageGetWidth(cg), CGImageGetHeight(cg));
}

// Whether the artwork already carries its own rounded alpha
// shape: all four corners transparent. Such art is shown
// untouched; only full-bleed square art gets the system
// corner below.
static BOOL LCIconCornersTransparent(UIImage* image) {
    CGImageRef cg = image.CGImage;
    if(!cg) return NO;
    const size_t side = 16;
    uint8_t pixels[16 * 16 * 4] = {0};
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(pixels, side, side, 8, side * 4, space,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if(!ctx) return NO;
    CGContextDrawImage(ctx, CGRectMake(0, 0, side, side), cg);
    CGContextRelease(ctx);
    const size_t corners[4] = {0, (side - 1) * 4, (side - 1) * side * 4, ((side - 1) * side + (side - 1)) * 4};
    for(int i = 0; i < 4; i++) {
        if(pixels[corners[i] + 3] >= 128) return NO;
    }
    return YES;
}

// A CGImage-backed bitmap of the image. Asset-catalog
// renditions (vector AppIcons, Icon Composer output)
// can arrive with no CGImage — size valid, imageRef
// missing — and SwiftUI/UIKit throw "Need an imageRef"
// when such an image reaches layout/drawing. Redraw
// those once here; CGImage-backed art passes through.
UIImage* LCIconBitmapImage(UIImage* image) {
    if(!image) return nil;
    if(image.CGImage && image.size.width > 0 && image.size.height > 0) return image;
    @try {
        CGFloat scale = image.scale > 0 ? image.scale : 1;
        CGFloat side = MAX(image.size.width, image.size.height) * scale;
        if(side <= 0) side = 180;
        side = MIN(side, 512);
        UIGraphicsImageRendererFormat* format = [UIGraphicsImageRendererFormat preferredFormat];
        format.scale = 1;
        format.opaque = NO;
        UIGraphicsImageRenderer* renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side) format:format];
        UIImage* bitmap = [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull context) {
            [image drawInRect:CGRectMake(0, 0, side, side)];
        }];
        if(bitmap.CGImage) {
            NSLog(@"LCIcon bitmap: normalized image without imageRef (%.0fx%.0fpt)", image.size.width, image.size.height);
            return bitmap;
        }
        NSLog(@"LCIcon bitmap: redraw produced no imageRef, dropping");
        return nil;
    } @catch(NSException* e) {
        NSLog(@"LCIcon bitmap: exception %@, dropping", e.name);
        return nil;
    }
}

// The one rounding a raw bundle icon gets: the standard iOS
// system squircle corner SpringBoard itself applies
// (continuous corner, radius 0.2237 of the side). No crop,
// no rim, no baked shadow. Artwork that already carries a
// rounded alpha shape passes through untouched.
UIImage* LCIconSystemCornerImage(UIImage* image) {
    image = LCIconBitmapImage(image);
    if(!image) return LCIconPlaceholderImage();
    @try {
    if(LCIconCornersTransparent(image)) return image;
    CGSize px = LCIconPixelSize(image);
    CGFloat side = MAX(px.width, px.height);
    if(side <= 0) return image;
    side = MIN(side, 512);
    UIGraphicsImageRendererFormat* format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = NO;
    UIGraphicsImageRenderer* renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side) format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull context) {
        CGRect rect = CGRectMake(0, 0, side, side);
        // Corner through a continuous-corner layer, not
        // a Bézier clip: circular arcs join at each
        // corner's 45° point and the fractional-pixel
        // joins show as a diagonal seam. The layer
        // corner is the system squircle, seam-free.
        CGContextSetInterpolationQuality(context.CGContext, kCGInterpolationHigh);
        CALayer* iconLayer = [CALayer layer];
        iconLayer.frame = rect;
        iconLayer.contents = (id)image.CGImage;
        iconLayer.contentsGravity = kCAGravityResizeAspectFill;
        iconLayer.contentsScale = 1;
        iconLayer.cornerRadius = side * 0.2237;
        iconLayer.cornerCurve = kCACornerCurveContinuous;
        iconLayer.masksToBounds = YES;
        [iconLayer renderInContext:context.CGContext];
    }];
    } @catch(NSException* e) {
        NSLog(@"LCIcon corner: exception %@, keeping original art", e.name);
        return image;
    }
}

// Neutral gray squircle shown while a guest's icon is
// still being generated off the launch path.
UIImage* LCIconPlaceholderImage(void) {
    static UIImage* placeholder = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CGFloat side = 180;
        UIGraphicsImageRendererFormat* format = [UIGraphicsImageRendererFormat preferredFormat];
        format.scale = 1;
        format.opaque = NO;
        UIGraphicsImageRenderer* renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side) format:format];
        placeholder = [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull context) {
            CALayer* layer = [CALayer layer];
            layer.frame = CGRectMake(0, 0, side, side);
            layer.backgroundColor = [UIColor colorWithWhite:0.55 alpha:0.35].CGColor;
            layer.cornerRadius = side * 0.2237;
            layer.cornerCurve = kCACornerCurveContinuous;
            [layer renderInContext:context.CGContext];
        }];
    });
    return placeholder;
}

// Whether two icon images render the same: both drawn into a
// small bitmap and compared. Used to tell a real dark
// catalog rendition from the light one handed back for a
// dark request.
static BOOL LCIconImagesLookSame(UIImage* a, UIImage* b) {
    if(!a.CGImage || !b.CGImage) return NO;
    const size_t side = 24;
    uint8_t pa[24 * 24 * 4] = {0};
    uint8_t pb[24 * 24 * 4] = {0};
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ca = CGBitmapContextCreate(pa, side, side, 8, side * 4, space,
                                            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGContextRef cb = CGBitmapContextCreate(pb, side, side, 8, side * 4, space,
                                            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if(!ca || !cb) {
        if(ca) CGContextRelease(ca);
        if(cb) CGContextRelease(cb);
        return NO;
    }
    CGContextDrawImage(ca, CGRectMake(0, 0, side, side), a.CGImage);
    CGContextDrawImage(cb, CGRectMake(0, 0, side, side), b.CGImage);
    CGContextRelease(ca);
    CGContextRelease(cb);
    return memcmp(pa, pb, sizeof(pa)) == 0;
}

// A raw artwork candidate is usable when it is square and
// at least 120px: below that the display upscale reads
// blurrier than the IconServices fallback.
static BOOL LCIconRawUsable(UIImage* image) {
    CGSize px = LCIconPixelSize(image);
    if(px.width < 120 || px.height < 120) return NO;
    return fabs(px.width - px.height) <= MAX(px.width, px.height) * 0.02;
}

// Icon file stems a bundle declares for its primary icon.
static NSArray<NSString*>* LCIconFileStemsForBundleURL(NSURL* url) {
    NSMutableArray<NSString*>* stems = [NSMutableArray array];
    NSDictionary* info = [NSDictionary dictionaryWithContentsOfURL:[url URLByAppendingPathComponent:@"Info.plist"]];
    for(NSString* key in @[@"CFBundleIcons", @"CFBundleIcons~ipad"]) {
        NSDictionary* icons = info[key];
        if(![icons isKindOfClass:NSDictionary.class]) continue;
        NSDictionary* primary = icons[@"CFBundlePrimaryIcon"];
        if(![primary isKindOfClass:NSDictionary.class]) continue;
        NSArray* files = primary[@"CFBundleIconFiles"];
        if([files isKindOfClass:NSArray.class]) {
            for(id file in files) {
                if([file isKindOfClass:NSString.class] && [file length] > 0) [stems addObject:file];
            }
        }
    }
    NSArray* topFiles = info[@"CFBundleIconFiles"];
    if([topFiles isKindOfClass:NSArray.class]) {
        for(id file in topFiles) {
            if([file isKindOfClass:NSString.class] && [file length] > 0) [stems addObject:file];
        }
    }
    NSString* single = info[@"CFBundleIconFile"];
    if([single isKindOfClass:NSString.class] && single.length > 0) [stems addObject:single];
    return stems;
}

// Largest usable loose icon file in a bundle: the declared
// primary icon files first, then any AppIcon PNG in the
// bundle root. Returns the raw artwork, unrounded.
static UIImage* LCRawIconFromLooseFiles(NSURL* url) {
    NSFileManager* fm = NSFileManager.defaultManager;
    NSMutableArray<NSString*>* candidates = [NSMutableArray array];
    for(NSString* stem in LCIconFileStemsForBundleURL(url)) {
        NSString* base = stem;
        if([base.lowercaseString hasSuffix:@".png"]) base = [base substringToIndex:base.length - 4];
        for(NSString* suffix in @[@".png", @"@3x.png", @"@2x.png", @"@3x~ipad.png", @"@2x~ipad.png", @"~ipad.png", @"@1x.png"]) {
            [candidates addObject:[base stringByAppendingString:suffix]];
        }
        [candidates addObject:stem];
    }
    for(NSString* name in [fm contentsOfDirectoryAtPath:url.path error:nil]) {
        NSString* lower = name.lowercaseString;
        if([lower hasSuffix:@".png"] && [lower containsString:@"appicon"]) {
            [candidates addObject:name];
        }
    }
    UIImage* best = nil;
    CGFloat bestSide = 0;
    NSMutableSet<NSString*>* seen = [NSMutableSet set];
    for(NSString* name in candidates) {
        if([seen containsObject:name]) continue;
        [seen addObject:name];
        NSString* path = [url.path stringByAppendingPathComponent:name];
        if(![fm fileExistsAtPath:path]) continue;
        // One bad icon file must not take the whole
        // generation down: isolate each candidate.
        @try {
            CGImageRef cg = loadCGImageFromURL([NSURL fileURLWithPath:path]);
            if(!cg) continue;
            UIImage* image = [UIImage imageWithCGImage:cg];
            CFRelease(cg);
            if(!LCIconRawUsable(image)) continue;
            CGFloat side = MIN(CGImageGetWidth(image.CGImage), CGImageGetHeight(image.CGImage));
            if(side > bestSide) {
                bestSide = side;
                best = image;
            }
        } @catch(NSException* e) {
            NSLog(@"LCIcon loose: %@ exception %@", name, e.name);
            continue;
        }
    }
    return best;
}

// One appearance-aware catalog lookup through the private
// selector, when the running CoreUI offers it. Returns nil
// when the selector is missing or yields nothing usable.
static UIImage* LCIconFromCatalogAppearance(CUICatalog* catalog, NSString* name, NSInteger appearance) {
    SEL sel = @selector(imageWithName:scaleFactor:deviceIdiom:deviceSubtype:displayGamut:layoutDirection:appearance:);
    if(![catalog respondsToSelector:sel]) return nil;
    UIImage* result = nil;
    @try {
        NSMethodSignature* sig = [catalog methodSignatureForSelector:sel];
        if(!sig) return nil;
        NSInvocation* inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = catalog;
        inv.selector = sel;
        double scale = 3.0;
        long long idiom = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? 2 : 1;
        unsigned long long subtype = 0;
        long long gamut = 0;
        long long direction = 0;
        long long appearanceValue = appearance;
        [inv setArgument:&name atIndex:2];
        [inv setArgument:&scale atIndex:3];
        [inv setArgument:&idiom atIndex:4];
        [inv setArgument:&subtype atIndex:5];
        [inv setArgument:&gamut atIndex:6];
        [inv setArgument:&direction atIndex:7];
        [inv setArgument:&appearanceValue atIndex:8];
        [inv invoke];
        [inv getReturnValue:&result];
    } @catch(NSException* e) {
        return nil;
    }
    return LCIconRawUsable(result) ? result : nil;
}

// Raw icon artwork from a bundle's Assets.car, in the
// requested appearance when the catalog carries one. For a
// dark request, a rendition identical to the light one
// counts as no dark artwork and yields nil, so the caller
// can fall back instead of showing light art as dark.
static UIImage* LCRawIconFromCatalog(NSURL* url, BOOL dark) {
    if(!url) return nil;
    NSURL* catalogURL = [url URLByAppendingPathComponent:@"Assets.car"];
    if(![NSFileManager.defaultManager fileExistsAtPath:catalogURL.path]) return nil;
    NSMutableArray<NSString*>* names = [NSMutableArray array];
    NSString* primary = LCPrimaryIconNameForBundleURL(url);
    if(primary.length > 0) [names addObject:primary];
    if(![names containsObject:@"AppIcon"]) [names addObject:@"AppIcon"];

    // Public trait route first: appearance matching is the
    // system's own, so a hit is the right variant by
    // construction.
    NSBundle* bundle = [NSBundle bundleWithURL:url];
    if(bundle) {
        UITraitCollection* style = [UITraitCollection traitCollectionWithUserInterfaceStyle:dark ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight];
        UITraitCollection* scale = [UITraitCollection traitCollectionWithDisplayScale:3.0];
        UITraitCollection* traits = [UITraitCollection traitCollectionWithTraitsFromCollections:@[style, scale]];
        for(NSString* name in names) {
            // Catalog parsing can throw on malformed
            // bundles; a throw here must degrade to
            // the next route, never reach the caller.
            @try {
                UIImage* image = [UIImage imageNamed:name inBundle:bundle compatibleWithTraitCollection:traits];
                if(LCIconRawUsable(image)) return image;
            } @catch(NSException* e) {
                NSLog(@"LCIcon catalog: %@ imageNamed %@ exception %@", url.lastPathComponent, name, e.name);
            }
        }
    }

    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/CoreUI.framework/CoreUI", RTLD_LAZY|RTLD_GLOBAL);
    });
    Class catalogClass = PrivClass(CUICatalog);
    if(!catalogClass) return nil;
    if(![catalogClass instancesRespondToSelector:@selector(initWithURL:error:)]) return nil;
    CUICatalog* catalog = nil;
    @try {
        catalog = [[catalogClass alloc] initWithURL:catalogURL error:nil];
    } @catch(NSException* e) {
        NSLog(@"LCIcon catalog: %@ init exception %@", url.lastPathComponent, e.name);
        return nil;
    }
    if(!catalog) return nil;

    UIImage* light = nil;
    for(NSString* name in names) {
        @try {
            light = LCIconImageFromAssetsCar(url, name);
        } @catch(NSException* e) {
            NSLog(@"LCIcon catalog: %@ assets-car %@ exception %@", url.lastPathComponent, name, e.name);
            light = nil;
        }
        if(LCIconRawUsable(light)) break;
        light = nil;
    }
    if(!dark) return light;

    for(NSString* name in names) {
        for(NSNumber* appearance in @[@2, @1]) {
            UIImage* candidate = LCIconFromCatalogAppearance(catalog, name, appearance.integerValue);
            if(!candidate) continue;
            if(light && LCIconImagesLookSame(candidate, light)) continue;
            return candidate;
        }
    }
    return nil;
}

// Fallback used when IconServices produces no image for a bundle
// (for example when the icon only exists inside Assets.car and the
// bundle record cannot be synthesized).
static UIImage* LCFallbackIconForBundleURL(NSURL* url, BOOL hasBorder) {
    UIImage* image = nil;
    @try {
        image = LCIconImageFromAssetsCar(url, LCPrimaryIconNameForBundleURL(url));
    } @catch(NSException* e) {
        NSLog(@"LCIcon fallback: %@ exception %@", url.lastPathComponent, e.name);
        return nil;
    }
    if(!image) return nil;
    if(!hasBorder) return LCIconBitmapImage(image);
    return LCIconSystemCornerImage(image);
}

// IconServices-rendered icon, or nil when IconServices
// produces nothing. applyMask asks IconServices for its
// masked home-screen rendering; without it the square
// composed artwork comes back full-bleed.
static UIImage* LCIconServicesImage(NSURL* url, GeneratedIconStyle style, BOOL applyMask) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        iconsNeedToGenerateOriginalIcon = [NSMutableSet new];
        
        void* handle = dlopen("/System/Library/PrivateFrameworks/IconServices.framework/IconServices", RTLD_LAZY|RTLD_GLOBAL);
        assert(handle);

        Class isBundleClass = PrivClass(ISBundleIcon);
        Method originalGetProviderMethod = class_getInstanceMethod(isBundleClass, @selector(makeResourceProvider));
        class_addMethod(isBundleClass, @selector(makeResourceProviderOrignal), method_getImplementation(originalGetProviderMethod), method_getTypeEncoding(originalGetProviderMethod));
        method_exchangeImplementations(originalGetProviderMethod, class_getInstanceMethod(ISBundleIconFake.class, @selector(makeResourceProvider)));

        // stop IFBundle from trying to connect to lsd database
        method_exchangeImplementations(class_getInstanceMethod(PrivClass(IFBundle), @selector(platform)), class_getInstanceMethod(IFBundleFake.class, @selector(platform)));
        // stop LSBundleIcon from trying to connect to lsd database
        method_exchangeImplementations(class_getInstanceMethod(PrivClass(LSApplicationRecord), @selector(initWithURL:allowPlaceholder:error:)), class_getInstanceMethod(LSApplicationRecordFake.class, @selector(initWithURL:allowPlaceholder:error:)));
    });
    
    if(@available(iOS 18.0, *)) {
        
    } else {
        style = 0;
    }
    
    ISBundleIcon* icon = [[PrivClass(ISBundleIcon) alloc] initWithBundleURL:url];
    ISImageDescriptor *descriptor = [PrivClass(ISImageDescriptor) imageDescriptorNamed:@"com.apple.IconServices.ImageDescriptor.HomeScreen"];
    
    ISGenerationRequest* request = [[PrivClass(ISGenerationRequest) alloc] init];
    [request setIcon:(ISConcreteIcon*)icon];
    [request setImageDescriptor:descriptor];
    

    descriptor.ignoreCache = YES;
    descriptor.scale = UIScreen.mainScreen.scale;
    descriptor.variantOptions = 0;

    if (@available(iOS 16.0, *)) {
        // 0 = light mode, 1 = dark mode
        if(style == 1) {
            descriptor.appearance = 1;
        } else {
            descriptor.appearance = 0;
        }
    }
    if (@available(iOS 18.0, *)) {
        if(@available(iOS 18.2, *)) {
            // 0 = normal, 2 = tinted mode, 3 = liquid glass (gray scale)
            descriptor.appearanceVariant = 0;
        }
        descriptor.specialIconOptions = 2;
    }
    
    // No IconServices border: the drawn border is a
    // light stroke baked into the icon, and the App
    // tab's own corner baking then re-clips it into
    // a visible white inset frame. The mask alone
    // gives the clean home-screen look.
    descriptor.drawBorder = NO;
    descriptor.shouldApplyMask = applyMask;
    
    if(style == Original) {
        [iconsNeedToGenerateOriginalIcon addObject:icon];
    }
    
    IFImage* ifImage = nil;
    @try {
        ifImage = [request generateImageReturningRecordIdentifiers:nil];
    } @catch(NSException* e) {
        NSLog(@"LCIcon iconservices: %@ exception %@", url.lastPathComponent, e.name);
        if(style == Original) {
            [iconsNeedToGenerateOriginalIcon removeObject:icon];
        }
        return nil;
    }
    CGImageRef imageRef = [ifImage CGImage];

    if(style == Original) {
        [iconsNeedToGenerateOriginalIcon removeObject:icon];
    }

    if(!imageRef) {
        return nil;
    }

    return [UIImage imageWithCGImage:imageRef];
}

@implementation UIImage(LiveContainer)

+ (instancetype)generateIconForBundleURL:(NSURL*)url style:(GeneratedIconStyle)style hasBorder:(BOOL)hasBorder {
    UIImage* image = LCIconServicesImage(url, style, hasBorder);
    if(image) return image;
    // IconServices could not produce an image for this bundle;
    // fall back to extracting the icon from its Assets.car.
    return LCFallbackIconForBundleURL(url, hasBorder);
}

// The guest's own icon artwork from its bundle, with only
// the system squircle corner applied. IconServices renders
// its masked output with the artwork inset inside a baked
// shadow margin, which reads as a dark ring around dark
// icons; the raw bundle art has no such margin. Raw routes
// first (loose icon files, then the asset catalog in the
// requested appearance); IconServices only when the bundle
// yields no usable raw art — its unmasked square output
// first, its masked rendering last.
+ (instancetype)rawIconForBundleURL:(NSURL*)url isDarkIcon:(BOOL)isDarkIcon {
    // Last-resort isolation: no stage of raw
    // extraction may throw into its caller. Any
    // escape degrades to the masked IconServices
    // rendering, then to nil.
    @try {
        return [self lcRawIconForBundleURL:url isDarkIcon:isDarkIcon];
    } @catch(NSException* e) {
        NSLog(@"LCIcon raw: %@ dark=%d exception %@, falling back", url.lastPathComponent, isDarkIcon, e.name);
        @try {
            return LCIconServicesImage(url, isDarkIcon ? Dark : Light, YES);
        } @catch(NSException* e2) {
            NSLog(@"LCIcon raw: %@ fallback exception %@", url.lastPathComponent, e2.name);
            return nil;
        }
    }
}

+ (instancetype)lcRawIconForBundleURL:(NSURL*)url isDarkIcon:(BOOL)isDarkIcon {
    UIImage* raw = nil;
    NSString* source = nil;
    if(!isDarkIcon) {
        raw = LCRawIconFromLooseFiles(url);
        source = @"loose";
        if(!raw) {
            raw = LCRawIconFromCatalog(url, NO);
            source = @"catalog";
        }
    } else {
        raw = LCRawIconFromCatalog(url, YES);
        source = @"catalog-dark";
    }
    if(raw) {
        NSLog(@"LCIcon raw: %@ dark=%d source=%@", url.lastPathComponent, isDarkIcon, source);
        return LCIconSystemCornerImage(raw);
    }
    UIImage* unmasked = LCIconServicesImage(url, isDarkIcon ? Dark : Light, NO);
    if(unmasked) {
        NSLog(@"LCIcon raw: %@ dark=%d source=iconservices-unmasked", url.lastPathComponent, isDarkIcon);
        return LCIconSystemCornerImage(unmasked);
    }
    if(isDarkIcon) {
        raw = LCRawIconFromLooseFiles(url) ?: LCRawIconFromCatalog(url, NO);
        if(raw) {
            NSLog(@"LCIcon raw: %@ dark=%d source=raw-light", url.lastPathComponent, isDarkIcon);
            return LCIconSystemCornerImage(raw);
        }
    }
    NSLog(@"LCIcon raw: %@ dark=%d source=iconservices-masked", url.lastPathComponent, isDarkIcon);
    return LCIconServicesImage(url, isDarkIcon ? Dark : Light, YES);
}

@end
