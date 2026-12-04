#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// "Your data needs a newer version of Dew" (`NewerEngineGuard.refusalAlert`), built as a refused launch builds it and
/// captured in the light appearance for review, as AppKit draws the alert's window (`-drawn`, in-process: a refused
/// launch stops in main, before the E2E runner, and a background run's window server gives no image of an alert):
/// `data-guard/format-open-update` (the copy that moved the data is still on this Mac), `format-open-download` (the same,
/// run from the disk image), `format-download` (that copy is gone) and `engine-update` (a newer engine, as before).
/// The refusal itself is `scripts/run-e2e.sh engine-guard`.
final class DataGuardPromptsE2ESuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("data-guard-prompts", explicitOnly: true) { s in
      s.summary = "The data guard's alert: a newer data format or engine, with and without the newer copy"
      s.test("The data guard's alert in each case, in the light appearance", requires: [.captures]) { ctx in
        let previous = NSApp.appearance
        NSApp.appearance = NSAppearance(named: .aqua)
        ctx.onCleanup { NSApp.appearance = previous }
        let app = URL(fileURLWithPath: "/Applications/Dew.app", isDirectory: true)
        // Updated in place since it raised the format: the button names the copy as it is now.
        let newer = NewerEngineGuard.NewerCopy(url: app, version: "0.0.230")
        let format = DataFormatMarker(dataFormat: DataFormat.current + 1, raisedByBuild: 900, raisedByVersion: "0.0.200",
                                      raisedByPath: app.path)
        let dmg = URL(string: "https://dewbrowser.com/download/Dew.dmg")!
        let cases: [(String, DataFormatMarker?, NewerEngineGuard.NewerCopy?, NewerEngineGuard.Offer, [String], [NewerEngineGuard.Choice])] = [
          ("format-open-update", format, newer, .update, ["Open Dew 0.0.230", "Update Dew", "Quit"], [.open(app), .update, .quit]),
          ("format-open-download", format, newer, .download(dmg), ["Open Dew 0.0.230", "Download Dew", "Quit"],
           [.open(app), .download(dmg), .quit]),
          ("format-open-local", format, NewerEngineGuard.NewerCopy(url: app, version: nil), .none, ["Open newer Dew", "Quit"],
           [.open(app), .quit]),
          ("format-download", format, nil, .download(dmg), ["Download Dew", "Quit"], [.download(dmg), .quit]),
          ("engine-update", nil, nil, .update, ["Update Dew", "Quit"], [.update, .quit]),
        ]
        for (name, format, copy, offer, buttons, choices) in cases {
          let (alert, made) = NewerEngineGuard.refusalAlert(format: format, newerCopy: copy, offer: offer)
          ctx.expectEqual(alert.buttons.map(\.title), buttons, "\(name): buttons")
          ctx.expect(made == choices, "\(name): each button does what it says")
          ctx.expectEqual(alert.buttons.last?.keyEquivalent, "\u{1b}", "\(name): Esc quits")
          ctx.log("\(name): \(alert.informativeText)")
          alert.layout()
          ctx.expect(ctx.capture(alert.window, "data-guard/\(name)-drawn", drawn: true) != nil, "\(name): drawn")
        }
      }
    }]
  }
}
