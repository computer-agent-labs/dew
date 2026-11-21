// Which frames a page's ghost window may be given (Sources/DewEngine/Internal/DewGhostFrame.h): exactly those AppKit
// accepts. Each refused one is checked against a real window, which throws for it.
#import <AppKit/AppKit.h>
#import <XCTest/XCTest.h>

#include <cmath>

#include "DewGhostFrame.h"

using dew::GhostFrameIsPlaceable;

@interface GhostFrameTests : XCTestCase
@end

@implementation GhostFrameTests

// AppKit's own check, on a borderless window like the ghost: YES when it took the frame, NO when it threw.
static BOOL WindowAccepts(NSRect frame) {
  NSWindow* window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 100, 100)
                                                 styleMask:NSWindowStyleMaskBorderless
                                                   backing:NSBackingStoreBuffered
                                                     defer:YES];
  window.releasedWhenClosed = NO;
  BOOL accepted = YES;
  @try {
    [window setFrame:frame display:NO];
  } @catch (NSException*) {
    accepted = NO;
  }
  return accepted;
}

// The frame a page's host view laid out at x = -infinity gave (AppKit clamps that view geometry to -2^44): it threw,
// and the app ended, while a window was resized to its smallest.
- (void)testAHostViewAtMinusInfinityIsRefused {
  const NSRect crashed = NSMakeRect(-17592186044416, 829, 120, 120);
  XCTAssertFalse(WindowAccepts(crashed));
  XCTAssertFalse(GhostFrameIsPlaceable(crashed));
}

- (void)testNonFiniteFramesAreRefused {
  const NSRect frames[] = {
      NSMakeRect(NAN, 0, 100, 100),      NSMakeRect(0, NAN, 100, 100),      NSMakeRect(0, 0, NAN, 100),
      NSMakeRect(0, 0, 100, NAN),        NSMakeRect(-INFINITY, 0, 100, 100), NSMakeRect(0, INFINITY, 100, 100),
      NSMakeRect(0, 0, INFINITY, 100),   NSMakeRect(0, 0, 100, -100),
  };
  for (NSRect frame : frames) {
    XCTAssertFalse(GhostFrameIsPlaceable(frame), @"%@", NSStringFromRect(frame));
  }
}

// Beyond the 32-bit range on any edge: AppKit's limit, refused by both.
- (void)testFramesPastAppKitsRangeAreRefused {
  const NSRect frames[] = {
      NSMakeRect((CGFloat)INT_MIN - 1, 0, 100, 100),
      NSMakeRect(0, (CGFloat)INT_MIN - 1, 100, 100),
      NSMakeRect((CGFloat)INT_MAX - 50, 0, 100, 100),
      NSMakeRect(0, (CGFloat)INT_MAX - 50, 100, 100),
  };
  for (NSRect frame : frames) {
    XCTAssertFalse(WindowAccepts(frame), @"AppKit took %@", NSStringFromRect(frame));
    XCTAssertFalse(GhostFrameIsPlaceable(frame), @"%@", NSStringFromRect(frame));
  }
}

// Frames on and off any screen, a pixel wide or larger than one: placed as before.
- (void)testRealFramesArePlaced {
  const NSRect frames[] = {
      NSMakeRect(0, 0, 1, 1),
      NSMakeRect(-3000, -2000, 1440, 900),
      NSMakeRect(5120, 1440, 4000, 3000),
      NSMakeRect(-1e6, 1e6, 120, 120),
  };
  for (NSRect frame : frames) {
    XCTAssertTrue(WindowAccepts(frame), @"AppKit refused %@", NSStringFromRect(frame));
    XCTAssertTrue(GhostFrameIsPlaceable(frame), @"%@", NSStringFromRect(frame));
  }
}

@end
