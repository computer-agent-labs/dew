import XCTest
@testable import DewCore

/// When Dew offers to allow third-party cookies on a site: a refusal right after a pop-up of the page closed, or after
/// two quick reloads following an earlier refusal; never for a site the person blocked; once a day.
final class ThirdPartyCookieNudgeTests: XCTestCase {
  private let page = UUID()
  private let site = "https://fancode.com"
  private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  func testTriggers() {
    struct Row { let name: String; let steps: (inout ThirdPartyCookieNudge, UUID, Date) -> Void; let refusalAt: TimeInterval
                 let reason: StorageAccessRefusal; let expected: ThirdPartyCookieNudge.Trigger? }
    let rows: [Row] = [
      Row(name: "a refusal alone (the frame asks at every load)", steps: { _, _, _ in }, refusalAt: 0, reason: .noClick, expected: nil),
      Row(name: "after a pop-up closed 30 s before", steps: { n, p, t in n.popupClosed(page: p, at: t) }, refusalAt: 30, reason: .noClick,
          expected: .afterPopup),
      Row(name: "a pop-up closed 61 s before", steps: { n, p, t in n.popupClosed(page: p, at: t) }, refusalAt: 61, reason: .noClick, expected: nil),
      Row(name: "never visited counts too", steps: { n, p, t in n.popupClosed(page: p, at: t) }, refusalAt: 5, reason: .neverVisited,
          expected: .afterPopup),
      Row(name: "never when the person blocked the site's cookies", steps: { n, p, t in n.popupClosed(page: p, at: t) }, refusalAt: 5,
          reason: .cookiesBlocked, expected: nil),
      Row(name: "two reloads after a refusal", steps: { n, p, t in
            _ = n.refused(page: p, site: "https://fancode.com", reason: .noClick, at: t)
            n.reloaded(page: p, at: t.addingTimeInterval(5)); n.reloaded(page: p, at: t.addingTimeInterval(10))
          }, refusalAt: 12, reason: .noClick, expected: .afterReloads),
      Row(name: "one reload is not enough", steps: { n, p, t in
            _ = n.refused(page: p, site: "https://fancode.com", reason: .noClick, at: t)
            n.reloaded(page: p, at: t.addingTimeInterval(5))
          }, refusalAt: 8, reason: .noClick, expected: nil),
      Row(name: "reloads more than 30 s apart", steps: { n, p, t in
            _ = n.refused(page: p, site: "https://fancode.com", reason: .noClick, at: t)
            n.reloaded(page: p, at: t.addingTimeInterval(1)); n.reloaded(page: p, at: t.addingTimeInterval(40))
          }, refusalAt: 42, reason: .noClick, expected: nil),
      Row(name: "reloads before any refusal don't count", steps: { n, p, t in
            n.reloaded(page: p, at: t); n.reloaded(page: p, at: t.addingTimeInterval(2))
          }, refusalAt: 4, reason: .noClick, expected: nil),
      Row(name: "a refusal on the page's earlier site doesn't count for the next site", steps: { n, p, t in
            _ = n.refused(page: p, site: "https://earlier.example", reason: .noClick, at: t)
            n.reloaded(page: p, at: t.addingTimeInterval(5)); n.reloaded(page: p, at: t.addingTimeInterval(10))
          }, refusalAt: 12, reason: .noClick, expected: nil),
      Row(name: "another page's pop-up doesn't count", steps: { n, _, t in n.popupClosed(page: UUID(), at: t) }, refusalAt: 5,
          reason: .noClick, expected: nil),
    ]
    for row in rows {
      var nudge = ThirdPartyCookieNudge()
      row.steps(&nudge, page, t0)
      XCTAssertEqual(nudge.refused(page: page, site: site, reason: row.reason, at: t0.addingTimeInterval(row.refusalAt)), row.expected, row.name)
    }
  }

  func testOncePerSiteADay() {
    var nudge = ThirdPartyCookieNudge()
    nudge.popupClosed(page: page, at: t0)
    XCTAssertEqual(nudge.refused(page: page, site: site, reason: .noClick, at: t0.addingTimeInterval(1)), .afterPopup)
    nudge.popupClosed(page: page, at: t0.addingTimeInterval(100))
    XCTAssertNil(nudge.refused(page: page, site: site, reason: .noClick, at: t0.addingTimeInterval(101)), "the same day")
    nudge.popupClosed(page: page, at: t0.addingTimeInterval(86_500))
    XCTAssertEqual(nudge.refused(page: page, site: site, reason: .noClick, at: t0.addingTimeInterval(86_501)), .afterPopup, "a day later")
    // Kept across launches (the runtime saves `shownAt`): a nudge restored from today stays quiet.
    var restored = ThirdPartyCookieNudge(shownAt: nudge.shownAt)
    restored.popupClosed(page: page, at: t0.addingTimeInterval(86_600))
    XCTAssertNil(restored.refused(page: page, site: site, reason: .noClick, at: t0.addingTimeInterval(86_601)))
  }
}
