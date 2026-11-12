// The top-colour sampler's backoff on a busy top (Sources/DewEngine/Internal/DewTopSampleBackoff.h).
#import <XCTest/XCTest.h>

#include "DewTopSampleBackoff.h"

using dew::NextTopChurnInterval;

@interface TopSampleBackoffTests : XCTestCase
@end

@implementation TopSampleBackoffTests

// A top that keeps changing while its colour doesn't: 1 → 2 → 4 → 8 s, and no further.
- (void)testUnchangedCapturesOnABusyTopDoubleTheWaitUpToEightSeconds {
  double wait = 1;
  const double expected[] = {2, 4, 8, 8, 8};
  for (double e : expected) {
    wait = NextTopChurnInterval(wait, /*accepted=*/true, /*shownChanged=*/false, /*churning=*/true);
    XCTAssertEqual(wait, e);
  }
}

// The colour (or anything shown) changes: back to a capture a second, from any wait.
- (void)testAChangeStartsAgainAtOneSecond {
  XCTAssertEqual(NextTopChurnInterval(8, true, true, true), 1);
  XCTAssertEqual(NextTopChurnInterval(4, false, true, true), 1);  // a change counts even from a discarded capture
}

// The top goes still: a capture a second, as before the backoff.
- (void)testAStillTopGetsACaptureASecond {
  XCTAssertEqual(NextTopChurnInterval(8, true, false, false), 1);
}

// A capture thrown out for its geometry (a resize under way) that changed nothing leaves the wait alone.
- (void)testADiscardedCaptureLeavesTheWait {
  XCTAssertEqual(NextTopChurnInterval(4, false, false, true), 4);
  XCTAssertEqual(NextTopChurnInterval(1, false, false, false), 1);
}

// A fresh page (no wait set yet, 0) backs off from a second.
- (void)testAFreshPageStartsFromOneSecond {
  XCTAssertEqual(NextTopChurnInterval(0, true, false, true), 2);
}

@end
