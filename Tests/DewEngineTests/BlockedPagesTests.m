// Chromium's own pages fail to open in Dew, all but the few it needs (Sources/DewEngine/DewBlockedPages.h): what
// Chromium's URL blocklist and allow-list are given, the addresses that open the stand-in instead, and the stand-in's
// way back to the address it stands in for. Spellings are Chromium's to read (E2E: UIDewPagesTests).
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

- (void)testTheBlocklistIsEveryChromiumPage {
  XCTAssertEqualObjects(DewEngineURLBlocklist(), (@[ @"chrome://*", @"chrome-untrusted://*" ]));
}

- (void)testTheAllowListIsExtensionsPrintAndTheNotices {
  NSArray* expected = @[
    @"chrome://extensions", @"chrome://print", @"chrome-untrusted://print", @"chrome://credits", @"chrome://license",
  ];
  XCTAssertEqualObjects(DewEngineURLAllowlist(), expected);
  for (NSString* filter in DewEngineURLAllowlist()) {
    XCTAssertEqual([filter rangeOfString:@"*"].location, NSNotFound, @"%@: a host, never a wildcard", filter);
    XCTAssertFalse([DewBlockedEnginePageAddresses() containsObject:filter], @"%@: a page that quit Dew", filter);
  }
}

- (void)testWhatOpensTheStandIn {
  // Every chrome-untrusted:// page (lens-overlay aborts before any blocklist), DevTools' front end as a page.
  XCTAssertTrue(DewBlockedPageNeedsStandIn(@"chrome-untrusted", @"lens-overlay", @"/"));
  XCTAssertTrue(DewBlockedPageNeedsStandIn(@"chrome-untrusted", @"print", @"/"));
  XCTAssertTrue(DewBlockedPageNeedsStandIn(@"devtools", @"devtools", @"/bundled/inspector.html"));
  // Chromium's commands, and print preview's page opened as a page.
  for (NSString* host in @[ @"crash", @"kill", @"hang", @"quit", @"restart", @"inducebrowsercrashforrealz",
                            @"memory-pressure-critical", @"ignore", @"print" ]) {
    XCTAssertTrue(DewBlockedPageNeedsStandIn(@"chrome", host, @"/"), @"%@", host);
  }
  XCTAssertTrue(DewBlockedPageNeedsStandIn(@"chrome", @"crash", @"/browser/use-after-free"));
  XCTAssertTrue(DewBlockedPageNeedsStandIn(@"about", @"", @"crash"), @"about:crash is chrome://crash");
  XCTAssertTrue(DewBlockedPageNeedsStandIn(@"about", @"", @"Kill/"));
  // The blocklist turns the rest away itself; allowed pages and websites open.
  for (NSString* host in @[ @"settings", @"version", @"extensions", @"credits", @"history-sync-optin", @"new-tab-page" ]) {
    XCTAssertFalse(DewBlockedPageNeedsStandIn(@"chrome", host, @"/"), @"%@", host);
  }
  XCTAssertFalse(DewBlockedPageNeedsStandIn(@"chrome", DewBlockedPageStandInHost, @"/"), @"the stand-in itself");
  XCTAssertFalse(DewBlockedPageNeedsStandIn(@"about", @"", @"blank"));
  XCTAssertFalse(DewBlockedPageNeedsStandIn(@"about", @"", @"srcdoc"));
  XCTAssertFalse(DewBlockedPageNeedsStandIn(@"https", @"crash", @"/"));
  XCTAssertFalse(DewBlockedPageNeedsStandIn(@"chrome-extension", @"abcdefghijklmnop", @"/options.html"));
}

- (void)testNewTabPages {
  XCTAssertTrue(DewIsEngineNewTabPage(@"chrome", @"newtab"));
  XCTAssertTrue(DewIsEngineNewTabPage(@"chrome", @"new-tab-page"));
  XCTAssertTrue(DewIsEngineNewTabPage(@"chrome", @"new-tab-page-third-party"));
  XCTAssertFalse(DewIsEngineNewTabPage(@"chrome", @"settings"));
  XCTAssertFalse(DewIsEngineNewTabPage(@"https", @"newtab"));
}

- (void)testTheStandInReportsTheAddressItStandsIn {
  for (NSString* address in @[ @"chrome://crash", @"chrome-untrusted://print/", @"devtools://devtools/bundled/inspector.html?a=1&b=%20#x",
                               @"view-source:chrome://kill", @"about:crash" ]) {
    NSString* standIn = DewBlockedPageStandInAddress(address);
    XCTAssertTrue([standIn hasPrefix:@"chrome://dew-blocked/?"], @"%@", standIn);
    NSURL* standInURL = [NSURL URLWithString:standIn];
    XCTAssertNotNil(standInURL, @"%@", standIn);
    XCTAssertNil(standInURL.fragment, @"%@: the address is all in the query", standIn);
    XCTAssertEqualObjects(DewBlockedPageShownURL(standInURL).absoluteString, address);
    XCTAssertEqualObjects(DewBlockedPageShownTitle(standIn), address, @"its error page's title");
  }
}

- (void)testAnythingElseIsReportedAsItIs {
  NSURL* site = [NSURL URLWithString:@"https://example.com/?chrome://crash"];
  XCTAssertEqualObjects(DewBlockedPageShownURL(site), site);
  NSURL* settings = [NSURL URLWithString:@"chrome://settings/"];
  XCTAssertEqualObjects(DewBlockedPageShownURL(settings), settings);
  NSURL* empty = [NSURL URLWithString:@"chrome://dew-blocked/"];
  XCTAssertEqualObjects(DewBlockedPageShownURL(empty), empty, @"nothing to stand in for");
  XCTAssertNil(DewBlockedPageShownURL(nil));
  XCTAssertEqualObjects(DewBlockedPageShownTitle(@"Extensions"), @"Extensions");
  XCTAssertNil(DewBlockedPageShownTitle(nil));
}

@end
