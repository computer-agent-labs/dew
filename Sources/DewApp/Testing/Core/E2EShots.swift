#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import DewCore
import Foundation

/// Pictures for people (a PR's light and dark stills) are taken only in a shots run: `--e2e-shots`
/// (run-e2e.sh `--shots`), `--e2e-screenshots-appear-active` (`--screenshots-appear-active`, which a background capture
/// run passes), or a run that opted into screen captures (`--e2e-screen-capture`, `DEW_E2E_SCREEN_CAPTURE=1`:
/// foreground captures; the host's foreground half of a mixed spec drops appear-active). A routine run checks behaviour
/// and skips them, with the theme flips and the waits for them (`E2EWindowHelpers.captureBothAppearances`). Test code
/// only.
enum E2EShots {
  nonisolated static let switchName = "--e2e-shots"
  nonisolated static var enabled: Bool {
    TestLaunch.has("e2e-shots") || E2EScreenshotsAppearActive.enabled
      // The screen-capture opt-in as E2ECapture reads it (that one is main-actor bound).
      || TestLaunch.has("e2e-screen-capture")
      || ProcessInfo.processInfo.environment["DEW_E2E_SCREEN_CAPTURE"] == "1"
  }
}
