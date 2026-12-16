// Which downloads the engine reads from Chrome itself, and so whether its 1 s poll runs at all
// (Sources/DewEngine/Internal/DewOrphanedDownloads.h): only while a started download has lost the page that reported it.
#import <XCTest/XCTest.h>

#include <set>
#include <vector>

#include "DewOrphanedDownloads.h"

using namespace dew;

@interface OrphanedDownloadsTests : XCTestCase
@end

@implementation OrphanedDownloadsTests

- (void)testOnlyADownloadWhosePageIsGoneIsReadFromChrome {
  const std::set<int> live = {4, 7};
  struct Row {
    const char* name;
    DownloadPage download;
    bool orphaned;
  };
  const Row rows[] = {
      {"its page is open: CEF reports it", {4, false, false}, false},
      {"its page closed while still listed", {4, false, true}, true},
      {"its page is no longer listed", {9, false, false}, true},
      {"started by no page the engine knew", {0, false, false}, true},
      {"still waiting for a folder", {9, true, true}, false},
  };
  for (const Row& row : rows) {
    XCTAssertEqual(DownloadIsOrphaned(row.download, live), row.orphaned, @"%s", row.name);
  }
}

- (void)testThePollRunsOnlyWhileOneIsOrphaned {
  const std::set<int> live = {4};
  XCTAssertFalse(AnyDownloadOrphaned({}, live), @"no downloads");
  XCTAssertFalse(AnyDownloadOrphaned({{4, false, false}, {9, true, false}}, live), @"open page, or still asking");
  XCTAssertTrue(AnyDownloadOrphaned({{4, false, false}, {4, false, true}}, live), @"one page closed");
}

@end
