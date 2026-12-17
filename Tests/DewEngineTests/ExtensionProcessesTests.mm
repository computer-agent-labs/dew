// Chromium patch 0102's extension processes (Sources/DewEngine/Internal/DewExtensionProcesses.h) read for Task Manager:
// which of Dew's profiles each process's copy is, a private page's as its parent's, and what isn't the engine's list.
#import <XCTest/XCTest.h>

#include "DewExtensionProcesses.h"

using namespace dew::extprocesses;

@interface ExtensionProcessesTests : XCTestCase
@end

static NSString* RealPath(NSString* path) {
  char resolved[PATH_MAX];
  return realpath(path.fileSystemRepresentation, resolved) ? @(resolved) : path;
}

@implementation ExtensionProcessesTests

- (void)testEachProcessIsItsProfilesCopyAndOneInNoKnownProfileIsLeftOut {
  // Profiles' folders exist (a link in a path resolves only through ones that do).
  NSString* root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
  NSString* shared = [root stringByAppendingPathComponent:@"acct"];
  NSString* work = [root stringByAppendingPathComponent:@"acct.Isolated-work"];
  for (NSString* folder in @[ shared, work ]) {
    XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil]);
  }
  [self addTeardownBlock:^{
    [NSFileManager.defaultManager removeItemAtPath:root error:nil];
  }];
  // Chromium spells the folders its own way: through /private (realpath), with a trailing slash.
  NSString* json = [NSString
      stringWithFormat:@"["
                        "{\"process\":9,\"pid\":20,\"profile\":\"%@\",\"offTheRecord\":false,\"id\":\"reader\","
                        "\"name\":\"Reader\",\"component\":false},"
                        "{\"process\":12,\"pid\":21,\"profile\":\"%@/\",\"offTheRecord\":false,\"id\":\"reader\","
                        "\"name\":\"Reader\",\"component\":false},"
                        "{\"process\":13,\"pid\":22,\"profile\":\"%@\",\"offTheRecord\":true,\"id\":\"gemini\","
                        "\"name\":\"Gemini in Chrome\",\"component\":true},"
                        "{\"process\":14,\"pid\":23,\"profile\":\"/elsewhere/Default\",\"id\":\"other\",\"name\":\"Other\"},"
                        "{\"pid\":24,\"profile\":\"%@\",\"id\":\"no-process\",\"name\":\"No process\"},"
                        "\"not an item\""
                        "]",
                       RealPath(shared), RealPath(work), work, shared];
  NSArray<NSDictionary*>* items = Attribute(json, shared, @{@"work" : work});
  XCTAssertEqualObjects([items valueForKey:@"clientID"], (@[ @9, @12, @13 ]), @"one in no profile of Dew's, and junk, left out");
  XCTAssertEqualObjects([items valueForKey:@"profileID"], (@[ @"", @"work", @"work" ]),
                        @"the shared profile's, the workspace's, and a private page's copy as its parent profile's");
  XCTAssertEqualObjects(items[2][@"name"], @"Gemini in Chrome");
  XCTAssertEqualObjects(items[2][@"component"], @YES);
  XCTAssertEqualObjects(items[0][@"pid"], @20);
  XCTAssertNil(Attribute(@"{}", shared, @{}), @"not the engine's list");
  XCTAssertNil(Attribute(nil, shared, @{}));
}

@end
