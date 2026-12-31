import XCTest
@testable import DewCore

/// "Use a strong password": what Dew makes for a site's rules, and that a password it filled is never lost
/// (`PasswordsController+NewPassword`).
@MainActor
final class StrongPasswordTests: XCTestCase {
  /// A store whose Keychain refuses to keep anything.
  private final class RefusingKeptStore: KeptPasswordStore {
    func keep(_ password: String, as kept: KeptPassword) throws { throw PasswordStoreError.keychain(errSecInteractionNotAllowed) }
    func keptPasswords() throws -> [KeptPassword] { [] }
    func password(ofKept id: UUID) throws -> String? { nil }
    func forgetKept(_ id: UUID) throws {}
  }

  /// Logins that go to another password app, whose own panel asks.
  private final class PanelStore: PasswordStore, @unchecked Sendable {
    let own = InMemoryPasswordStore([])
    var answer: PanelSave? = .saved
    private(set) var sent = 0
    var savesThroughPanel: Bool { true }
    func credentials() throws -> [SavedCredential] { try own.credentials() }
    func password(host: String, username: String) throws -> String? { try own.password(host: host, username: username) }
    func save(host: String, username: String, password: String, label: String) throws {
      try own.save(host: host, username: username, password: password, label: label)
    }
    func delete(host: String, username: String) throws { try own.delete(host: host, username: username) }
    func saveThroughPanel(host: String, username: String, password: String) async throws -> PanelSave {
      sent += 1
      guard let answer else { throw PasswordStoreError.noAccount }
      if answer == .saved { try own.save(host: host, username: username, password: password, label: "") }
      return answer
    }
  }

  private let tab = UUID()
  private let token = "abcdefgh12345678"
  private var pageURL = URL(string: "https://example.com/join")!
  private var store = InMemoryPasswordStore([])
  private var clock = Date(timeIntervalSince1970: 1_800_000_000)
  private var isPrivate = false
  private var filled: [String] = []
  private var saved = 0
  private var prompts: [PasswordsController.PendingSave] = []
  /// What was kept at the moment the page got each password.
  private var keptAtFill: [[String]] = []
  private var actions: [PasswordsController.RowAction] = []

  private func makeController(_ seed: [(SavedCredential, String)] = [], kept: (any KeptPasswordStore)? = nil) -> PasswordsController {
    store = InMemoryPasswordStore(seed)
    return relaunch(kept: kept)
  }

  /// A controller over the same store, as the next launch has.
  private func relaunch(kept: (any KeptPasswordStore)? = nil, logins: (any PasswordStore)? = nil) -> PasswordsController {
    let controller = PasswordsController(store: logins ?? store, kept: kept ?? store, importedPasswords: true)
    controller.mainFrameURL = { [unowned self] _ in pageURL }
    controller.now = { [unowned self] in clock }
    controller.lastPersonFocusInput = { [unowned self] _ in clock }
    controller.isPrivatePage = { [unowned self] _ in isPrivate }
    controller.onPendingSave = { [unowned self] _, pending in prompts.append(pending) }
    controller.onSavedStrongPassword = { [unowned self] _ in saved += 1 }
    controller.onRowAction = { [unowned self] _, action in actions.append(action) }
    controller.runScript = { _, _ in }
    controller.evaluateInFrame = { [unowned self] _, payload in
      keptAtFill.append(keptValues())
      filled.append(payload.password ?? "")
      return #"{"user":false,"pass":true}"#
    }
    return controller
  }

  private func keptValues() -> [String] {
    ((try? store.keptPasswords()) ?? []).compactMap { try? store.password(ofKept: $0.id) }
  }

  private func send(_ controller: PasswordsController, _ json: String, origin: String = "https://example.com", main: Bool = true) {
    controller.handle(name: PasswordsPageScript.messageName, body: json, origin: URL(string: origin), isMainFrame: main, tabID: tab)
  }

  private func focusNew(_ controller: PasswordsController, typed: String = "", filled: Bool = false, token: String? = nil,
                        origin: String = "https://example.com", main: Bool = true, extra: String = #""rules":"","pattern":"""#) {
    send(controller, #"{"type":"focus","token":"\#(token ?? self.token)","field":"newPassword","fieldId":7,"rect":{"x":1,"y":2,"width":240,"height":30},"dpr":2,"empty":true,"typed":"\#(typed)","filled":\#(filled),\#(extra)}"#,
         origin: origin, main: main)
  }

  private func focusLogin(_ controller: PasswordsController, field: String = "password", token: String = "loginform1234567") {
    send(controller, #"{"type":"focus","token":"\#(token)","field":"\#(field)","fieldId":3,"rect":{"x":1,"y":2,"width":240,"height":30},"dpr":2,"empty":true,"typed":""}"#)
  }

  private func submit(_ controller: PasswordsController, _ username: String, _ password: String, how: String = "sent") {
    send(controller, #"{"type":"submit","token":"\#(token)","username":"\#(username)","password":"\#(password)","how":"\#(how)"}"#)
    controller.ask(tabID: tab)
  }

  /// The person focuses the new-password box and takes the row at `index`.
  @discardableResult
  private func pick(_ controller: PasswordsController, row index: Int = 0, typed: String = "", token: String? = nil) async throws -> String {
    focusNew(controller, typed: typed, token: token)
    let password = try XCTUnwrap(controller.suggestions[tab]?.strongPasswords[safe: index])
    controller.selectRow(tabID: tab, index: index)
    guard case .useStrongPassword(password)? = actions.last else { XCTFail("the row's action is \(String(describing: actions.last))"); return password }
    try await controller.fillStrongPassword(tabID: tab, password: password)
    return password
  }

  // MARK: Where it shows

  func testTheRowShowsOnlyOnASecureSitesOwnBoxThePersonFocusedWhileDewSaves() {
    let controller = makeController([(SavedCredential(host: "example.com", username: "ada"), "old")])
    func shows() -> Bool { controller.suggestions[tab]?.visible == true }
    focusNew(controller)
    XCTAssertTrue(shows())
    XCTAssertEqual(controller.suggestions[tab]?.credentials, [], "no saved login on a new-password box")
    XCTAssertEqual(controller.suggestions[tab]?.rowCount, 1)
    XCTAssertNil(controller.touchRow(tabID: tab), "a finger resting on Touch ID never picks it")
    focusLogin(controller)
    XCTAssertEqual(controller.suggestions[tab]?.credentials.count, 1, "the site's login box is as it was")

    isPrivate = true
    focusNew(controller)
    XCTAssertFalse(shows(), "a private page")
    isPrivate = false
    pageURL = URL(string: "http://example.com/join")!
    focusNew(controller, origin: "http://example.com")
    XCTAssertFalse(shows(), "plain http")
    pageURL = URL(string: "https://example.com/join")!
    focusNew(controller, origin: "https://ads.example", main: false)
    XCTAssertFalse(shows(), "another site's frame")
    controller.lastPersonFocusInput = { _ in nil }
    focusNew(controller, token: "fresh123fresh123")
    XCTAssertFalse(shows(), "focused by the page")
    controller.lastPersonFocusInput = { [unowned self] _ in clock }
    focusNew(controller)
    XCTAssertTrue(shows())
    controller.isActive = false
    focusNew(controller)
    XCTAssertFalse(shows(), "an extension is the password manager")
  }

  // MARK: The pick

  func testNothingIsFilledWhenThePasswordCantBeKept() async throws {
    let controller = makeController(kept: RefusingKeptStore())
    do {
      try await pick(controller)
      XCTFail("filled a password Dew has no copy of")
    } catch { XCTAssertEqual(error as? PasswordsController.FillError, .notKept) }
    XCTAssertEqual(filled, [])
  }

  func testAPickIsKeptBeforeThePageHasItAndAPageThatDidntTakeItLeavesNoCopy() async throws {
    let controller = makeController()
    let password = try await pick(controller)
    XCTAssertEqual(filled, [password])
    XCTAssertEqual(keptAtFill, [[password]])

    let other = makeController()
    other.evaluateInFrame = { _, _ in #"{"user":false,"pass":false}"# }
    do { try await pick(other); XCTFail("the page refused it") } catch {}
    XCTAssertEqual(keptValues(), [])

    // Only a password the list offers.
    do { try await controller.fillStrongPassword(tabID: tab, password: "page-made-this"); XCTFail("filled") } catch {}
    XCTAssertEqual(filled, [password])
  }

  /// The page can't tell the person's ⏎ from an agent's, so its word for one picks nothing.
  func testAReturnKeyThePageReportsPicksNothing() {
    let controller = makeController()
    focusNew(controller)
    XCTAssertEqual(controller.suggestions[tab]?.selectedIndex, 0)
    send(controller, #"{"type":"key","token":"\#(token)","key":"enter"}"#)
    XCTAssertTrue(actions.isEmpty)
    XCTAssertEqual(controller.suggestions[tab]?.visible, true)

    let password = controller.suggestions[tab]?.strongPasswords.first
    XCTAssertTrue(controller.returnPicksStrongPassword(tabID: tab), "one the app saw the person press")
    XCTAssertEqual(actions, password.map { [.useStrongPassword($0)] })
    XCTAssertFalse(controller.returnPicksStrongPassword(tabID: tab), "the list is closed: the page's ⏎")
    focusNew(controller, filled: true, token: "filledbox1234567")
    XCTAssertFalse(controller.returnPicksStrongPassword(tabID: tab), "nothing highlighted: it sends the form")
  }

  // MARK: The form is sent

  func testANewLoginIsSavedWithoutAPromptAndItsCopyGoes() async throws {
    let controller = makeController()
    let password = try await pick(controller)
    submit(controller, "ada@example.com", password)
    XCTAssertEqual(try store.password(host: "example.com", username: "ada@example.com"), password)
    XCTAssertEqual(saved, 1)
    XCTAssertTrue(prompts.isEmpty)
    XCTAssertEqual(keptValues(), [], "the login has it")
    submit(controller, "ada@example.com", password)
    XCTAssertEqual(saved, 1, "sent again: already saved")
  }

  func testATwoStepSignUpIsSavedUnderTheUsernameOfItsFirstPage() async throws {
    let controller = makeController()
    send(controller, #"{"type":"username","token":"\#(token)","username":"ada@example.com"}"#)
    controller.tabDidNavigate(tab)
    let password = try await pick(controller, token: "secondpage123456")
    XCTAssertEqual(try store.keptPasswords().map(\.username), ["ada@example.com"])
    submit(controller, "", password)
    XCTAssertEqual(try store.password(host: "example.com", username: "ada@example.com"), password)
  }

  func testAFormWithNoUsernameSavesNothingAndTheCopyOutlivesTheApp() async throws {
    let controller = makeController()
    let password = try await pick(controller)
    submit(controller, "", password)
    XCTAssertEqual(try store.credentials(), [])
    XCTAssertTrue(prompts.isEmpty)
    XCTAssertEqual(saved, 0)

    // The next launch: the site's password box offers it, a username box doesn't (there's none to fill).
    let next = relaunch()
    focusLogin(next, field: "username", token: "usernamebox12345")
    XCTAssertNotEqual(next.suggestions[tab]?.visible, true)
    focusLogin(next)
    let kept = try XCTUnwrap(next.suggestions[tab]?.kept.first)
    XCTAssertEqual(kept.kind, .suggested)
    XCTAssertEqual(next.touchRow(tabID: tab), .kept(kept.id), "filled after Touch ID, as a login is")
    next.selectRow(tabID: tab, index: 0)
    XCTAssertEqual(actions.last, .fillKept(kept))
    try await next.fillKeptAndConfirm(tabID: tab, kept: kept, target: XCTUnwrap(next.passwordFillTarget(tabID: tab)))
    XCTAssertEqual(filled.last, password)
    // The sign-in it was for makes it a login.
    submit(next, "ada", password)
    XCTAssertEqual(try store.password(host: "example.com", username: "ada"), password)
    XCTAssertEqual(keptValues(), [])
  }

  func testAChangedPasswordAsksAndKeepsTheOldOne() async throws {
    let ada = SavedCredential(host: "example.com", username: "ada")
    let controller = makeController([(ada, "old-pass")])
    let password = try await pick(controller, typed: "ada")
    submit(controller, "ada", password)
    XCTAssertEqual(prompts, [.init(host: "example.com", username: "ada", password: password, isUpdate: true)])
    XCTAssertEqual(try store.password(host: "example.com", username: "ada"), "old-pass", "nothing replaced yet")

    // "Not now": the login stays and the new password can still be had.
    controller.dismissSave(tabID: tab)
    XCTAssertEqual(keptValues(), [password])
    submit(controller, "ada", password)
    XCTAssertEqual(prompts.count, 1, "declined in this tab")

    let next = relaunch()
    try await pick(next, typed: "ada")
    let newer = try XCTUnwrap(filled.last)
    submit(next, "ada", newer)
    try next.confirmSave(tabID: tab, username: "ada", password: newer)
    XCTAssertEqual(try store.password(host: "example.com", username: "ada"), newer)
    XCTAssertEqual(Set(keptValues()), [password, "old-pass"], "the replaced one is kept, the saved one's copy goes")
    XCTAssertEqual(try store.keptPasswords().first { $0.kind == .previous }?.username, "ada")
    XCTAssertEqual(saved, 0)
  }

  func testAPasswordChangedByHandAsksAsAnyOtherAndTheCopyStays() async throws {
    let controller = makeController()
    let password = try await pick(controller)
    submit(controller, "ada", password + "!")
    XCTAssertEqual(prompts.map(\.password), [password + "!"])
    XCTAssertEqual(keptValues(), [password])
  }

  func testARefusedPasswordCanBeSwappedForOneWithoutSymbolsAndTheLoginFollows() async throws {
    let controller = makeController()
    let first = try await pick(controller)
    submit(controller, "ada", first)
    // The site's answer is a new page.
    controller.tabDidNavigate(tab)
    focusNew(controller, token: "answerpage123456")
    let offered = try XCTUnwrap(controller.suggestions[tab]?.strongPasswords)
    XCTAssertEqual(offered.count, 2)
    XCTAssertTrue(offered[1].allSatisfy { $0.isLetter || $0.isNumber })
    let second = try await pick(controller, row: 1, token: "answerpage123456")
    submit(controller, "ada", second)
    XCTAssertTrue(prompts.isEmpty, "Dew saved that login itself a moment ago")
    XCTAssertEqual(try store.password(host: "example.com", username: "ada"), second)
    XCTAssertEqual(try store.keptPasswords().map(\.kind), [.previous], "the first, should the site have taken it")

    // Later on, it's a new password's page again.
    clock += PasswordsController.retryWindow
    controller.tabDidNavigate(tab)
    focusNew(controller, token: "laterpage1234567")
    XCTAssertEqual(controller.suggestions[tab]?.strongPasswords.count, 1)
  }

  func testDeletingALoginTakesThePasswordsItHadWithIt() async throws {
    let ada = SavedCredential(host: "example.com", username: "ada"), eve = SavedCredential(host: "example.com", username: "eve")
    let controller = makeController([(ada, "ada-old"), (eve, "eve-old")])
    for (user, page) in [("ada", "adaspage12345678"), ("eve", "evespage12345678")] {
      let password = try await pick(controller, typed: user, token: page)
      submit(controller, user, password)
      try controller.confirmSave(tabID: tab, username: user, password: password)
    }
    let unsent = try await pick(controller, typed: "ada", token: "unsentpage123456")
    XCTAssertEqual(Set(keptValues()), ["ada-old", "eve-old", unsent])
    try controller.deleteLogin(ada)
    XCTAssertEqual(try store.credentials(), [eve])
    XCTAssertEqual(Set(keptValues()), ["eve-old", unsent], "one that never became a login stays")
  }

  func testALoginDewSavedIsCorrectedUnaskedOnlyForAWhile() async throws {
    for (wait, asks) in [(PasswordsController.retryWindow - 1, false), (PasswordsController.retryWindow, true)] {
      let controller = makeController()
      prompts = []
      let first = try await pick(controller)
      submit(controller, "ada", first)
      clock += wait
      controller.tabDidNavigate(tab)
      let second = try await pick(controller, token: "laterpage1234567")
      submit(controller, "ada", second)
      XCTAssertEqual(prompts.map(\.isUpdate), asks ? [true] : [], "after \(wait) s")
      XCTAssertEqual(try store.password(host: "example.com", username: "ada"), asks ? first : second)
    }
  }

  /// A button beside the submit button (a "Create account" that isn't one): the picked password is saved as ever, and
  /// the form really sent after it saves and says nothing twice.
  func testAPickedPasswordIsSavedOnceWhicheverButtonSentIt() async throws {
    let controller = makeController()
    controller.offersUnsureLogins = true
    let password = try await pick(controller)
    submit(controller, "ada", password, how: "unsure")
    XCTAssertEqual(try store.password(host: "example.com", username: "ada"), password)
    submit(controller, "ada", password)
    XCTAssertEqual(saved, 1)
    XCTAssertEqual(prompts, [])
    XCTAssertFalse(controller.hasUnsureLogin(tabID: tab), "nothing left to offer")
  }

  func testAnotherPasswordAppsPanelIsTheOnlyAskAndTheCopyStaysUntilItSaves() async throws {
    for (answer, keeps, asks) in [(PanelSave.saved, false, false), (.notSaved, true, false), (nil, true, true)] {
      store = InMemoryPasswordStore([])
      prompts = []
      saved = 0
      let app = PanelStore()
      app.answer = answer
      let controller = relaunch(logins: app)
      let password = try await pick(controller)
      submit(controller, "ada", password)
      await controller.lastPanelSave?.value
      let name = String(describing: answer)
      XCTAssertEqual(app.sent, 1, name)
      XCTAssertEqual(saved, 0, "\(name): Dew saved nothing unasked")
      XCTAssertEqual(prompts.count, asks ? 1 : 0, "\(name): Dew asks only when the app can't take it")
      XCTAssertEqual(keptValues(), keeps ? [password] : [], name)
      XCTAssertEqual(try app.own.credentials().map(\.username), answer == .saved ? ["ada"] : [], name)
    }
  }

  func testAKeptPasswordIsGoneAfterThirtyDays() async throws {
    let controller = makeController()
    try await pick(controller)
    clock += KeptPassword.lifetime - 1
    focusLogin(controller)
    XCTAssertEqual(controller.suggestions[tab]?.kept.count, 1)
    clock += 1
    let next = relaunch()
    focusLogin(next)
    XCTAssertNotEqual(next.suggestions[tab]?.visible, true)
    XCTAssertEqual(keptValues(), [], "deleted, not only hidden")
  }

  // MARK: The password

  func testAPasswordMeetsTheSitesRulesOrThereIsNone() throws {
    var rng = PasswordGeneratorTests.SeededGenerator(state: 7)
    func matches(_ expression: String) -> (String) -> Bool { { $0.range(of: "^(?:\(expression))$", options: .regularExpression) != nil } }
    let styled = matches("[a-zA-Z0-9]{6}-[a-zA-Z0-9]{6}-[a-zA-Z0-9]{6}")
    let rows: [(name: String, rules: NewPasswordRules, meets: ((String) -> Bool)?)] = [
      ("no rules", NewPasswordRules(), styled),
      ("room for it", NewPasswordRules(minLength: 8, maxLength: 72), styled),
      ("16 at most", NewPasswordRules(maxLength: 16), matches(".{16}")),
      ("30 at least", NewPasswordRules(minLength: 30), matches(".{30}")),
      ("every character", NewPasswordRules(passwordRules: "allowed: ascii-printable; required: lower; required: upper; required: digit"), styled),
      ("no hyphen allowed", NewPasswordRules(passwordRules: "required: lower; required: upper; required: digit; max-consecutive: 2"), matches("[a-zA-Z0-9]{20}")),
      ("one of its symbols", NewPasswordRules(passwordRules: "minlength: 14; maxlength: 18; required: lower, upper; required: digit; required: [!#]"),
       { matches("[a-zA-Z0-9!#]{18}")($0) && $0.contains { "!#".contains($0) } && $0.contains(where: \.isNumber) }),
      ("a set with the rule's own marks", NewPasswordRules(passwordRules: "required: digit; required: lower; allowed: [;,:]]"), matches("[a-z0-9;,:\\]]{20}")),
      ("a pattern", NewPasswordRules(pattern: #"(?=.*\d)(?=.*[a-z])(?=.*[A-Z])[A-Za-z\d]{8,32}"#), matches("[a-zA-Z0-9]{20}")),
      ("a pattern that can't be read", NewPasswordRules(pattern: "(["), styled),
      ("rules that can't be read", NewPasswordRules(passwordRules: "::;required;minlength: x;[["), styled),
      ("too short to be strong", NewPasswordRules(maxLength: 8), nil),
      ("digits alone, too few", NewPasswordRules(maxLength: 12, passwordRules: "required: digit"), nil),
      ("a pattern nothing strong meets", NewPasswordRules(pattern: #"\d{4}"#), nil),
      ("longer than Dew makes", NewPasswordRules(minLength: 65), nil),
    ]
    for row in rows {
      for _ in 0..<50 {
        let password = SuggestedPassword.make(for: row.rules, using: &rng)
        guard let meets = row.meets else { XCTAssertNil(password, row.name); continue }
        XCTAssertTrue(password.map(meets) == true, "\(row.name): \(password ?? "none")")
      }
    }
    let plain = try XCTUnwrap(SuggestedPassword.make(for: NewPasswordRules(), symbols: false, using: &rng))
    XCTAssertTrue(matches("[a-zA-Z0-9]{20}")(plain))
    XCTAssertTrue(plain.contains(where: \.isNumber) && plain.contains(where: \.isUppercase) && plain.contains(where: \.isLowercase))
    XCTAssertNil(SuggestedPassword.make(for: NewPasswordRules(passwordRules: "required: [!]; required: lower"), symbols: false, using: &rng))
  }

  /// A page's pattern can be made to run for minutes: it stops, and counts as not met.
  func testAPatternMadeToRunForeverIsGivenUpOn() {
    XCTAssertNil(SuggestedPassword.make(for: NewPasswordRules(pattern: #"([a-zA-Z0-9-]+)+[^\x00-\x7f]"#)))
  }

  /// A page can change its rules and ask again as often as it likes: all of it gets a moment, until its next document.
  // not timing: it reads the work this thread did, which a busy Mac doesn't add to
  func testAPageThatKeepsAskingWithASlowPatternGetsAMoment() {
    func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
    let controller = makeController(), before = cpu()
    for length in 1...5 {
      for _ in 0..<2 { focusNew(controller, extra: #""min":\#(length),"rules":"","pattern":"([a-zA-Z0-9-]+)+[^\\x00-\\x7f]""#) }
    }
    XCTAssertLessThan(cpu() - before, 0.4)
    XCTAssertNotEqual(controller.suggestions[tab]?.visible, true)
    controller.tabDidNavigate(tab)
    focusNew(controller, token: "nextpage12345678")
    XCTAssertEqual(controller.suggestions[tab]?.visible, true)
  }

  func testTheNewPasswordMessageIsRefusedWithRulesTooLongToRead() {
    func body(_ rules: String) -> String {
      #"{"type":"focus","token":"\#(token)","field":"newPassword","fieldId":7,"rect":{"x":1,"y":2,"width":3,"height":4},"dpr":2,"empty":true,"typed":"","filled":true,"min":8,"max":-1,"rules":"\#(rules)","pattern":""}"#
    }
    guard case let .focus(_, .newPassword, _, _, _, _, _, _, box?)? = PasswordsPageMessage.decode(body("required: digit")) else { return XCTFail("not read") }
    XCTAssertEqual(box, .init(filled: true, rules: NewPasswordRules(minLength: 8, passwordRules: "required: digit")))
    XCTAssertNil(PasswordsPageMessage.decode(body(String(repeating: "x", count: 513))))
  }
}
