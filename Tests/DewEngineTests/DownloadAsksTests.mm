// What a download was asked before CEF gave the engine its callback (Sources/DewEngine/Internal/DewDownloadAsks.h):
// Finder's ✕ or Dew's Cancel can land between OnBeforeDownload and the first OnDownloadUpdated, and must still stop it.
#import <XCTest/XCTest.h>

#include <vector>

#include "DewDownloadAsks.h"

using namespace dew;

@interface DownloadAsksTests : XCTestCase
@end

@implementation DownloadAsksTests

- (void)testWhatTheFirstCallbackSends {
  struct Row {
    const char* name;
    std::vector<DownloadAsk> asked;
    bool in_progress;
    DownloadAsk sent;
  };
  const Row rows[] = {
      {"nothing asked", {}, true, DownloadAsk::kNone},
      {"a cancel", {DownloadAsk::kCancel}, true, DownloadAsk::kCancel},
      {"a cancel, then a resume: still canceled", {DownloadAsk::kCancel, DownloadAsk::kResume}, true, DownloadAsk::kCancel},
      {"a pause", {DownloadAsk::kPause}, true, DownloadAsk::kPause},
      {"a pause, then a resume: the last", {DownloadAsk::kPause, DownloadAsk::kResume}, true, DownloadAsk::kResume},
      {"a cancel on one that ended before its first update", {DownloadAsk::kCancel}, false, DownloadAsk::kNone},
  };
  for (const Row& row : rows) {
    DownloadAsks asks;
    for (DownloadAsk ask : row.asked) {
      asks.Ask(ask);
    }
    XCTAssertEqual(asks.Pending(), !row.asked.empty(), @"%s: kept", row.name);
    XCTAssertEqual(asks.Take(row.in_progress), row.sent, @"%s", row.name);
    XCTAssertFalse(asks.Pending(), @"%s: nothing kept after", row.name);
    XCTAssertEqual(asks.Take(true), DownloadAsk::kNone, @"%s: sent once", row.name);
  }
}

@end
