// Which import install a website Chrome opened is credited to (Sources/DewEngine/Internal/DewQuietInstallOwner.h): of
// overlapping installs, the one heard from last, never whichever the dictionary lists first.
#import <XCTest/XCTest.h>

#include "DewQuietInstallOwner.h"

using dew::quietinstalls::SiteOwner;

@interface QuietInstallOwnerTests : XCTestCase
@end

@implementation QuietInstallOwnerTests

- (void)testTheInstallHeardFromLastOwnsAWebsite {
  XCTAssertNil(SiteOwner(@{}), @"no window open: nobody's");
  XCTAssertNil(SiteOwner(nil));
  XCTAssertEqualObjects(SiteOwner(@{@"aaaa" : @(10000)}), @"aaaa");
  // A installed (its window to 10 s after), B's store answer came 4 s later (its window to 14 s): B's onInstalled.
  // Both orders, so a dictionary's order can't decide it.
  XCTAssertEqualObjects(SiteOwner(@{@"aaaa" : @(10000), @"bbbb" : @(14000)}), @"bbbb");
  XCTAssertEqualObjects(SiteOwner(@{@"bbbb" : @(10000), @"aaaa" : @(14000)}), @"aaaa");
  XCTAssertEqualObjects(SiteOwner(@{@"zzzz" : @(9000), @"mmmm" : @(12000), @"cccc" : @(11000)}), @"mmmm");
  XCTAssertEqualObjects(SiteOwner(@{@"bbbb" : @(10000), @"aaaa" : @(10000)}), @"aaaa", @"a tie: the lower id, always");
}

@end
