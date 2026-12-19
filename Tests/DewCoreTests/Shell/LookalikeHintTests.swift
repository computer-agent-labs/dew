import XCTest
@testable import DewCore

/// Dew's lookalike hint for one page (`LookalikeHint`): its toast while the page's tip is up and the page shows in the
/// window in use, gone and back as it stops and starts showing, gone for good when the page leaves the site or the
/// person answers, each answer the engine's once; and the line agents' page reads start with.
@MainActor
final class LookalikeHintTests: ShellTestCase {
  private let tip = SafetyTip(url: URL(string: "https://goolge.com/search?q=1")!,
                              suggestedURL: URL(string: "https://google.com/")!)

  private func make() -> (LookalikeHint, ToastCenter, () -> [Bool]) {
    let toasts = ToastCenter(scheduler: scheduler)
    var answers: [Bool] = []
    let hint = LookalikeHint(toasts: toasts, id: "lookalike.page", answer: { answers.append($0) })
    return (hint, toasts, { answers })
  }

  func testTheHintShowsWhileThePageDoesAndGoesWithTheSite() {
    let (hint, toasts, answers) = make()
    hint.update(nil, shown: true)
    XCTAssertTrue(toasts.toasts.isEmpty, "no tip: no hint")
    hint.update(tip, shown: false)
    XCTAssertTrue(toasts.toasts.isEmpty, "not in the window in use: none")

    hint.update(tip, shown: true)
    guard let toast = toasts.toasts.first else { return XCTFail("the hint's toast") }
    XCTAssertEqual(toasts.toasts.count, 1)
    XCTAssertNotNil(toast.action, "Open google.com")
    XCTAssertTrue(toast.sticky, "it never times out")
    XCTAssertTrue(toast.showsDismissButton)
    XCTAssertEqual(toast.iconColorRole, .accent)
    scheduler.advance(by: .seconds(30))
    XCTAssertEqual(toasts.toasts.count, 1, "still up")

    // The page moving within the site keeps the same hint up.
    hint.update(SafetyTip(url: URL(string: "https://goolge.com/other")!, suggestedURL: tip.suggestedURL), shown: true)
    XCTAssertEqual(toasts.toasts.map(\.id), ["lookalike.page"])

    hint.update(tip, shown: false)
    XCTAssertTrue(toasts.toasts.isEmpty, "another page or window in use: gone")
    hint.update(tip, shown: true, sidePage: true)
    XCTAssertEqual(toasts.toasts.first?.iconColorRole, .accentAlt, "back when it shows again; a Side Page's second accent")

    hint.update(nil, shown: true)
    XCTAssertTrue(toasts.toasts.isEmpty, "left the site: gone")
    hint.update(tip, shown: true)
    hint.end()
    XCTAssertTrue(toasts.toasts.isEmpty, "the page stopped showing here: gone")
    XCTAssertEqual(answers(), [], "none of that answered the engine")
  }

  func testEachAnswerIsTheEnginesOnceAndTheHintStaysGoneUntilAnotherTip() {
    let (hint, toasts, answers) = make()
    hint.update(tip, shown: true)
    toasts.dismissByPerson(id: "lookalike.page")
    XCTAssertEqual(answers(), [false], "✕: stay on the site")
    hint.update(tip, shown: true)
    XCTAssertTrue(toasts.toasts.isEmpty, "the same tip while the engine's word it's gone is on its way: not again")

    hint.update(nil, shown: true)
    hint.update(tip, shown: true)
    XCTAssertEqual(toasts.toasts.count, 1, "the site's tip again (another visit): shows")
    toasts.performAction(id: "lookalike.page")
    XCTAssertEqual(answers(), [false, true], "Open google.com: leave for it")
    toasts.clearAll()
    XCTAssertEqual(answers(), [false, true], "already answered: nothing more")

    let other = SafetyTip(url: URL(string: "https://login-google.com/")!, suggestedURL: tip.suggestedURL)
    hint.update(other, shown: true)
    XCTAssertEqual(toasts.toasts.first?.text, "You're on login-google.com, a different site with a similar name.",
                   "another site's tip: its own hint")
    toasts.clearAll()
    XCTAssertEqual(answers(), [false, true, false], "Clear all: the person took it away, as its ✕")
  }

  func testPageReadsStartWithALineNamingTheSiteItLooksLike() {
    XCTAssertEqual(LookalikeHint.agentNote(tip),
                   "Note: goolge.com has a name like google.com; dew navigate https://google.com/ opens google.com")
    XCTAssertEqual(LookalikeHint.siteName(URL(string: "https://www.google.com/")!), "google.com")
  }
}
