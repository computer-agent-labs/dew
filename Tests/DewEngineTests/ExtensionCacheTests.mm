// Per-extension manifest/icon cache and PNG fast-path (Sources/DewEngine/Internal/DewExtensionCache.h):
// PNG files skip bitmap decode+re-encode, non-PNG images still convert to PNG, packed extensions hit cache with zero
// disk I/O across refreshes while preserving action default icons, and unpacked extensions invalidate immediately on
// in-place manifest or icon edits.
#import <XCTest/XCTest.h>

#include "DewExtensionCache.h"

using namespace dew::extcache;

static NSData* MakeBitmapData(NSBitmapImageFileType type, NSColor* color, NSInteger size) {
  NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                  pixelsWide:size
                                                                  pixelsHigh:size
                                                               bitsPerSample:8
                                                             samplesPerPixel:4
                                                                    hasAlpha:YES
                                                                    isPlanar:NO
                                                              colorSpaceName:NSCalibratedRGBColorSpace
                                                                 bytesPerRow:0
                                                                bitsPerPixel:0];
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
  [color setFill];
  NSRectFill(NSMakeRect(0, 0, size, size));
  [NSGraphicsContext restoreGraphicsState];
  return [rep representationUsingType:type properties:@{}];
}

@interface ExtensionCacheTests : XCTestCase
@end

@implementation ExtensionCacheTests {
  NSString* _tempDir;
}

- (void)setUp {
  [super setUp];
  _tempDir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
  [NSFileManager.defaultManager createDirectoryAtPath:_tempDir withIntermediateDirectories:YES attributes:nil error:nil];
}

- (void)tearDown {
  if (_tempDir.length) {
    [NSFileManager.defaultManager removeItemAtPath:_tempDir error:nil];
  }
  [super tearDown];
}

- (NSString*)writeFile:(NSString*)rel inDir:(NSString*)dir data:(NSData*)data {
  NSString* full = [dir stringByAppendingPathComponent:rel];
  [NSFileManager.defaultManager createDirectoryAtPath:full.stringByDeletingLastPathComponent
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  [data writeToFile:full atomically:YES];
  return full;
}

- (void)testPNGFastPathReturnsRawBytesAndNonPNGConvertsToPNG {
  // Append a distinct marker byte after a real PNG so re-encoding would produce different bytes.
  NSMutableData* pngWithMarker = [MakeBitmapData(NSBitmapImageFileTypePNG, NSColor.redColor, 4) mutableCopy];
  const uint8_t marker = 0x5A;
  [pngWithMarker appendBytes:&marker length:1];
  XCTAssertTrue(IsPNGData(pngWithMarker));
  NSData* fast = NormalizeIconDataToPNG(pngWithMarker);
  XCTAssertEqual(fast, pngWithMarker, @"valid PNG fast-paths and returns raw data without decode+re-encode");

  // Non-PNG format (JPEG): falls back to NSBitmapImageRep and normalizes to PNG.
  NSData* jpeg = MakeBitmapData(NSBitmapImageFileTypeJPEG, NSColor.blueColor, 4);
  XCTAssertFalse(IsPNGData(jpeg));
  NSData* converted = NormalizeIconDataToPNG(jpeg);
  XCTAssertNotNil(converted);
  XCTAssertTrue(IsPNGData(converted), @"non-PNG image is converted to PNG");
  XCTAssertNotNil([NSBitmapImageRep imageRepWithData:converted]);

  // Empty, invalid non-image, and truncated/corrupt PNGs return nil.
  XCTAssertNil(NormalizeIconDataToPNG([NSData data]));
  XCTAssertNil(NormalizeIconDataToPNG([@"not an image" dataUsingEncoding:NSUTF8StringEncoding]));
  const uint8_t sigOnly[8] = {0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A};
  NSData* headerOnly = [NSData dataWithBytes:sigOnly length:sizeof(sigOnly)];
  XCTAssertFalse(IsPNGData(headerOnly));
  XCTAssertNil(NormalizeIconDataToPNG(headerOnly), @"8-byte PNG signature alone must not fast-path");
  NSData* realPNG = MakeBitmapData(NSBitmapImageFileTypePNG, NSColor.redColor, 8);
  NSData* truncatedMidStream = [realPNG subdataWithRange:NSMakeRange(0, realPNG.length / 2)];
  XCTAssertFalse(IsPNGData(truncatedMidStream), @"truncated PNG missing IEND must fail validation");
  XCTAssertNil(NormalizeIconDataToPNG(truncatedMidStream), @"truncated PNG returns nil");
}

- (void)testCorruptPrimaryPNGFallsBackToActionDefaultIcon {
  NSString* extDir = [_tempDir stringByAppendingPathComponent:@"corrupt_primary"];
  const uint8_t sigOnly[8] = {0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A};
  NSData* corrupt = [NSData dataWithBytes:sigOnly length:sizeof(sigOnly)];
  NSData* fallback = MakeBitmapData(NSBitmapImageFileTypePNG, NSColor.cyanColor, 8);
  NSString* manifest = @"{\"manifest_version\":3,\"name\":\"Corrupt\",\"version\":\"1.0\","
                        "\"icons\":{\"128\":\"corrupt.png\"},"
                        "\"action\":{\"default_icon\":{\"128\":\"fallback.png\"}}}";
  [self writeFile:@"manifest.json" inDir:extDir data:[manifest dataUsingEncoding:NSUTF8StringEncoding]];
  [self writeFile:@"corrupt.png" inDir:extDir data:corrupt];
  [self writeFile:@"fallback.png" inDir:extDir data:fallback];

  ExtensionManifestCache cache;
  LookupResult r = cache.LookupOrLoad(@"corrupt", @"/profile", @"1.0", @"", false, ^NSString* { return extDir; });
  XCTAssertEqualObjects(r.iconPNG, fallback, @"corrupt primary PNG falls back to action.default_icon");
}

- (void)testPackedExtensionCachesManifestIconAndActionDefaultIconAcrossRefreshes {
  NSString* extDirV1 = [_tempDir stringByAppendingPathComponent:@"ext1_v1"];
  NSString* extDirV2 = [_tempDir stringByAppendingPathComponent:@"ext1_v2"];
  NSData* iconV1 = MakeBitmapData(NSBitmapImageFileTypePNG, NSColor.redColor, 8);
  NSData* actionV1 = MakeBitmapData(NSBitmapImageFileTypePNG, NSColor.greenColor, 8);
  NSData* iconV2 = MakeBitmapData(NSBitmapImageFileTypePNG, NSColor.blueColor, 12);
  NSData* actionV2 = MakeBitmapData(NSBitmapImageFileTypePNG, NSColor.yellowColor, 12);

  NSString* manifestV1 = @"{\"manifest_version\":3,\"name\":\"Ext\",\"version\":\"1.0\","
                          "\"icons\":{\"128\":\"icon.png\"},"
                          "\"action\":{\"default_popup\":\"popup.html\",\"default_icon\":{\"128\":\"action.png\"}},"
                          "\"content_scripts\":[{\"matches\":[\"https://example.com/*\"]}]}";
  NSString* manifestV2 = @"{\"manifest_version\":3,\"name\":\"Ext\",\"version\":\"2.0\","
                          "\"icons\":{\"128\":\"icon2.png\"},"
                          "\"action\":{\"default_popup\":\"popup2.html\",\"default_icon\":{\"128\":\"action2.png\"}}}";
  [self writeFile:@"manifest.json" inDir:extDirV1 data:[manifestV1 dataUsingEncoding:NSUTF8StringEncoding]];
  [self writeFile:@"icon.png" inDir:extDirV1 data:iconV1];
  [self writeFile:@"action.png" inDir:extDirV1 data:actionV1];
  [self writeFile:@"manifest.json" inDir:extDirV2 data:[manifestV2 dataUsingEncoding:NSUTF8StringEncoding]];
  [self writeFile:@"icon2.png" inDir:extDirV2 data:iconV2];
  [self writeFile:@"action2.png" inDir:extDirV2 data:actionV2];

  ExtensionManifestCache cache;
  __block int resolveCalls = 0;

  LookupResult r1 = cache.LookupOrLoad(@"ext1", @"/profile", @"1.0", @"", false, ^NSString* {
    resolveCalls++;
    return extDirV1;
  });
  XCTAssertFalse(r1.cacheHit);
  XCTAssertEqual(resolveCalls, 1);
  XCTAssertTrue(r1.hasPopup);
  XCTAssertEqualObjects(r1.popupPath, @"popup.html");
  XCTAssertEqualObjects(r1.contentScriptMatches, @[ @"https://example.com/*" ]);
  XCTAssertEqualObjects(r1.iconPNG, iconV1);

  XCTAssertEqualObjects(cache.ActionDefaultIcon(@"ext1"), actionV1);
  XCTAssertEqual(cache.actionIconLoads(), (uint64_t)1);

  // Subsequent refresh with the same version skips resolveDir, manifest read, PNG read, and preserves action default icon.
  LookupResult r2 = cache.LookupOrLoad(@"ext1", @"/profile", @"1.0", @"", false, ^NSString* {
    resolveCalls++;
    return extDirV1;
  });
  XCTAssertTrue(r2.cacheHit);
  XCTAssertEqual(resolveCalls, 1, @"cache hit must not resolve directory or hit disk");
  XCTAssertEqualObjects(r2.iconPNG, iconV1);
  XCTAssertEqualObjects(cache.ActionDefaultIcon(@"ext1"), actionV1);
  XCTAssertEqual(cache.actionIconLoads(), (uint64_t)1, @"action default icon preserved across unchanged refresh");

  // Version change invalidates both manifest/icon and action default icon.
  LookupResult r3 = cache.LookupOrLoad(@"ext1", @"/profile", @"2.0", @"", false, ^NSString* {
    resolveCalls++;
    return extDirV2;
  });
  XCTAssertFalse(r3.cacheHit);
  XCTAssertEqual(resolveCalls, 2);
  XCTAssertEqualObjects(r3.popupPath, @"popup2.html");
  XCTAssertEqualObjects(r3.iconPNG, iconV2);
  XCTAssertEqualObjects(cache.ActionDefaultIcon(@"ext1"), actionV2);
  XCTAssertEqual(cache.actionIconLoads(), (uint64_t)2);

  // Prune drops uninstalled extensions.
  cache.PruneNotIn([NSSet setWithArray:@[ @"other" ]]);
  XCTAssertEqual(cache.count(), (size_t)0);
  XCTAssertNil(cache.ActionDefaultIcon(@"ext1"));
}

- (void)testUnpackedExtensionInvalidatesOnInPlaceManifestOrIconEdit {
  NSString* devDir = [_tempDir stringByAppendingPathComponent:@"dev_ext"];
  NSData* iconA = MakeBitmapData(NSBitmapImageFileTypePNG, NSColor.redColor, 4);
  NSData* iconB = MakeBitmapData(NSBitmapImageFileTypePNG, NSColor.blueColor, 16);
  NSData* actionA = MakeBitmapData(NSBitmapImageFileTypePNG, NSColor.greenColor, 4);
  NSData* actionB = MakeBitmapData(NSBitmapImageFileTypePNG, NSColor.orangeColor, 16);

  NSString* manifestA = @"{\"manifest_version\":3,\"name\":\"Dev\",\"version\":\"0.1\","
                         "\"icons\":{\"128\":\"icon.png\"},"
                         "\"action\":{\"default_popup\":\"a.html\",\"default_icon\":\"action.png\"}}";
  [self writeFile:@"manifest.json" inDir:devDir data:[manifestA dataUsingEncoding:NSUTF8StringEncoding]];
  [self writeFile:@"icon.png" inDir:devDir data:iconA];
  [self writeFile:@"action.png" inDir:devDir data:actionA];

  ExtensionManifestCache cache;
  LookupResult r1 = cache.LookupOrLoad(@"dev1", @"/profile", @"0.1", devDir, true, ^NSString* { return devDir; });
  XCTAssertFalse(r1.cacheHit);
  XCTAssertEqualObjects(r1.popupPath, @"a.html");
  XCTAssertEqualObjects(r1.iconPNG, iconA);
  XCTAssertEqualObjects(cache.ActionDefaultIcon(@"dev1"), actionA);

  // Unchanged files on disk: cache hit.
  LookupResult r2 = cache.LookupOrLoad(@"dev1", @"/profile", @"0.1", devDir, true, ^NSString* { return devDir; });
  XCTAssertTrue(r2.cacheHit);

  // In-place manifest edit with the same version string: detected via stat and reloaded.
  NSString* manifestB = @"{\"manifest_version\":3,\"name\":\"Dev\",\"version\":\"0.1\","
                         "\"icons\":{\"128\":\"icon.png\"},"
                         "\"action\":{\"default_popup\":\"updated-popup.html\",\"default_icon\":\"action.png\"}}";
  [self writeFile:@"manifest.json" inDir:devDir data:[manifestB dataUsingEncoding:NSUTF8StringEncoding]];
  LookupResult r3 = cache.LookupOrLoad(@"dev1", @"/profile", @"0.1", devDir, true, ^NSString* { return devDir; });
  XCTAssertFalse(r3.cacheHit, @"in-place manifest.json edit must invalidate unpacked cache");
  XCTAssertEqualObjects(r3.popupPath, @"updated-popup.html");

  // In-place icon edit without touching manifest.json: detected via icon stat.
  [self writeFile:@"icon.png" inDir:devDir data:iconB];
  LookupResult r4 = cache.LookupOrLoad(@"dev1", @"/profile", @"0.1", devDir, true, ^NSString* { return devDir; });
  XCTAssertFalse(r4.cacheHit, @"in-place icon edit must invalidate unpacked cache");
  XCTAssertEqualObjects(r4.iconPNG, iconB);

  // In-place action default_icon edit without touching manifest.json or icon.png: ActionDefaultIcon picks it up.
  XCTAssertEqualObjects(cache.ActionDefaultIcon(@"dev1"), actionA);
  [self writeFile:@"action.png" inDir:devDir data:actionB];
  XCTAssertEqualObjects(cache.ActionDefaultIcon(@"dev1"), actionB);
}

- (void)testActionDefaultIconReusesExtensionIconWhenPathsMatch {
  NSString* extDir = [_tempDir stringByAppendingPathComponent:@"shared_icon"];
  NSData* icon = MakeBitmapData(NSBitmapImageFileTypePNG, NSColor.purpleColor, 8);
  NSString* manifest = @"{\"manifest_version\":3,\"name\":\"Shared\",\"version\":\"1.0\","
                        "\"icons\":{\"128\":\"shared.png\"},"
                        "\"action\":{\"default_icon\":{\"128\":\"shared.png\"}}}";
  [self writeFile:@"manifest.json" inDir:extDir data:[manifest dataUsingEncoding:NSUTF8StringEncoding]];
  [self writeFile:@"shared.png" inDir:extDir data:icon];

  ExtensionManifestCache cache;
  LookupResult r = cache.LookupOrLoad(@"shared", @"/profile", @"1.0", @"", false, ^NSString* { return extDir; });
  XCTAssertEqualObjects(r.iconPNG, icon);
  XCTAssertEqualObjects(cache.ActionDefaultIcon(@"shared"), icon);
  XCTAssertEqual(cache.actionIconLoads(), (uint64_t)0, @"same path reuses iconPNG without a second disk read");
}

@end
