// The Dew patches' exports are found by their names, dew_NAME (DewPatchExports.h); this test bundle exports a stand-in.
#import <XCTest/XCTest.h>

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

@end
