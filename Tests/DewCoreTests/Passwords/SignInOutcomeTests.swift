import XCTest
@testable import DewCore

/// A login that may not have been sent (Cancel, Show): never asked about, on the key button for a while, in memory only
/// (`PasswordsController+SignInOutcome`).
@MainActor
final class SignInOutcomeTests: XCTestCase {
  /// The controller's waits, ended by the test.
  @MainActor
  private final class Waits {
    private(set) var asked: [Duration] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait(_ duration: Duration) async {
      asked.append(duration)
      await withCheckedContinuation { waiting.append($0) }
    }
    func endFirst() { waiting.removeFirst().resume() }
    func endAll() { while !waiting.isEmpty { endFirst() } }
  }

  private let tab = UUID()
  private let token = "abcdefgh12345678"
  private var clock = Date(timeIntervalSince1970: 1_800_000_000)
  private var waits = Waits()
  private var prompts: [PasswordsController.PendingSave] = []

  private func makeController(_ seed: [(SavedCredential, String)] = [], keyButton: Bool = true) -> PasswordsController {
    let controller = PasswordsController(store: InMemoryPasswordStore(seed), importedPasswords: true)
    waits = Waits()
    prompts = []
    controller.offersUnsureLogins = keyButton
    controller.mainFrameURL = { _ in URL(string: "https://example.com/login") }
    controller.now = { [unowned self] in clock }
    controller.sleep = { [waits] in await waits.wait($0) }
    controller.onPendingSave = { [unowned self] _, pending in prompts.append(pending) }
    return controller
  }

  private func submit(_ controller: PasswordsController, _ password: String = "typed", how: String? = nil, tab: UUID? = nil) {
    let how = how.map { #","how":"\#($0)""# } ?? ""
    controller.handle(name: PasswordsPageScript.messageName,
                      body: #"{"type":"submit","token":"\#(token)","username":"ada","password":"\#(password)"\#(how)}"#,
                      origin: URL(string: "https://example.com"), isMainFrame: true, tabID: tab ?? self.tab)
  }

  /// The controller's tasks have run as far as they can.
  private func settle(_ done: @MainActor () -> Bool) async {
    for _ in 0..<1_000 where !done() { await Task.yield() }
  }

  func testALoginThatMayNotHaveBeenSentIsOnlyOnTheKeyButton() {
    let ada = SavedCredential(host: "example.com", username: "ada")
    for (seed, isUpdate) in [([], false), ([(ada, "old")], true)] {
      let controller = makeController(seed)
      submit(controller, how: "unsure")
      XCTAssertEqual(prompts, [], "Cancel asks nothing")
      XCTAssertNil(controller.pendingSaves[tab])
      controller.tabDidNavigate(tab)
      XCTAssertTrue(controller.hasUnsureLogin(tabID: tab), "still there on the page's next document")
      XCTAssertTrue(controller.offerUnsureLogin(tabID: tab))
      XCTAssertEqual(prompts, [.init(host: "example.com", username: "ada", password: "typed", isUpdate: isUpdate)])
      XCTAssertFalse(controller.hasUnsureLogin(tabID: tab), "offered once")
      waits.endAll()
    }
  }

  func testASentLoginStillAsks() {
    let controller = makeController()
    submit(controller, how: "unsure")
    submit(controller)
    XCTAssertEqual(prompts.map(\.password), ["typed"], "the same login, sent after all")
    waits.endAll()
  }

  func testWhatErasesIt() async {
    let rows: [(name: String, erase: @MainActor (PasswordsController) -> Void)] = [
      ("really sending a login", { self.submit($0, "another") }),
      ("the page closing", { $0.tabDidClose(self.tab) }),
      ("Dew no longer the password manager", { $0.isActive = false }),
      ("ten minutes", { _ in self.waits.endFirst() }),
    ]
    for row in rows {
      let controller = makeController()
      submit(controller, how: "unsure")
      await settle { !waits.asked.isEmpty }
      XCTAssertEqual(waits.asked, [.seconds(600)], row.name)
      XCTAssertNotNil(controller.unsureLogins[tab], row.name)
      row.erase(controller)
      await settle { controller.unsureLogins[tab] == nil }
      XCTAssertNil(controller.unsureLogins[tab], "\(row.name): the password isn't kept")
      XCTAssertFalse(controller.offerUnsureLogin(tabID: tab), row.name)
      waits.endAll()
    }
    // A Mac that slept past the time: gone by the clock, before the wait ends.
    let controller = makeController()
    submit(controller, how: "unsure")
    clock += 599
    XCTAssertTrue(controller.hasUnsureLogin(tabID: tab))
    clock += 1
    XCTAssertFalse(controller.hasUnsureLogin(tabID: tab))
    waits.endAll()
  }

  func testALaterOneHasItsOwnTenMinutes() async {
    let controller = makeController()
    submit(controller, "first", how: "unsure")
    await settle { waits.asked.count == 1 }
    submit(controller, "second", how: "unsure")
    await settle { waits.asked.count == 2 }
    waits.endFirst()
    for _ in 0..<50 { await Task.yield() }
    XCTAssertEqual(controller.unsureLogins[tab]?.login.password, "second", "the first one's time doesn't end the second")
    waits.endAll()
  }

  func testNothingIsKeptWhereTheresNothingToOffer() throws {
    let ada = SavedCredential(host: "example.com", username: "ada")
    let saved = makeController([(ada, "typed")])
    submit(saved, how: "unsure")
    XCTAssertNil(saved.unsureLogins[tab], "saved already")

    let declined = makeController()
    submit(declined)
    declined.dismissSave(tabID: tab)
    submit(declined, "typed2", how: "unsure")
    XCTAssertNil(declined.unsureLogins[tab], "Not now holds for the page")

    let held = makeController()
    submit(held)
    submit(held, "typed2", how: "unsure")
    held.dismissSave(tabID: tab)
    XCTAssertNil(held.unsureLogins[tab], "and for one already on the key button")

    let noButton = makeController(keyButton: false)
    submit(noButton, how: "unsure")
    XCTAssertNil(noButton.unsureLogins[tab], "an app with no key button")

    let since = makeController()
    submit(since, how: "unsure")
    try since.store.save(host: "example.com", username: "ada", password: "typed", label: "")
    since.storeDidChange()
    XCTAssertFalse(since.offerUnsureLogin(tabID: tab), "saved since")
    XCTAssertEqual(prompts, [])
    waits.endAll()
  }

  func testAPopUpHandsItToThePageThatOpenedIt() async {
    let controller = makeController(), popup = UUID()
    submit(controller, how: "unsure", tab: popup)
    await settle { waits.asked.count == 1 }
    clock += 100
    XCTAssertNil(controller.tabDidClose(popup, handingSaveTo: tab), "nothing to ask")
    await settle { waits.asked.count == 2 }
    XCTAssertNil(controller.unsureLogins[popup])
    XCTAssertTrue(controller.hasUnsureLogin(tabID: tab))
    XCTAssertEqual(waits.asked, [.seconds(600), .seconds(500)], "for what's left of its time")
    waits.endAll()
  }
}
