@testable import DewCore
import XCTest

@MainActor
final class ChromeMadePageRulesTests: XCTestCase {
  /// What a page Chrome made by itself becomes: closed when an imported extension's data came over (while it installs,
  /// in Set Up, 15 s after), held through Set Up and the tour otherwise, shown when the person's click asked for it
  /// (Chromium's tag, or within 3 s of opening that extension in Dew on an engine without it) or once the person opened
  /// that extension in the hold, and closed as before for an import outside Set Up. A pop-up window is never held.
  func testFates() {
    let now = Date(timeIntervalSinceReferenceDate: 1_000)
    func ago(_ s: TimeInterval) -> Date { now.addingTimeInterval(-s) }
    let data = ChromeMadePageRules.ImportedInstall(dataCameOver: true, endedAt: ago(60))
    let fresh = ChromeMadePageRules.ImportedInstall(dataCameOver: false, endedAt: ago(60))
    let tagged = ExtensionOpener(extensionID: "bw", byClick: false, isTagged: true)
    let clicked = ExtensionOpener(extensionID: "bw", byClick: true, isTagged: true)
    let guessed = ExtensionOpener(extensionID: "bw", byClick: false, isTagged: false)
    typealias S = ChromeMadePageRules.State
    let tab = false, popup = true
    let rows: [(String, ExtensionOpener?, Bool, S, TabRuntime.ChromeMadeTabFate, String?)] = [
      ("data came over, in Set Up: closed", tagged, tab, S(holds: true, inSetup: true, imports: ["bw": data]), .close, nil),
      ("data came over, 10 s after Set Up: closed", tagged, tab,
       S(holds: true, inSetup: false, setupEndedAt: ago(10), imports: ["bw": data]), .close, nil),
      ("data came over, 20 s after Set Up, tour running: held", tagged, tab,
       S(holds: true, inSetup: false, setupEndedAt: ago(20), imports: ["bw": data]), .hold, nil),
      ("data came over, still installing after Set Up: closed", guessed, tab,
       S(holds: true, inSetup: false, setupEndedAt: ago(60), imports: ["bw": .init(dataCameOver: true)]), .close, nil),
      ("no data, in Set Up: held, not closed", tagged, tab, S(holds: true, inSetup: true, imports: ["bw": fresh]), .hold, nil),
      ("no data, Import from Browser while installing: closed, as before", guessed, tab,
       S(holds: false, inSetup: false, imports: ["bw": .init(dataCameOver: false, endedAt: ago(5))]), .close, nil),
      ("no data, Import from Browser, long after: shown", tagged, tab,
       S(holds: false, inSetup: false, imports: ["bw": fresh]), .show, nil),
      ("the person's click (tag), tour running: shown, its held pages come", clicked, tab,
       S(holds: true, inSetup: false, imports: ["bw": data]), .show, "bw"),
      ("the person's click, no hold: shown", clicked, tab, S(holds: false, inSetup: false), .show, nil),
      ("no tag, 2 s after the person opened it: its click", nil, tab,
       S(holds: true, inSetup: false, openedByPerson: ["bw": ago(2)]), .show, "bw"),
      ("no tag, 5 s after the person opened it: held", nil, tab,
       S(holds: true, inSetup: false, openedByPerson: ["bw": ago(5)]), .hold, nil),
      ("tagged, not a click, the person opened it earlier in the hold: shown, for the rest of it", tagged, tab,
       S(holds: true, inSetup: false, openedByPerson: ["bw": ago(600)]), .show, nil),
      ("no tag, the importer's install, the person opened it earlier in the hold: shown", guessed, tab,
       S(holds: true, inSetup: false, imports: ["bw": fresh], openedByPerson: ["bw": ago(600)]), .show, nil),
      ("data came over, opened in Set Up, still in it: closed (its own page, nothing to set up)", tagged, tab,
       S(holds: true, inSetup: true, imports: ["bw": data], openedByPerson: ["bw": ago(600)]), .close, nil),
      ("no tag, another extension's install just after opening this one: held", ExtensionOpener(extensionID: "other", byClick: false, isTagged: false), tab,
       S(holds: true, inSetup: false, openedByPerson: ["bw": ago(1)]), .hold, nil),
      ("nobody's, held", nil, tab, S(holds: true, inSetup: false), .hold, nil),
      ("nobody's, no hold: shown", nil, tab, S(holds: false, inSetup: false), .show, nil),
      ("no tag, no click, a pop-up window in the tour (an unlock, a sign-in): shown, never held", guessed, popup,
       S(holds: true, inSetup: false), .show, nil),
      ("nobody's pop-up window in Set Up: shown", nil, popup, S(holds: true, inSetup: true), .show, nil),
      ("data came over, its pop-up window while it installs: closed, as before", guessed, popup,
       S(holds: true, inSetup: false, setupEndedAt: ago(60), imports: ["bw": .init(dataCameOver: true)]), .close, nil),
    ]
    for (label, opener, isPopup, state, fate, releases) in rows {
      let decision = ChromeMadePageRules.decide(opener, popup: isPopup, state, now: now)
      XCTAssertEqual(decision.fate, fate, label)
      XCTAssertEqual(decision.releases, releases, label)
    }
  }
}
