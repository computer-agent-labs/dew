// The collection behavior a page's ghost window keeps, whatever Chromium writes (DewBrowser's setCollectionBehavior: hook).
// Header-only so the engine's unit tests run it without the framework.
#pragma once

#import <AppKit/AppKit.h>

namespace dew {

// A ghost goes wherever its host window is, a window in macOS full screen included, and never has a Space of its own:
//  - Not a full-screen window itself (Chrome makes its own windows full-screen primary as it creates them): a Chrome
//    window shown while Dew's window was in full screen went into full screen on a new Space, and macOS switched to it
//    (alpha 0: an empty Space). It can show with a full-screen host (auxiliary).
//  - Neither transient nor stationary: a transient window floats into whichever desktop is showing, so macOS counted the
//    ghost as Dew's window there and stayed put when Dew came forward from another desktop (`open -a`, the Dock,
//    Spotlight) with its browser windows elsewhere. A stationary one did the same. Managed by its level, it stays on its
//    host's desktop, as its child window. That holds at the normal level a browser window has: a child takes its
//    parent's level, and AppKit makes a window that's neither managed nor transient transient at any other level, so a
//    ghost in picture in picture's floating panel floats with it, as it should.
//  - Auxiliary, out of the window cycle (⌘`): it's part of the browser window, never a window of its own.
//  - Never on every desktop, nor moved to the one showing.
inline NSWindowCollectionBehavior GhostCollectionBehavior(NSWindowCollectionBehavior asked) {
  const NSWindowCollectionBehavior dropped =
      NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorMoveToActiveSpace |
      NSWindowCollectionBehaviorManaged | NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorStationary |
      NSWindowCollectionBehaviorParticipatesInCycle | NSWindowCollectionBehaviorFullScreenPrimary |
      NSWindowCollectionBehaviorFullScreenNone | NSWindowCollectionBehaviorPrimary |
      NSWindowCollectionBehaviorCanJoinAllApplications;
  return (asked & ~dropped) | NSWindowCollectionBehaviorIgnoresCycle | NSWindowCollectionBehaviorFullScreenAuxiliary |
         NSWindowCollectionBehaviorAuxiliary;
}

}  // namespace dew
