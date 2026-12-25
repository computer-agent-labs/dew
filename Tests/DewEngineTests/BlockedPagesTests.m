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

- (void)testTheAllowListIsExtensionsAndPrint {
  NSArray* expected = @[ @"chrome://extensions", @"chrome://print", @"chrome-untrusted://print" ];
  XCTAssertEqualObjects(DewEngineURLAllowlist(), expected);
  // Chromium's open-source notices fail like the rest: Dew shows them at dew://acknowledgements.
  for (NSString* notices in @[ @"chrome://credits", @"chrome://license" ]) {
    XCTAssertFalse([DewEngineURLAllowlist() containsObject:notices], @"%@", notices);
  }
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
  // Chromium reads about:<rest> as chrome:<rest>, slashes or not: about://kill is chrome://kill.
  XCTAssertTrue(DewBlockedPageNeedsStandIn(@"about", @"", @"//kill"), @"about://kill");
  XCTAssertTrue(DewBlockedPageNeedsStandIn(@"about", @"", @"/quit"), @"about:/quit");
  XCTAssertTrue(DewBlockedPageNeedsStandIn(@"about", @"", @"\\\\inducebrowsercrashforrealz"), @"about:\\\\…");
  XCTAssertTrue(DewBlockedPageNeedsStandIn(@"about", @"kill", @"/"), @"about://kill read with a host");
  XCTAssertTrue(DewBlockedPageNeedsStandIn(@"about", @"", @"//crash/browser/use-after-free"));
  XCTAssertTrue(DewBlockedPageNeedsStandIn(@"about", @"", @"%6Bill"), @"escaped, as Chromium unescapes a host");
  XCTAssertFalse(DewBlockedPageNeedsStandIn(@"about", @"", @"//blank"));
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

- (void)testWhatOpensTheStandInAsText {
  // The text form (`DewBlockedAddressNeedsStandIn`) agrees with the parsed one on every spelling the E2E types.
  for (NSString* address in @[ @"chrome://kill", @"chrome://crash", @"CHROME://KILL/?x=1", @"chrome:kill", @"chrome:/quit",
                               @"chrome://crash/rust", @"chrome://print", @"chrome://print/#x", @"chrome-untrusted://print/",
                               @"chrome-untrusted://lens-overlay", @"devtools://devtools/bundled/devtools_app.html",
                               @"about:crash", @"about://kill", @"about:/crash", @"ABOUT://Quit/", @"about:kill?x=1",
                               @"view-source:chrome://kill", @"view-source:about://kill", @" chrome://hang ",
                               @"chrome://user@kill", @"chrome://kill:80/", @"chrome://u:p@quit/" ]) {
    XCTAssertTrue(DewBlockedAddressNeedsStandIn(address), @"%@", address);
  }
  for (NSString* address in @[ @"chrome://settings", @"chrome://extensions", @"chrome://credits", @"chrome://new-tab-page",
                               @"chrome://dew-blocked/?chrome%3A%2F%2Fkill", @"chrome://printing", @"about:blank",
                               @"about://blank", @"about:srcdoc", @"https://crash/", @"https://example.com/?chrome://kill",
                               @"dew://newpage", @"javascript:alert(1)", @"kill", @"", @":kill",
                               @"chrome://kill@settings/", @"chrome://settings:80/kill" ]) {
    XCTAssertFalse(DewBlockedAddressNeedsStandIn(address), @"%@", address);
  }
}

- (void)testWhatAPrivatePageIsNeverMadeOn {
  for (NSString* host in @[ @"apps", @"chrome-signin", @"extensions", @"help", @"history", @"password-manager", @"settings" ]) {
    XCTAssertTrue(DewPageNeverOffTheRecord(@"chrome", host, @"/"), @"%@", host);
    XCTAssertTrue(DewPageNeverOffTheRecord(@"about", @"", host), @"about:%@ is chrome://%@", host, host);
  }
  XCTAssertTrue(DewPageNeverOffTheRecord(@"about", @"", @"//settings/passwords"));
  XCTAssertFalse(DewPageNeverOffTheRecord(@"chrome", @"version", @"/"));
  XCTAssertFalse(DewPageNeverOffTheRecord(@"chrome", DewBlockedPageStandInHost, @"/"), @"the stand-in itself");
  XCTAssertFalse(DewPageNeverOffTheRecord(@"about", @"", @"blank"));
  XCTAssertFalse(DewPageNeverOffTheRecord(@"https", @"settings", @"/"));
  XCTAssertFalse(DewPageNeverOffTheRecord(@"chrome-extension", @"extensions", @"/"));
}

- (void)testNewTabPages {
  XCTAssertTrue(DewIsEngineNewTabPage(@"chrome", @"newtab", @"/"));
  XCTAssertTrue(DewIsEngineNewTabPage(@"chrome", @"new-tab-page", @"/"));
  XCTAssertTrue(DewIsEngineNewTabPage(@"chrome", @"new-tab-page-third-party", @"/"));
  XCTAssertFalse(DewIsEngineNewTabPage(@"chrome", @"settings", @"/"));
  XCTAssertFalse(DewIsEngineNewTabPage(@"https", @"newtab", @"/"));
  // about:<x> is Chromium's chrome://<x>, slashes or not.
  XCTAssertTrue(DewIsEngineNewTabPage(@"about", @"", @"newtab"));
  XCTAssertTrue(DewIsEngineNewTabPage(@"about", @"", @"//new-tab-page/"));
  XCTAssertFalse(DewIsEngineNewTabPage(@"about", @"", @"blank"));
  XCTAssertFalse(DewIsEngineNewTabPage(@"about", @"", @"settings"));
}

- (void)testTheStandInReportsTheAddressItStandsIn {
  NSArray* anywhere = @[ @"chrome://crash", @"chrome-untrusted://print/", @"devtools://devtools/bundled/inspector.html?a=1&b=%20#x",
                         @"view-source:chrome://kill", @"about:crash", @"about://kill", @"view-source:about://kill",
                         @"chrome://u:p@quit/" ];
  // In a private page only: any other page opens these themselves.
  NSArray* privateOnly = @[ @"chrome://extensions/?id=abc", @"view-source:chrome://extensions", @"about:settings", @"chrome://history" ];
  for (NSString* address in [anywhere arrayByAddingObjectsFromArray:privateOnly]) {
    NSString* standIn = DewBlockedPageStandInAddress(address);
    XCTAssertTrue([standIn hasPrefix:@"chrome://dew-blocked/?"], @"%@", standIn);
    NSURL* standInURL = [NSURL URLWithString:standIn];
    XCTAssertNotNil(standInURL, @"%@", standIn);
    XCTAssertNil(standInURL.fragment, @"%@: the address is all in the query", standIn);
    XCTAssertEqualObjects(DewBlockedPageShownURL(standInURL, YES).absoluteString, address);
    XCTAssertEqualObjects(DewBlockedPageShownTitle(standIn, YES), address, @"its error page's title");
    NSString* shown = [privateOnly containsObject:address] ? standIn : address;
    XCTAssertEqualObjects(DewBlockedPageShownURL(standInURL, NO).absoluteString, shown, @"%@: not private", address);
    XCTAssertEqualObjects(DewBlockedPageShownTitle(standIn, NO), shown, @"%@: its title, not private", address);
  }
}

- (void)testAStandInForAnythingElseIsReportedAsItIs {
  // Anyone can type or open chrome://dew-blocked/?<x>: only an address that opens the stand-in itself is reported back,
  // never a website, a Dew page or a script the page never loaded.
  for (NSString* address in @[ @"https://bank.example/login", @"dew://newpage", @"javascript:alert(1)", @"chrome://version",
                               @"about:blank", @"file:///etc/hosts" ]) {
    NSString* standIn = DewBlockedPageStandInAddress(address);
    NSURL* standInURL = [NSURL URLWithString:standIn];
    XCTAssertNotNil(standInURL, @"%@", standIn);
    for (NSNumber* offTheRecord in @[ @NO, @YES ]) {
      XCTAssertEqualObjects(DewBlockedPageShownURL(standInURL, offTheRecord.boolValue), standInURL, @"%@", address);
      XCTAssertEqualObjects(DewBlockedPageShownTitle(standIn, offTheRecord.boolValue), standIn, @"%@: its title too", address);
    }
  }
}

- (void)testAnythingElseIsReportedAsItIs {
  NSURL* site = [NSURL URLWithString:@"https://example.com/?chrome://crash"];
  XCTAssertEqualObjects(DewBlockedPageShownURL(site, YES), site);
  NSURL* settings = [NSURL URLWithString:@"chrome://settings/"];
  XCTAssertEqualObjects(DewBlockedPageShownURL(settings, YES), settings);
  NSURL* empty = [NSURL URLWithString:@"chrome://dew-blocked/"];
  XCTAssertEqualObjects(DewBlockedPageShownURL(empty, YES), empty, @"nothing to stand in for");
  XCTAssertNil(DewBlockedPageShownURL(nil, YES));
  XCTAssertEqualObjects(DewBlockedPageShownTitle(@"Extensions", YES), @"Extensions");
  XCTAssertNil(DewBlockedPageShownTitle(nil, YES));
}

@end
