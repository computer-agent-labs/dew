// High refresh rate in a renderer (DewMainFrameRate.h, used by the renderer helper): pages follow the browser's rate,
// a PDF renderer always runs at full rate (its PDF only moves on main frames), on any rate it's sent.
#import <XCTest/XCTest.h>

#include "DewMainFrameRate.h"

using dew::RendererLaunchMainFrameRate;
using dew::RendererMainFrameFullRate;

@interface MainFrameRateTests : XCTestCase
@end

@implementation MainFrameRateTests

- (void)testARendererStartsAtTheBrowsersRateAndAPdfRendererAtFullRate {
  struct Row {
    bool hasSwitch, switchFull, pdf;
    int rate;  // 1 full, 0 held to 60 Hz, -1 the engine's own
  };
  const Row rows[] = {
      {true, false, false, 0},   // a page on battery / Off
      {true, true, false, 1},    // a page plugged in / Always
      {false, false, false, -1}, // no live switch: the launch-time choice stands
      {true, false, true, 1},    // a PDF on battery / Off still runs at full rate
      {true, true, true, 1},
      {false, false, true, 1},   // and without a live switch
  };
  for (const Row& r : rows) {
    XCTAssertEqual(RendererLaunchMainFrameRate(r.hasSwitch, r.switchFull, r.pdf), r.rate,
                   @"switch %d full %d pdf %d", r.hasSwitch, r.switchFull, r.pdf);
  }
}

- (void)testALiveChangeMovesPagesButNotAPdfRenderer {
  XCTAssertFalse(RendererMainFrameFullRate(false, false));
  XCTAssertTrue(RendererMainFrameFullRate(true, false));
  XCTAssertTrue(RendererMainFrameFullRate(false, true));  // unplugged with a PDF open: it stays at full rate
  XCTAssertTrue(RendererMainFrameFullRate(true, true));
}

@end
