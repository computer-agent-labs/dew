// The Dew patches' exports are found by their names, dew_NAME (DewPatchExports.h); this test bundle exports a stand-in.
// The engine framework's Info.plist labels likewise: Dew<Name> (DewEngineInfo.h).
#import <XCTest/XCTest.h>

#import "DewEngineInfo.h"
#include "DewPatchExports.h"

extern "C" __attribute__((used, visibility("default"))) int dew_patch_exports_test_v1() { return 1; }

@interface PatchExportsTests : XCTestCase
@end

@implementation PatchExportsTests

- (void)testAnExportIsFoundByItsDewNameAndNoImageFindsNothing {
  using Fn = int (*)();
  auto call = [](const char* name) {
    auto fn = reinterpret_cast<Fn>(dew::PatchExport(RTLD_DEFAULT, name));
    return fn ? fn() : 0;
  };
  XCTAssertEqual(call("patch_exports_test_v1"), 1);
  XCTAssertEqual(call("patch_exports_test_none_v1"), 0);  // an engine without the patch
  XCTAssertEqual(dew::PatchExport(nullptr, "patch_exports_test_v1"), nullptr);  // no framework loaded
}

- (void)testAnEngineReportsItsPatchesFromItsLabels {
  // Written and read back as files, the way DewEngineCore.mm reads the framework's Info.plist.
  NSString* folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
  [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
  auto engine = [&](NSDictionary* labels) {
    NSString* path = [folder stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    XCTAssertTrue([labels writeToURL:[NSURL fileURLWithPath:path] error:nil]);
    return [NSDictionary dictionaryWithContentsOfFile:path];
  };
  NSArray* patches = @[ @"0001-single-tab", @"0022-external-message-pump-returns-when-idle" ];

  NSDictionary* official = engine(@{@"DewChromiumPatches" : patches, @"DewEngineBuild" : @"official"});
  XCTAssertEqualObjects(dew::EngineInfoPatches(official), patches);
  XCTAssertEqualObjects(dew::EngineInfoLabel(official, @"EngineBuild"), @"official");

  XCTAssertEqualObjects(dew::EngineInfoPatches(engine(@{@"CFBundleShortVersionString" : @"158.0.3"})), @[]);  // stock
  XCTAssertEqualObjects(dew::EngineInfoPatches(nil), @[]);                                       // no plist
  XCTAssertEqualObjects(dew::EngineInfoPatches(engine(@{@"DewChromiumPatches" : @"x"})), @[]);  // not a list
  [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
}

@end
