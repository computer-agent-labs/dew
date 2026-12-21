// The collection behavior a page's ghost window keeps (Sources/DewEngine/Internal/DewGhostBehavior.h), from each
// behavior Chromium writes on its windows.
#import <AppKit/AppKit.h>
#import <XCTest/XCTest.h>

#include "DewGhostBehavior.h"

using dew::GhostCollectionBehavior;

@interface GhostBehaviorTests : XCTestCase
@end

@implementation GhostBehaviorTests

// What Chromium writes: nothing, a window it made itself (full-screen primary), one it re-parents or levels (managed,
// transient), and every desktop or the one showing, which a ghost never takes.
static const NSWindowCollectionBehavior kAsked[] = {
    NSWindowCollectionBehaviorDefault,
    NSWindowCollectionBehaviorFullScreenPrimary,
    NSWindowCollectionBehaviorManaged | NSWindowCollectionBehaviorParticipatesInCycle,
    NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle,
    NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorFullScreenNone,
    NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorMoveToActiveSpace,
    NSWindowCollectionBehaviorPrimary | NSWindowCollectionBehaviorFullScreenPrimary,
};

// A transient (or stationary) ghost floats into the desktop showing: macOS counted it as the app's window there, and
// didn't go to the desktop of Dew's browser window when Dew came forward from another one. It stays on its host's desktop.
- (void)testAGhostStaysOnItsHostsDesktop {
  const NSWindowCollectionBehavior floats = NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorStationary |
                                            NSWindowCollectionBehaviorCanJoinAllSpaces |
                                            NSWindowCollectionBehaviorMoveToActiveSpace;
  for (NSWindowCollectionBehavior asked : kAsked) {
    XCTAssertEqual(GhostCollectionBehavior(asked) & floats, 0u, @"asked 0x%lx", (unsigned long)asked);
  }
}

// Shown with a full-screen host, never full screen on a Space of its own, and out of the window cycle.
- (void)testAGhostIsNeverAWindowOfItsOwn {
  for (NSWindowCollectionBehavior asked : kAsked) {
    const NSWindowCollectionBehavior kept = GhostCollectionBehavior(asked);
    XCTAssertTrue(kept & NSWindowCollectionBehaviorFullScreenAuxiliary, @"asked 0x%lx", (unsigned long)asked);
    XCTAssertTrue(kept & NSWindowCollectionBehaviorIgnoresCycle, @"asked 0x%lx", (unsigned long)asked);
    XCTAssertTrue(kept & NSWindowCollectionBehaviorAuxiliary, @"asked 0x%lx", (unsigned long)asked);
    XCTAssertEqual(kept & (NSWindowCollectionBehaviorFullScreenPrimary | NSWindowCollectionBehaviorFullScreenNone |
                           NSWindowCollectionBehaviorParticipatesInCycle | NSWindowCollectionBehaviorPrimary),
                   0u, @"asked 0x%lx", (unsigned long)asked);
  }
}

// AppKit takes it: a window given the behavior keeps it (AppKit raises for conflicting bits).
- (void)testAppKitTakesIt {
  NSWindow* window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 100, 100)
                                                 styleMask:NSWindowStyleMaskBorderless
                                                   backing:NSBackingStoreBuffered
                                                     defer:YES];
  window.releasedWhenClosed = NO;
  for (NSWindowCollectionBehavior asked : kAsked) {
    const NSWindowCollectionBehavior kept = GhostCollectionBehavior(asked);
    XCTAssertNoThrow(window.collectionBehavior = kept);
    XCTAssertEqual(window.collectionBehavior, kept);
  }
}

@end
