// Per-renderer user-scripts sync tracking (DewScriptsSync.h): same-process subframes skip redundant 105 KB copies,
// while every distinct renderer process (OOPIF or sandboxed iframe), reset after termination, or unexpected frame ID
// is synced.
#import <XCTest/XCTest.h>

#include "DewScriptsSync.h"

using dew::ScriptsProcessKey;
using dew::ScriptsSyncState;

@interface ScriptsSyncTests : XCTestCase
@end

@implementation ScriptsSyncTests

- (void)testProcessKeyExtractsRendererPrefixAndRejectsUnexpectedFormats {
  XCTAssertEqual(ScriptsProcessKey("1A-0123456789ABCDEF"), std::string("1A"));
  XCTAssertEqual(ScriptsProcessKey("0000002B-frame-with-dashes"), std::string("0000002B"));
  XCTAssertEqual(ScriptsProcessKey(""), std::string(""));
  XCTAssertEqual(ScriptsProcessKey("nodash"), std::string(""));
  XCTAssertEqual(ScriptsProcessKey("-leading"), std::string(""));
}

- (void)testBroadcastDeduplicatesSameProcessAndReachesEveryOOPIF {
  ScriptsSyncState state;

  // Main frame in process 1A gets v2; same-process subframes (including about:blank / srcdoc) skip it.
  XCTAssertTrue(state.needsSync("1A-main", /*version=*/2, /*versionAtCreate=*/1, /*foreignWindow=*/false));
  XCTAssertFalse(state.needsSync("1A-sameorigin", 2, 1, false));
  XCTAssertFalse(state.needsSync("1A-aboutblank", 2, 1, false));

  // Cross-origin OOPIF in process 2B gets v2 once; a second frame sharing 2B skips it.
  XCTAssertTrue(state.needsSync("2B-oopif1", 2, 1, false));
  XCTAssertFalse(state.needsSync("2B-oopif2", 2, 1, false));

  // Distinct renderer process (e.g. sandboxed iframe or another OOPIF) with process ID 3C is synced.
  XCTAssertTrue(state.needsSync("3C-sandboxed", 2, 1, false));

  // Render-process termination resets tracking so a respawned renderer is synced even if Chromium reuses process ID 1A.
  state.reset();
  XCTAssertTrue(state.needsSync("1A-reloaded", 2, 1, false));
  XCTAssertFalse(state.needsSync("1A-reloaded-sub", 2, 1, false));
  XCTAssertTrue(state.needsSync("2B-oopif1", 2, 1, false));

  // Next setUserScripts bump (v3) resets per-process tracking so every distinct renderer receives v3 once.
  XCTAssertTrue(state.needsSync("1A-main", 3, 1, false));
  XCTAssertFalse(state.needsSync("1A-sameorigin", 3, 1, false));
  XCTAssertTrue(state.needsSync("2B-oopif1", 3, 1, false));
  XCTAssertFalse(state.needsSync("2B-oopif2", 3, 1, false));
}

- (void)testCreateVersionSkipsOnlyNonForeignAndUnknownFormatFallsBackToSend {
  ScriptsSyncState state;

  // Non-foreign browser already received v1 via OnBrowserCreated extra_info.
  XCTAssertFalse(state.needsSync("1A-main", 1, 1, false));
  // Foreign (Chrome-adopted) browser has no extra_info, so it still syncs once per process.
  XCTAssertTrue(state.needsSync("1A-main", 1, 1, true));
  XCTAssertFalse(state.needsSync("1A-sub", 1, 1, true));

  // Unexpected frame identifier format never suppresses a sync.
  XCTAssertTrue(state.needsSync("", 2, 1, false));
  XCTAssertTrue(state.needsSync("nodash", 2, 1, false));
  XCTAssertTrue(state.needsSync("nodash", 2, 1, false));
}

@end
