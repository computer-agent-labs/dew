import XCTest
@testable import DewCore

/// When "Save password?" asks (`PasswordsController+SignInOutcome`): once the login worked. One that may not have been
/// sent (Cancel, Show), or that nothing settles, is only on the key button for a while, in memory only.
@MainActor
final class SignInOutcomeTests: XCTestCase {
  /// The controller's waits, ended by the test.
  @MainActor
  private final class Waits {
    private(set) var asked: [Duration] = []
    private var waiting: [(duration: Duration, done: CheckedContinuation<Void, Never>)] = []
    func wait(_ duration: Duration) async {
      asked.append(duration)
      await withCheckedContinuation { waiting.append((duration, $0)) }
    }
    func endFirst() { waiting.removeFirst().done.resume() }
    func endAll() { while !waiting.isEmpty { endFirst() } }
    /// Ends the latest wait of `duration`; false when there's none.
    func end(_ duration: Duration) -> Bool {
      guard let index = waiting.lastIndex(where: { $0.duration == duration }) else { return false }
      waiting.remove(at: index).done.resume()
      return true
    }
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

  func testTheSameLoginSentAfterAllAsksOnceItWorked() async {
    let controller = makeController()
    submit(controller, how: "unsure")
    submit(controller)
    XCTAssertEqual(prompts, [], "not yet")
    controller.ask(tabID: tab)
    XCTAssertEqual(prompts.map(\.password), ["typed"])
    XCTAssertNil(controller.unsureLogins[tab])
    waits.endAll()
  }

  // MARK: Whether a sent login worked

  /// What the person and the page do, in order.
  private enum Step {
    case submit(String = "typed", how: String = "sent", own: Bool = true, change: Bool = false, form: String = SignInOutcomeTests.form,
                user: String = "ada")
    /// The page's own word on its form (`after`).
    case after(String)
    /// Another document shows a login form.
    case fields(String, main: Bool = false)
    case reset(main: Bool = true)
    /// A new page: `shows` answers Dew's look (nil: no login script there).
    case page(String = "https://example.com/next", shows: String? = nil, byPerson: Bool = false)
    case loaded
    /// The wait of so many seconds ends.
    case wait(Int)
  }

  private nonisolated static let form = #"{"name":"password","id":"p","user":true,"fresh":false}"#
  private static let otherForm = #"{"name":"pin","id":"pin","user":false,"fresh":false}"#
  private static let freshForm = #"{"name":"new","id":"new","user":true,"fresh":true}"#
  private static func login(_ form: String = form, empty: Bool = true, same: Bool = false) -> String {
    #""state":"login","empty":\#(empty),"same":\#(same),"form":\#(form)"#
  }
  private static let none = #""state":"none""#, noneAtOnce = #""state":"none","early":true"#, code = #""state":"code""#

  private func post(_ controller: PasswordsController, _ body: String, main: Bool = true) {
    controller.handle(name: PasswordsPageScript.messageName, body: body, origin: URL(string: "https://example.com"), isMainFrame: main, tabID: tab)
  }

  private func run(_ steps: [Step], on controller: PasswordsController, _ name: String) async {
    var url = "https://example.com/login", token = token, shows: String?
    controller.mainFrameURL = { _ in URL(string: url) }
    controller.evaluateInFrame = { [unowned self] _, payload in
      XCTAssertEqual(payload.action, .look, name)
      XCTAssertNil(payload.password, name)
      guard let shows else { return PasswordsPageScript.notDispatchedJSON }
      post(controller, #"{"type":"after","token":"nextpage12345678",\#(shows)}"#)
      token = "nextpage12345678"
      return "null"
    }
    post(controller, #"{"type":"fields","token":"\#(token)","hasPassword":true}"#)
    for step in steps {
      switch step {
      case let .submit(password, how, own, change, form, user):
        post(controller, #"{"type":"submit","token":"\#(token)","username":"\#(user)","password":"\#(password)","how":"\#(how)","own":\#(own),"change":\#(change),"form":\#(form)}"#)
      case .after(let what): post(controller, #"{"type":"after","token":"\#(token)",\#(what)}"#)
      case let .fields(form, main): post(controller, #"{"type":"fields","token":"otherframe123456","hasPassword":true,"form":\#(form)}"#, main: main)
      case .reset(let main): post(controller, #"{"type":"reset","token":"\#(token)"}"#, main: main)
      case let .page(next, answer, byPerson):
        url = next
        shows = answer
        controller.tabDidNavigate(tab, byPerson: byPerson)
      case .loaded: controller.tabDidFinishLoading(tab)
      case .wait(let seconds):
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(waits.end(.seconds(seconds)), "\(name): no wait of \(seconds) s")
      }
      for _ in 0..<50 { await Task.yield() }
    }
  }

  private enum Outcome { case asks, keyButton, nothing }

  func testWhetherALoginAsksOnceThePageShowsWhatCameOfIt() async {
    typealias T = SignInOutcomeTests
    let rows: [(name: String, steps: [Step], outcome: Outcome)] = [
      // In the same page.
      ("just sent", [.submit()], .nothing),
      ("the form goes", [.submit(), .after(T.none), .wait(1)], .asks),
      ("the form goes, a moment ago", [.submit(), .after(T.none)], .nothing),
      ("the form goes at once", [.submit(), .after(T.noneAtOnce), .wait(3)], .asks),
      ("the form goes at once after a button of the page's", [.submit(own: false), .after(T.noneAtOnce)], .keyButton),
      ("the form goes and comes back", [.submit(), .after(T.none), .after(T.login())], .nothing),
      ("the password is emptied", [.submit(), .after(T.login(same: true))], .nothing),
      ("emptied, then the form goes", [.submit(), .after(T.login(same: true)), .after(T.none), .wait(1)], .asks),
      ("the form stays as it was", [.submit(), .wait(10)], .keyButton),
      ("the form stays, then is emptied", [.submit(), .wait(10), .after(T.login(same: true))], .nothing),
      ("the form stays, and goes later", [.submit(), .wait(10), .after(T.none), .wait(1)], .asks),
      ("nothing seen sending it, and the form gone", [.submit(how: "left"), .wait(1)], .asks),
      // A step more.
      ("a code is asked for", [.submit(), .after(T.code)], .keyButton),
      ("the code is taken", [.submit(), .after(T.code), .after(T.none), .wait(1)], .asks),
      ("the code's step goes back to the login", [.submit(), .after(T.code), .after(T.login())], .keyButton),
      ("another secret is asked for, and taken", [.submit(), .after(T.login(T.otherForm)), .after(T.none), .wait(1)], .asks),
      ("a new password is asked for", [.submit(), .after(#""state":"fresh""#)], .keyButton),
      // Sign-up and change.
      ("a sign-up shows the login next", [.submit(form: T.freshForm), .after(T.login()), .wait(1)], .asks),
      ("a change of password empties its form", [.submit(change: true), .after(T.login(same: true)), .wait(1)], .asks),
      // A new page.
      ("a page with no login", [.submit(how: "leaving"), .page(), .loaded, .wait(1)], .asks),
      ("a page still loading", [.submit(), .page()], .nothing),
      ("a page that never finishes loading", [.submit(), .page(), .wait(5)], .asks),
      ("another site", [.submit(), .page("https://app.example.org/home", shows: T.login()), .loaded, .wait(1)], .asks),
      ("the same form again", [.submit(), .page(shows: T.login()), .loaded, .wait(1)], .nothing),
      ("the login form again on a page that hops first", [.submit(), .page(), .page(shows: T.login()), .loaded, .wait(1)], .nothing),
      ("a code page", [.submit(), .page(shows: T.code), .loaded, .wait(1)], .keyButton),
      ("a code page, then no login", [.submit(), .page(shows: T.code), .loaded, .wait(1), .page(), .loaded, .wait(1)], .asks),
      ("another secret's page", [.submit(), .page(shows: T.login(T.otherForm)), .loaded, .wait(1)], .keyButton),
      ("a sign-up's login page", [.submit(form: T.freshForm), .page(shows: T.login()), .loaded, .wait(1)], .asks),
      ("a sign-up's form again", [.submit(form: T.freshForm), .page(shows: #""state":"fresh""#), .loaded, .wait(1)], .nothing),
      ("a change of password's form again", [.submit(change: true), .page(shows: T.login()), .loaded, .wait(1)], .keyButton),
      ("the person went elsewhere", [.submit(), .page(byPerson: true), .loaded], .keyButton),
      ("typed and not sent, then the person went elsewhere, told late",
       [.page("https://example.org/", byPerson: true), .submit(how: "leaving"), .loaded], .keyButton),
      ("nothing seen sending it, told after the next page started", [.page(), .submit(how: "leaving"), .loaded, .wait(1)], .asks),
      ("the person clicked a link", [.submit(), .after(#""state":"link""#), .page(), .loaded], .keyButton),
      ("the page writes itself again", [.submit(), .reset(), .wait(1)], .asks),
      // A sub-frame's.
      ("the same form in the new page's frame", [.submit(), .page(), .fields(T.form), .loaded, .wait(1)], .nothing),
    ]
    for row in rows {
      let controller = makeController()
      await run(row.steps, on: controller, row.name)
      XCTAssertEqual(prompts.map(\.password), row.outcome == .asks ? ["typed"] : [], row.name)
      XCTAssertEqual(controller.hasUnsureLogin(tabID: tab), row.outcome == .keyButton, "\(row.name): on the key button")
      waits.endAll()
    }
  }

  func testAMistypedPasswordIsNeverOfferedAndTheNextOneIs() async {
    let inPlace: [Step] = [.submit("wrong"), .after(Self.login(same: true)), .submit("right"), .after(Self.none), .wait(1)]
    let newPages: [Step] = [.submit("wrong"), .page(shows: Self.login()), .loaded, .wait(1),
                            .submit("right"), .page(), .loaded, .wait(1)]
    for (name, steps) in [("in the page", inPlace), ("on new pages", newPages)] {
      let controller = makeController([(SavedCredential(host: "example.com", username: "ada"), "old")])
      await run(steps, on: controller, name)
      XCTAssertEqual(prompts, [.init(host: "example.com", username: "ada", password: "right", isUpdate: true)], name)
      XCTAssertEqual(try controller.store.password(host: "example.com", username: "ada"), "old", "\(name): nothing saved unasked")
      waits.endAll()
    }
  }

  /// The first try failed in the page. Nothing was seen sending the second: only its form, or its page, going.
  func testANextTrySentUnseenIsTheOneOffered() async {
    let failed: [Step] = [.submit("wrong"), .after(Self.login(same: true))]
    let left = Step.submit("right", how: "left"), leaving = Step.submit("right", how: "leaving")
    let rows: [(name: String, steps: [Step], prompts: [String], keyButton: String?)] = [
      ("its form went", [left, .wait(1)], ["right"], nil),
      ("its form went, told after the page showed none", [.after(Self.none), left, .wait(1)], ["right"], nil),
      ("told after a code was asked for", [.after(Self.code), left], [], "right"),
      ("its page went", [leaving, .page(), .loaded, .wait(1)], ["right"], nil),
      ("its page went, told after the next one started", [.page(), leaving, .loaded, .wait(1)], ["right"], nil),
      ("the same password still in the box", [.submit("wrong", how: "leaving"), .page(), .loaded, .wait(1)], ["wrong"], nil),
    ]
    for row in rows {
      let controller = makeController()
      await run(failed + row.steps, on: controller, row.name)
      XCTAssertEqual(prompts.map(\.password), row.prompts, row.name)
      XCTAssertEqual(controller.unsureLogins[tab]?.login.password, row.keyButton, row.name)
      waits.endAll()
    }
    // A page may put something else in the box as it sends it: without a failed try, that's no next one.
    let controller = makeController()
    await run([.submit(), .submit("scrambled", how: "leaving"), .page(), .loaded, .wait(1)], on: controller, "sent once")
    XCTAssertEqual(prompts.map(\.password), ["typed"])
    waits.endAll()
  }

  /// After the first password the page asks for one in another form, with no username: its next secret, or the same one
  /// again after a wrong try. Nothing tells which, so Dew asks nothing.
  func testAPasswordAloneInAnotherFormIsOnlyOnTheKeyButton() async {
    let next = Self.login(Self.otherForm)
    func again(_ password: String = "second", how: String = "sent", form: String = SignInOutcomeTests.otherForm) -> Step {
      .submit(password, how: how, form: form, user: "")
    }
    let rows: [(name: String, steps: [Step], prompts: [String], keyButton: String?)] = [
      ("in the page", [.after(next), again(), .after(Self.none), .wait(1)], [], "second"),
      ("on a new page", [.page(shows: next), .loaded, .wait(1), again(), .page(), .loaded, .wait(1)], [], "second"),
      ("nothing seen sending it", [.after(next), again(how: "leaving"), .page(), .loaded, .wait(1)], [], "second"),
      ("told after the next page started", [.after(next), .page(), again(how: "leaving"), .loaded, .wait(1)], [], "second"),
      ("shown first, then sent", [.after(next), again(how: "unsure"), again(), .after(Self.none), .wait(1)], [], "second"),
      ("wrong again, then another", [.after(next), again(), .after(Self.login(Self.otherForm, same: true)), again("third"), .after(Self.none), .wait(1)],
       [], "third"),
      ("the same password again", [.after(next), again("typed"), .after(Self.none), .wait(1)], ["typed"], nil),
      ("a new password", [.after(next), again("fresh", form: Self.freshForm), .after(Self.none), .wait(1)], ["fresh"], nil),
    ]
    for row in rows {
      let controller = makeController()
      await run([.submit()] + row.steps, on: controller, row.name)
      XCTAssertEqual(prompts.map(\.password), row.prompts, row.name)
      XCTAssertEqual(controller.unsureLogins[tab]?.login.password, row.keyButton, row.name)
      XCTAssertEqual((prompts.first ?? controller.unsureLogins[tab]?.login)?.username, "ada", "\(row.name): the first try's username")
      waits.endAll()
    }
  }

  /// The form comes back after Dew asked: a prompt nobody answered goes, and an answer stands.
  func testAPromptIsTakenBackWhenItsFormComesBack() async {
    for answered in [false, true] {
      let controller = makeController()
      var withdrawn: [String] = []
      controller.onWithdrawSave = { _, pending in withdrawn.append(pending.password) }
      await run([.submit(), .after(Self.none), .wait(1)], on: controller, "asks")
      XCTAssertEqual(prompts.count, 1)
      if answered { controller.dismissSave(tabID: tab) }
      post(controller, #"{"type":"after","token":"\#(token)",\#(Self.login())}"#)
      XCTAssertEqual(withdrawn, answered ? [] : ["typed"])
      XCTAssertNil(controller.pendingSaves[tab])
      XCTAssertEqual(controller.waitingLogins[tab] != nil, !answered, "it waits again, for the form to go")
      waits.endAll()
    }
  }

  func testAWaitingPasswordIsErased() async {
    let rows: [(name: String, erase: @MainActor (PasswordsController) -> Void)] = [
      ("another login sent", { self.submit($0, "another") }),
      ("the page closing", { $0.tabDidClose(self.tab) }),
      ("Dew no longer the password manager", { $0.isActive = false }),
      ("ten minutes", { _ in XCTAssertTrue(self.waits.end(.seconds(600))) }),
    ]
    for row in rows {
      let controller = makeController()
      submit(controller)
      await settle { waits.asked.count == 2 }
      XCTAssertEqual(controller.waitingLogins[tab]?.password, "typed", row.name)
      row.erase(controller)
      await settle { controller.waitingLogins[tab]?.password != "typed" }
      XCTAssertNotEqual(controller.waitingLogins[tab]?.password, "typed", row.name)
      XCTAssertNil(controller.askedLogins[tab], row.name)
      waits.endAll()
    }
    // "Not now" to the first try, with a second one sent meanwhile.
    let controller = makeController()
    submit(controller)
    controller.ask(tabID: tab)
    submit(controller, "again")
    XCTAssertEqual(controller.waitingLogins[tab]?.password, "again")
    controller.dismissSave(tabID: tab)
    XCTAssertNil(controller.waitingLogins[tab], "Not now")
    waits.endAll()
  }

  func testAPopUpsWaitingLogin() async {
    // Closed by its page: it worked. By the person, before anything said so: only the opener's key button.
    for itself in [true, false] {
      let controller = makeController(), popup = UUID()
      submit(controller, tab: popup)
      let handed = controller.tabDidClose(popup, handingSaveTo: tab, closedItself: itself)
      XCTAssertEqual(handed?.password, itself ? "typed" : nil)
      XCTAssertEqual(controller.pendingSaves[tab]?.password, itself ? "typed" : nil)
      XCTAssertEqual(controller.hasUnsureLogin(tabID: tab), !itself)
      XCTAssertNil(controller.waitingLogins[popup])
      waits.endAll()
    }
  }

  func testAPageGoingOnInAnotherEngineKeepsWhatItAsks() async {
    let controller = makeController()
    submit(controller)
    controller.tabDidSwitchEngine(tab)
    await run([.page(), .loaded, .wait(1)], on: controller, "waiting")
    XCTAssertEqual(prompts.map(\.password), ["typed"])
    controller.tabDidSwitchEngine(tab)
    XCTAssertEqual(controller.pendingSaves[tab]?.password, "typed", "asked, and still to answer")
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
    declined.ask(tabID: tab)
    declined.dismissSave(tabID: tab)
    submit(declined, "typed2", how: "unsure")
    XCTAssertNil(declined.unsureLogins[tab], "Not now holds for the page")

    let held = makeController()
    submit(held)
    held.ask(tabID: tab)
    submit(held, "typed2", how: "unsure")
    XCTAssertNotNil(held.unsureLogins[tab])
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
