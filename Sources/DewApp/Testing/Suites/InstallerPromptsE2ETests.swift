#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

/// The prompts a Dew opened from its disk image shows (`InstallerHandoff`), built as that launch builds them and
/// captured in the light appearance for review: `installer/newer`, `installer/move` and `installer/move-replacing`,
/// as AppKit draws the alert's window (`-drawn`, in-process, so no glass behind it: a background run's window server
/// gives no image of an alert window, standalone or as a sheet, while Dew isn't in front). The launch path
/// itself (a mounted image, the handoff, the move, the eject) runs before the E2E runner exists.
final class InstallerPromptsE2ESuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("installer-prompts", explicitOnly: true) { s in
      s.summary = "The disk image's prompts: a newer Dew in Applications, and Move to Applications"
      s.test("The newer-build and move prompts, in the light appearance", requires: [.captures]) { ctx in
        let previous = NSApp.appearance
        NSApp.appearance = NSAppearance(named: .aqua)
        ctx.onCleanup { NSApp.appearance = previous }
        let alerts = [("newer", InstallerHandoff.newerAlert()),
                      ("move", InstallerHandoff.moveAlert(replacing: false)),
                      ("move-replacing", InstallerHandoff.moveAlert(replacing: true))]
        for (name, alert) in alerts {
          alert.layout()
          ctx.expect(ctx.capture(alert.window, "installer/\(name)-drawn", drawn: true) != nil, "\(name): drawn")
        }
      }
    }]
  }
}
