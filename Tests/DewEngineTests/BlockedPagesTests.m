// Chromium's own pages that fail to open in Dew (Sources/DewEngine/DewBlockedPages.h): the list, what Chromium's URL
// blocklist is given, and the chrome:// stand-in Dew's own loads open for a chrome-untrusted:// one. Spellings are
// Chromium's to read (E2E: UIDewPagesTests).
#import <XCTest/XCTest.h>

#import "DewBlockedPages.h"

@interface BlockedPagesTests : XCTestCase
@end

@implementation BlockedPagesTests

- (void)testTheListIsThePagesThatQuitOrFroze {
  NSArray* expected = @[
    @"chrome://history-sync-optin", @"chrome://managed-user-profile-notice", @"chrome://profile-customization",
    @"chrome://shopping-insights-side-panel.top-chrome", @"chrome://signin-dice-web-intercept.top-chrome",
    @"chrome://signout-confirmation", @"chrome://sync-confirmation", @"chrome://unexportable-keys-internals",
    @"chrome-untrusted://lens-overlay", @"chrome://bluetooth-internals",
  ];
  XCTAssertEqualObjects([NSSet setWithArray:DewBlockedEnginePageAddresses()], [NSSet setWithArray:expected]);
  XCTAssertEqual(DewBlockedEnginePageAddresses().count, expected.count, @"no page listed twice");
}

- (void)testTheBlocklistHasEveryPageAndTheStandIns {
  NSArray* filters = DewEngineURLBlocklist();
  for (NSString* page in DewBlockedEnginePageAddresses()) {
    XCTAssertTrue([filters containsObject:page], @"%@", page);
  }
  XCTAssertTrue([filters containsObject:@"chrome://lens-overlay"], @"lens-overlay's stand-in fails too");
  XCTAssertEqual(filters.count, DewBlockedEnginePageAddresses().count + 1, @"%@", filters);
  for (NSString* filter in filters) {
    XCTAssertEqual([filter rangeOfString:@"*"].location, NSNotFound, @"%@: no wildcard, only these pages", filter);
  }
}

- (void)testOnlyABlockedUntrustedPageHasAStandIn {
  XCTAssertEqualObjects(DewBlockedPageStandIn(@"chrome-untrusted", @"lens-overlay"), @"chrome://lens-overlay");
  XCTAssertNil(DewBlockedPageStandIn(@"chrome", @"history-sync-optin"), @"Chromium's blocklist turns it away itself");
  XCTAssertNil(DewBlockedPageStandIn(@"chrome-untrusted", @"print"), @"not a blocked page");
  XCTAssertNil(DewBlockedPageStandIn(@"chrome-untrusted", @""));
  XCTAssertNil(DewBlockedPageStandIn(@"https", @"lens-overlay"));
}

@end
