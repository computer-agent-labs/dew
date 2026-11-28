#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

/// Background mode (`--e2e-background`) keeps Dew in the background even when macOS hands it the front.
///
/// Dew never activates itself in background mode, but macOS makes it the active app when the app in front quits and no
/// other window is in front (on a test Mac, between foreground runs: a background run's Dew then runs as if in front, so
/// tests that need the front pass there and fail in every other pass). The Finder being there doesn't
/// prevent it: macOS picked Dew with the Finder running. So when Dew becomes the active app, it gives the front to the
/// Finder itself (as the `ui click` specs' `ActivationWatch.putBehind`), once:
/// - only while Dew is the active app (the notice can come after another app took the front back: nothing to give);
/// - the Finder activated from Dew while Dew holds the front (`yieldActivation`), which macOS's cooperative activation
///   honours only then, so it never takes the front from a foreground run that has it;
/// - still active 0.5 s later (no Finder, or it's relaunching): one plain deactivate;
/// - still active after that: left as it is, logged, and each test it covers says so (`E2EEnvironment`'s active time);
/// - a new activation within 1.5 s of the last hand-back starts nothing (no loop with macOS handing it straight back).
/// `DEW_E2E_BACKGROUND_KEEPS_FRONT=1` turns it off (to measure how often macOS activates a background Dew).
@MainActor
final class E2EBackgroundFront {
  struct Actions {
    var isFrontmost: () -> Bool
    var isActive: () -> Bool
    /// Gives the front to the Finder; false when no Finder is running.
    var activateFinder: () -> Bool
    var deactivate: () -> Void
    var after: (TimeInterval, @escaping @MainActor () -> Void) -> Void
    var log: (String) -> Void
  }

  private let actions: Actions
  private var handingBack = false
  /// Hand-backs started (each activation of Dew that wasn't within an earlier one's window).
  private(set) var handBacks = 0

  init(_ actions: Actions) { self.actions = actions }

  /// `NSApplication.didBecomeActiveNotification`.
  func appBecameActive() {
    guard actions.isFrontmost(), !handingBack else { return }
    handingBack = true
    handBacks += 1
    let gave = actions.activateFinder()
    actions.log(gave ? "became active: gave the front to the Finder" : "became active: no Finder running")
    actions.after(0.5) { [self] in
      if actions.isActive() {
        actions.log("still active 0.5 s on: deactivating")
        actions.deactivate()
      }
      actions.after(1.0) { [self] in
        handingBack = false
        if actions.isActive() { actions.log("still active after the hand-back: left as is (the tests it covers say so)") }
      }
    }
  }

  static let keepsFront = ProcessInfo.processInfo.environment["DEW_E2E_BACKGROUND_KEEPS_FRONT"] == "1"

  /// The real one: AppKit and the Finder.
  static func live() -> E2EBackgroundFront {
    E2EBackgroundFront(Actions(
      // macOS's own answer, not the frontmost app (it updates later, and could still name the app before Dew), and not
      // what a screenshot run's `--e2e-screenshots-appear-active` makes Dew's own reads say (`realIsActive`).
      isFrontmost: { E2EScreenshotsAppearActive.realIsActive },
      isActive: { E2EScreenshotsAppearActive.realIsActive },
      activateFinder: {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder")
          .first(where: { !$0.isTerminated }) else { return false }
        NSApp.yieldActivation(to: finder)
        return finder.activate()
      },
      deactivate: { NSApp.deactivate() },
      after: { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
      },
      log: { E2EBackground.log($0) }))
  }
}
