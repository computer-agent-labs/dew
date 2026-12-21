// Who answers an extension prompt Chromium asks Dew (Sources/DewEngine/Internal/DewExtensionPromptMatch.h): Dew's own
// decisions match only the prompt they were made for, everything else goes to the person or is declined.
#import <XCTest/XCTest.h>

#include "DewExtensionPromptMatch.h"

using namespace dew::extprompts;

namespace {

constexpr const char* kExt = "ddkjiahejlhfcafbddmgiahcphecmpfh";
constexpr const char* kOther = "iaajhghcncklkdkaogjfjhklnlamnien";
constexpr double kNow = 100;

Expectation Expect(const char* kind, const char* extension_id = kExt) {
  Expectation e;
  e.kind = kind;
  e.extension_id = extension_id;
  e.page_browser_id = 7;
  e.page_live = true;
  e.page_internal = true;
  e.profile_path = "/data/Chromium/Default";
  e.until = kNow + 10;
  return e;
}

Prompt Ask(const char* kind, int browser_id, const char* extension_id = kExt) {
  Prompt p;
  p.kind = kind;
  p.extension_id = extension_id;
  p.browser_id = browser_id;
  p.profile_path = "/data/Chromium/Default";
  return p;
}

}  // namespace

@interface ExtensionPromptMatchTests : XCTestCase
@end

@implementation ExtensionPromptMatchTests

// The decisions Dew made itself: exactly that prompt, from that internal page (a removal: from its profile).
- (void)testExpectationMatchesOnlyItsOwnPrompt {
  XCTAssertTrue(FitOf(Expect("install"), Ask("install", 7), kNow) == Fit::kMatch);
  XCTAssertTrue(FitOf(Expect("reenable"), Ask("reenable", 7), kNow) == Fit::kMatch);
  XCTAssertTrue(FitOf(Expect("uninstall"), Ask("uninstall", 0), kNow) == Fit::kMatch);
  XCTAssertTrue(FitOf(Expect("install", ""), Ask("install", 7, kOther), kNow) == Fit::kMatch);  // the CRX test's

  // Anything else is not Dew's to answer, and leaves the expectation waiting (kSkip, not used up).
  struct Row {
    const char* name;
    Expectation e;
    Prompt p;
  };
  Prompt otherProfile = Ask("uninstall", 0);
  otherProfile.profile_path = "/data/Chromium/Profile 2";
  Prompt askedByExtension = Ask("uninstall", 0);
  askedByExtension.triggering_extension_id = kOther;  // management.uninstall(X) or X's uninstallSelf
  Expectation publicPage = Expect("install");
  publicPage.page_internal = false;
  const Row rows[] = {
      {"another kind", Expect("install"), Ask("permissions", 7)},
      {"another extension", Expect("install"), Ask("install", 7, kOther)},
      {"another page", Expect("install"), Ask("install", 8)},
      {"no page for an install", Expect("install"), Ask("install", 0)},
      {"a removal from another profile", Expect("uninstall"), otherProfile},
      {"a removal asked by an extension", Expect("uninstall"), askedByExtension},
      {"a removal from a page", Expect("uninstall"), Ask("uninstall", 9)},
      {"an expectation on a page that isn't internal", publicPage, Ask("install", 7)},
  };
  for (const Row& row : rows) {
    XCTAssertTrue(FitOf(row.e, row.p, kNow) == Fit::kSkip, @"%s", row.name);
  }

  // Expired, or its page gone: dropped, never matched.
  Expectation closed = Expect("install");
  closed.page_live = false;
  XCTAssertTrue(FitOf(closed, Ask("install", 7), kNow) == Fit::kDrop);
  XCTAssertTrue(FitOf(Expect("install"), Ask("install", 7), kNow + 11) == Fit::kDrop);
}

// A prompt no expectation took: from an internal page (even one that has closed) nobody may say yes; quitting aborts.
- (void)testUnexpectedPromptsRoute {
  for (const char* kind : {"install", "reenable", "permissions", "uninstall", "reload"}) {
    XCTAssertTrue(RouteOf(kind, true, true, false) == Route::kDecline, @"%s", kind);
    XCTAssertTrue(RouteOf(kind, false, true, false) == Route::kDecline, @"%s, page closed", kind);
    XCTAssertTrue(RouteOf(kind, true, false, true) == Route::kAbort, @"%s, quitting", kind);
  }
  XCTAssertTrue(RouteOf("install", true, false, false) == Route::kPageInstall);
  XCTAssertTrue(RouteOf("install", false, false, false) == Route::kInstallRequest);
  XCTAssertTrue(RouteOf("reenable", false, false, false) == Route::kPermissionPrompt);
  XCTAssertTrue(RouteOf("uninstall", false, false, false) == Route::kRemovalPrompt);
  // A reload is about its page alone: with the page gone nobody answers, and it's never taken for an install.
  XCTAssertTrue(RouteOf("reload", true, false, false) == Route::kReloadPrompt);
  XCTAssertTrue(RouteOf("reload", false, false, false) == Route::kAbort, @"reload, page gone");
}

// A theme, or a manifest Dew can't read that may be one, is caught; a readable non-theme isn't, even naming "theme".
- (void)testPossibleTheme {
  XCTAssertTrue(IsPossibleTheme(true, true, true), @"a theme");
  XCTAssertFalse(IsPossibleTheme(true, false, false), @"an extension");
  XCTAssertFalse(IsPossibleTheme(true, false, true), @"a readable extension whose text has \"theme\" (a nested key)");
  XCTAssertTrue(IsPossibleTheme(false, false, true), @"a manifest Dew can't read (comments), with the theme key");
  XCTAssertFalse(IsPossibleTheme(false, false, false), @"a manifest Dew can't read, without it");
}

// Chrome installs a Web Store theme without asking anyone: Dew declines one, also on a private page, before it could
// reach Chrome. A private page's extension is Dew's to ask (Chrome can't install there); any other goes on to Chrome.
- (void)testStoreCallDeclinesThemesAndKeepsPrivatePagesFromChrome {
  XCTAssertTrue(StoreCallOf(true, false) == StoreCall::kDeclineTheme, @"a theme");
  XCTAssertTrue(StoreCallOf(true, true) == StoreCall::kDeclineTheme, @"a theme, on a private page");
  XCTAssertTrue(StoreCallOf(false, false) == StoreCall::kToChrome, @"an extension");
  XCTAssertTrue(StoreCallOf(false, true) == StoreCall::kAskFirst, @"an extension, on a private page");
}

@end
