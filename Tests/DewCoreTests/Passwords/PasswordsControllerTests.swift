import XCTest
@testable import DewCore

@MainActor
final class PasswordsControllerTests: XCTestCase {
  private let tab = UUID()
  private let token = "tok0123456789"
  private var scripts: [String] = []
  private var actions: [PasswordsController.RowAction] = []
  private var pageURL = URL(string: "https://github.com/login")!

  private func makeController(_ seed: [(SavedCredential, String)] = [(SavedCredential(host: "github.com", username: "octo"), "hunter2")],
                              imported: Bool = true) -> PasswordsController {
    let controller = PasswordsController(store: InMemoryPasswordStore(seed), importedPasswords: imported)
    controller.runScript = { [unowned self] _, script in scripts.append(script) }
    controller.mainFrameURL = { [unowned self] _ in pageURL }
    controller.onRowAction = { [unowned self] _, action in actions.append(action) }
    controller.blurDelay = .milliseconds(10)
    return controller
  }

  private func send(_ controller: PasswordsController, _ json: String, origin: String = "https://github.com", main: Bool = true) {
    controller.handle(name: PasswordsPageScript.messageName, body: json, origin: URL(string: origin), isMainFrame: main, tabID: tab)
  }

  private func focus(_ controller: PasswordsController, token: String? = nil, origin: String = "https://github.com", main: Bool = true, empty: Bool = true) {
    send(controller, #"{"type":"focus","token":"\#(token ?? self.token)","field":"password","rect":{"x":100,"y":200,"width":240,"height":30},"dpr":2,"empty":\#(empty),"typed":""}"#,
         origin: origin, main: main)
  }

  func testIgnoresOtherMessagesAndInactiveState() {
    let controller = makeController()
    XCTAssertFalse(controller.handle(name: "other", body: "{}", origin: nil, isMainFrame: true, tabID: tab))
    controller.isActive = false
    focus(controller)
    XCTAssertNil(controller.suggestions[tab])
    XCTAssertTrue(scripts.isEmpty)
  }

  func testSuggestionsForTheSiteAndKeyboard() throws {
    let controller = makeController([(SavedCredential(host: "github.com", username: "octo"), "hunter2"),
                                     (SavedCredential(host: "gist.github.com", username: "amy"), "pw"),
                                     (SavedCredential(host: "gitlab.com", username: "x"), "pw")])
    send(controller, #"{"type":"fields","token":"\#(token)","hasPassword":true}"#)
    XCTAssertTrue(controller.tabsWithLoginFields.contains(tab))
    focus(controller)
    let suggestion = try XCTUnwrap(controller.suggestions[tab])
    XCTAssertTrue(suggestion.visible)
    XCTAssertEqual(suggestion.credentials.map(\.username), ["octo", "amy"])
    XCTAssertEqual(suggestion.rowCount, 3, "logins + More Passwords")
    XCTAssertEqual(suggestion.pageRect, CGRect(x: 100, y: 200, width: 240, height: 30))
    XCTAssertTrue(scripts.last!.contains(#""showing":true"#))
    XCTAssertTrue(scripts.last!.contains(#""targetOrigin":"https:\/\/github.com""#))

    send(controller, #"{"type":"key","token":"\#(token)","key":"down"}"#)
    XCTAssertEqual(controller.suggestions[tab]?.selectedIndex, 1)
    send(controller, #"{"type":"key","token":"other0000000","key":"down"}"#)
    XCTAssertEqual(controller.suggestions[tab]?.selectedIndex, 1, "other frames can't drive the list")
    send(controller, #"{"type":"key","token":"\#(token)","key":"enter"}"#)
    XCTAssertEqual(actions, [.fill(SavedCredential(host: "gist.github.com", username: "amy"))])
    XCTAssertEqual(controller.suggestions[tab]?.visible, false)

    focus(controller)
    send(controller, #"{"type":"key","token":"\#(token)","key":"up"}"#)
    send(controller, #"{"type":"key","token":"\#(token)","key":"up"}"#)
    XCTAssertEqual(controller.suggestions[tab]?.selectedIndex, -1)
    XCTAssertTrue(scripts.last!.contains(#""highlighted":false"#))
    send(controller, #"{"type":"key","token":"\#(token)","key":"escape"}"#)
    XCTAssertEqual(controller.suggestions[tab]?.visible, false)

    focus(controller)
    controller.selectRow(tabID: tab, index: 2)
    XCTAssertEqual(actions.last, .moreCredentials(host: "github.com", typedUsername: ""))
  }

  /// The list opens only with the site's logins in it: a site with none opens nothing, imported
  /// or not (it used to open with "More Passwords" and the import row alone). With logins, the import row until the first
  /// import.
  func testListOnlyWithTheSitesLoginsAndTheImportRowUntilPasswordsWereImported() throws {
    for imported in [false, true] {
      let elsewhere = makeController([(SavedCredential(host: "gitlab.com", username: "octo"), "hunter2")], imported: imported)
      focus(elsewhere)
      XCTAssertNil(elsewhere.suggestions[tab], "no logins for the site, imported \(imported): no list")
    }

    let controller = makeController(imported: false)
    focus(controller)
    let suggestion = try XCTUnwrap(controller.suggestions[tab])
    XCTAssertTrue(suggestion.visible)
    XCTAssertTrue(suggestion.showsImportRow)
    XCTAssertEqual(suggestion.rowCount, 3, "the login, More Passwords, the import row")
    controller.selectRow(tabID: tab, index: 2)
    XCTAssertEqual(actions, [.importPasswords])
  }

  func testCrossSiteFramesGetNothing() {
    let controller = makeController()
    focus(controller, origin: "https://evil.example", main: false)
    XCTAssertNil(controller.suggestions[tab])
    pageURL = URL(string: "https://evil.example/")!
    focus(controller, origin: "https://github.com", main: false)
    XCTAssertNil(controller.suggestions[tab], "a github.com frame inside another site isn't filled")
    focus(controller, origin: "chrome://settings", main: true)
    XCTAssertNil(controller.suggestions[tab])
  }

  func testIndependentSitesDoNotShareSavedLogins() throws {
    let first = SavedCredential(host: "first.wordpress.com", username: "alice")
    let second = SavedCredential(host: "second.wordpress.com", username: "bob")
    let controller = makeController([(first, "test password"), (second, "another test password")])
    pageURL = try XCTUnwrap(URL(string: "https://first.wordpress.com"))
    focus(controller, origin: "https://second.wordpress.com", main: false)
    XCTAssertNil(controller.suggestions[tab], "each site's frame gets only its own site's logins")

    focus(controller, origin: "https://first.wordpress.com")
    XCTAssertEqual(controller.suggestions[tab]?.credentials, [first])
    let scriptCount = scripts.count
    XCTAssertThrowsError(try controller.fill(tabID: tab, credential: second)) {
      XCTAssertEqual($0 as? PasswordsController.FillError, .notSameSite)
    }
    XCTAssertEqual(scripts.count, scriptCount)
  }

  func testSubFrameOffsetsComeFromTheMainFrameOnly() {
    let controller = makeController()
    focus(controller, token: "subframe0001", origin: "https://login.github.com", main: false)
    XCTAssertNotNil(controller.suggestions[tab])
    XCTAssertNil(controller.suggestions[tab]?.pageRect)
    send(controller, #"{"type":"offset","token":"subframe0001","x":50,"y":60}"#, origin: "https://login.github.com", main: false)
    XCTAssertNil(controller.suggestions[tab]?.pageRect)
    send(controller, #"{"type":"offset","token":"subframe0001","x":50,"y":60}"#)
    XCTAssertEqual(controller.suggestions[tab]?.pageRect, CGRect(x: 150, y: 260, width: 240, height: 30))
  }

  func testFillTargetsTheReportingFrameAndChecksTheSite() throws {
    let controller = makeController()
    focus(controller)
    try controller.fill(tabID: tab, credential: SavedCredential(host: "github.com", username: "octo"))
    let script = try XCTUnwrap(scripts.last)
    XCTAssertTrue(script.contains(#""action":"fill""#))
    XCTAssertTrue(script.contains(#""password":"hunter2""#))
    XCTAssertTrue(script.contains(#""token":"\#(token)""#))
    XCTAssertTrue(script.contains(#""pageOrigin":"https:\/\/github.com""#), "bound to the validated page origin")

    XCTAssertThrowsError(try controller.fill(tabID: tab, credential: SavedCredential(host: "gitlab.com", username: "x"))) {
      XCTAssertEqual($0 as? PasswordsController.FillError, .notSameSite)
    }
    pageURL = URL(string: "https://evil.example/")!
    XCTAssertThrowsError(try controller.fill(tabID: tab, credential: SavedCredential(host: "github.com", username: "octo"))) {
      XCTAssertEqual($0 as? PasswordsController.FillError, .notSameSite, "the page navigated to another site")
    }
    controller.tabDidNavigate(tab)
    XCTAssertThrowsError(try controller.fill(tabID: tab, credential: SavedCredential(host: "github.com", username: "octo"))) {
      XCTAssertEqual($0 as? PasswordsController.FillError, .noLoginField)
    }
  }

  /// The title-bar key button lists the page's logins (`.viewCredentials`) as soon as the page reports a login form; a
  /// pick fills that form even when no field was clicked yet (before, "No login form found").
  func testAPickFromTheKeyButtonFillsTheReportedFormWithoutAFocus() throws {
    let controller = makeController()
    send(controller, #"{"type":"fields","token":"subframe0001","hasPassword":true}"#, origin: "https://login.github.com", main: false)
    send(controller, #"{"type":"fields","token":"\#(token)","hasPassword":true}"#)
    send(controller, #"{"type":"fields","token":"subframe0002","hasPassword":true}"#, origin: "https://login.github.com", main: false)
    let octo = SavedCredential(host: "github.com", username: "octo")
    try controller.fill(tabID: tab, credential: octo)
    let script = try XCTUnwrap(scripts.last)
    XCTAssertTrue(script.contains(#""action":"fill""#))
    XCTAssertTrue(script.contains(#""token":"\#(token)""#), "the main frame's form, not a sub-frame reported after it")
    XCTAssertTrue(script.contains(#""targetOrigin":"https:\/\/github.com""#))

    // A form only in another site's frame is never a target.
    let other = makeController()
    send(other, #"{"type":"fields","token":"\#(token)","hasPassword":true}"#, origin: "https://evil.example", main: false)
    XCTAssertTrue(other.tabsWithLoginFields.contains(tab))
    XCTAssertThrowsError(try other.fill(tabID: tab, credential: octo)) {
      XCTAssertEqual($0 as? PasswordsController.FillError, .noLoginField)
    }

    // The form belongs to its document.
    controller.tabDidNavigate(tab)
    XCTAssertThrowsError(try controller.fill(tabID: tab, credential: octo)) {
      XCTAssertEqual($0 as? PasswordsController.FillError, .noLoginField)
    }
  }

  /// Dew Agent's sign-in (`agentFill`): the person's fill's site rules, plus a secure page; the form the page reported, or
  /// with none yet (an email-first step) the top frame's own, found by the page script; and what the page said it did.
  func testDewAgentFillChecksTheSiteAndSendsTheReportedForm() async throws {
    let octo = SavedCredential(host: "github.com", username: "octo")
    let controller = makeController()
    var evaluated: [String] = []
    var answer: String? = #"{"user":true,"pass":true,"submitted":true}"#
    controller.evaluate = { _, script in evaluated.append(script); return answer }

    send(controller, #"{"type":"fields","token":"\#(token)","hasPassword":true}"#)
    let signedIn = await controller.agentFill(tabID: tab, credential: octo)
    XCTAssertEqual(signedIn, .init(.filled(password: true, submitted: true), password: "hunter2"))
    let script = try XCTUnwrap(evaluated.last)
    XCTAssertTrue(script.contains(#""agent":true"#), "the page script sends the form")
    XCTAssertTrue(script.contains(#""token":"\#(token)""#), "the frame that reported the form")
    XCTAssertTrue(script.contains(#""pageOrigin":"https:\/\/github.com""#))

    // Another site's login, an insecure page, a page that moved to another site: nothing read, nothing run.
    evaluated = []
    let gitlab = await controller.agentFill(tabID: tab, credential: SavedCredential(host: "gitlab.com", username: "x"))
    XCTAssertEqual(gitlab.outcome, .otherSite)
    XCTAssertNil(gitlab.password)
    pageURL = URL(string: "http://github.com/login")!
    let got1 = await controller.agentFill(tabID: tab, credential: octo)
    XCTAssertEqual(got1, .init(.otherSite), "http is never filled for Dew Agent")
    pageURL = URL(string: "https://evil.example/")!
    let got2 = await controller.agentFill(tabID: tab, credential: octo)
    XCTAssertEqual(got2, .init(.otherSite))
    XCTAssertTrue(evaluated.isEmpty)

    pageURL = URL(string: "https://github.com/login")!
    controller.tabDidNavigate(tab)

    // No form reported yet (an email first): the top frame's own, by no frame's token; a first step comes back as one.
    answer = #"{"user":true,"pass":false,"submitted":true}"#
    let first = await controller.agentFill(tabID: tab, credential: octo)
    XCTAssertEqual(first.outcome, .filled(password: false, submitted: true))
    XCTAssertTrue(try XCTUnwrap(evaluated.last).contains(#""token":"""#))
    XCTAssertTrue(evaluated.last!.contains(#""targetOrigin":"https:\/\/github.com""#))
    answer = #"{"user":false,"pass":false,"submitted":false}"#
    let got4 = await controller.agentFill(tabID: tab, credential: octo).outcome
    XCTAssertEqual(got4, .noLoginField)
    answer = nil
    let got5 = await controller.agentFill(tabID: tab, credential: octo).outcome
    XCTAssertEqual(got5, .noLoginField, "a page that couldn't run it")
    answer = #""relayed""#
    let got3 = await controller.agentFill(tabID: tab, credential: octo).outcome
    XCTAssertEqual(got3, .sentToFrame, "a same-site frame took it: what it did can't come back")
    answer = #"{"notLogin":true,"user":false,"pass":false,"submitted":false}"#
    let got8 = await controller.agentFill(tabID: tab, credential: octo).outcome
    XCTAssertEqual(got8, .notLogin, "a form that does more than sign in")
    answer = #"{"user":false,"pass":true,"submitted":false,"button":"Delete my account"}"#
    let left = await controller.agentFill(tabID: tab, credential: octo)
    XCTAssertEqual(left.outcome, .filled(password: true, submitted: false))
    XCTAssertEqual(left.button, "Delete my account", "the button Dew left for Dew Agent's own click")

    // A page on this Mac counts as secure; with another password manager Dew fills nothing.
    pageURL = URL(string: "http://127.0.0.1:8080/login")!
    let local = makeController([(SavedCredential(host: "127.0.0.1", username: "dev"), "pw-local")])
    local.evaluate = { _, _ in #"{"user":true,"pass":true,"submitted":false}"# }
    let dev = SavedCredential(host: "127.0.0.1", username: "dev")
    let got6 = await local.agentFill(tabID: tab, credential: dev).outcome
    XCTAssertEqual(got6, .filled(password: true, submitted: false))
    local.isActive = false
    let got7 = await local.agentFill(tabID: tab, credential: dev).outcome
    XCTAssertEqual(got7, .unavailable)
  }

  /// One-time codes: a code field lists only the site's logins with a code (no More Passwords…, no import row), a pick
  /// is a code fill (`.fillCode`) of the login's code at that moment into that field by the password fill's checks, and
  /// a list hidden since doesn't turn a later fill into one; Dew Agent's fill carries the code for a code
  /// step, says whether the code may be on the page, and with an Allow that covers only the code step sends no username
  /// or password.
  func testCodeFieldsListLoginsWithACodeAndFillItsCurrentCode() async throws {
    let octo = SavedCredential(host: "github.com", username: "octo"), amy = SavedCredential(host: "github.com", username: "amy")
    let controller = makeController([(octo, "hunter2"), (amy, "pw")], imported: false)
    let seed = try XCTUnwrap(OneTimeCodeSeed.parse("JBSWY3DPEHPK3PXP"))
    try controller.store.saveOneTimeCode(seed, host: "github.com", username: "octo")
    controller.storeDidChange()
    let clock = Date(timeIntervalSince1970: 1_700_000_015)
    controller.now = { clock }
    let codeFocus = #"{"type":"focus","token":"\#(token)","field":"code","rect":{"x":100,"y":200,"width":240,"height":30},"dpr":2,"empty":true,"typed":""}"#

    send(controller, codeFocus)
    let suggestion = try XCTUnwrap(controller.suggestions[tab])
    XCTAssertTrue(suggestion.isCode && suggestion.visible)
    XCTAssertEqual(suggestion.credentials, [octo], "only the login with a code")
    XCTAssertFalse(suggestion.showsImportRow)
    XCTAssertEqual(suggestion.rowCount, 1)
    controller.selectRow(tabID: tab, index: 1)
    XCTAssertTrue(actions.isEmpty, "no More Passwords… row on a code field")
    controller.selectRow(tabID: tab, index: 0)
    XCTAssertEqual(actions, [.fillCode(octo)], "a pick on a code field is a code fill")
    try controller.fillCode(tabID: tab, credential: octo)
    let script = try XCTUnwrap(scripts.last)
    XCTAssertTrue(script.contains(#""code":"\#(seed.code(at: clock))""#), script)
    XCTAssertFalse(script.contains("hunter2"), "a code field never gets the password")
    XCTAssertTrue(script.contains(#""token":"\#(token)""#))
    XCTAssertThrowsError(try controller.fillCode(tabID: tab, credential: amy)) { XCTAssertEqual($0 as? PasswordsController.FillError, .missingCode) }
    pageURL = URL(string: "https://evil.example/")!
    XCTAssertThrowsError(try controller.fillCode(tabID: tab, credential: octo)) { XCTAssertEqual($0 as? PasswordsController.FillError, .notSameSite) }
    pageURL = URL(string: "https://github.com/login")!
    // The list is gone (hidden by the pick): a later fill of the login (the credentials modal's Fill) is a password fill.
    XCTAssertEqual(controller.suggestions[tab]?.visible, false)
    try controller.fill(tabID: tab, credential: octo)
    XCTAssertTrue(try XCTUnwrap(scripts.last).contains(#""password":"hunter2""#), "a stale code list doesn't make it a code fill")
    XCTAssertFalse(scripts.last!.contains(#""code""#))

    // No login with a code on the site: no list.
    try controller.store.saveOneTimeCode(nil, host: "github.com", username: "octo")
    controller.storeDidChange()
    send(controller, codeFocus)
    XCTAssertEqual(controller.suggestions[tab]?.visible, false)
    try controller.store.saveOneTimeCode(seed, host: "github.com", username: "octo")
    controller.storeDidChange()

    // Dew Agent: the code goes along; the answer says what the page did with it.
    controller.tabDidNavigate(tab)
    var evaluated: [String] = []
    var answer: String? = #"{"code":true,"submitted":true,"button":"Verify","codeKind":"app"}"#
    controller.evaluate = { _, script in evaluated.append(script); return answer }
    let step = await controller.agentFill(tabID: tab, credential: octo, password: false)
    XCTAssertEqual(step.outcome, .code(submitted: true))
    XCTAssertEqual(step.code, seed.code(at: clock))
    XCTAssertNil(step.password, "an Allow for the code step reads no password")
    XCTAssertTrue(step.codeFilled)
    let sent = try XCTUnwrap(evaluated.last)
    XCTAssertTrue(sent.contains(#""codeOnly":true"#) && !sent.contains("hunter2") && !sent.contains(#""username""#), sent)

    XCTAssertTrue(step.codeReachedPage)
    // `codeReachedPage`: whether what Dew Agent reads is scrubbed of the code (it may be on the page).
    let cases: [(String?, PasswordsController.AgentFillOutcome, Bool, OneTimeCodeKind?, Bool)] = [
      (#"{"codeKind":"phone"}"#, .codeWanted(.phone), false, .phone, false),
      (#"{"codeKind":"email"}"#, .codeWanted(.email), false, .email, false),
      (#"{"needsAllow":true}"#, .needsAllow, false, nil, false),
      (#"{"notLogin":true}"#, .notLogin, false, nil, false),
      (#"{"user":true,"pass":true,"submitted":true,"code":true}"#, .filled(password: true, submitted: true), true, nil, true),
      (#"{"user":true,"pass":true,"submitted":false,"codeKind":"phone"}"#, .filled(password: true, submitted: false), false, .phone, false),
      (#""relayed""#, .sentToFrame, false, nil, true),
      (nil, .noLoginField, false, nil, true),
    ]
    for (page, outcome, codeFilled, kind, reached) in cases {
      answer = page
      let filled = await controller.agentFill(tabID: tab, credential: octo)
      XCTAssertEqual(filled.outcome, outcome, page ?? "no answer")
      XCTAssertEqual(filled.codeFilled, codeFilled, page ?? "no answer")
      XCTAssertEqual(filled.codeKind, kind, page ?? "no answer")
      XCTAssertEqual(filled.codeReachedPage, reached, page ?? "no answer")
    }
    XCTAssertTrue(try XCTUnwrap(evaluated.last).contains("hunter2"), "a whole sign-in's Allow sends the password")

    // A code with under 3 seconds left is waited out, and the next one goes.
    var waited: [Duration] = []
    var late = Date(timeIntervalSince1970: 1_700_000_038)
    controller.now = { late }
    controller.sleep = { duration in waited.append(duration); late = late.addingTimeInterval(2) }
    let fresh = await controller.agentFill(tabID: tab, credential: octo)
    XCTAssertEqual(waited, [.seconds(2)])
    XCTAssertEqual(fresh.code, seed.code(at: Date(timeIntervalSince1970: 1_700_000_040)))
  }

  /// Another password manager is the default: a tab Dew Agent watches takes only what Dew Agent needs: the form, and the
  /// person's own sign-in, noticed for "Let Dew Agent use this login next time?" (no "Save password?", no list), once; and
  /// Dew Agent's fill. An unwatched tab takes nothing.
  func testAnAgentTabNoticesThePersonsSignInWhileAnotherManagerIsTheDefault() async {
    let controller = makeController([(SavedCredential(host: "github.com", username: "octo"), "hunter2")])
    controller.isActive = false
    var prompted = 0
    controller.onPendingSave = { _, _ in prompted += 1 }
    send(controller, #"{"type":"submit","token":"\#(token)","username":"ana","password":"new-pass"}"#)
    XCTAssertNil(controller.takeNoticedLogin(tabID: tab), "not watched: nothing")

    controller.watchForAgent(tab)
    focus(controller)
    XCTAssertNil(controller.suggestions[tab], "no list for the person while another manager is the default")
    send(controller, #"{"type":"submit","token":"\#(token)","username":"ana","password":"new-pass"}"#)
    XCTAssertEqual(prompted, 0, "no Save password?")
    let noticed = controller.takeNoticedLogin(tabID: tab)
    XCTAssertEqual(noticed?.username, "ana")
    XCTAssertEqual(noticed?.isUpdate, false)
    XCTAssertNil(controller.takeNoticedLogin(tabID: tab), "once")

    send(controller, #"{"type":"submit","token":"\#(token)","username":"octo","password":"hunter2"}"#)
    XCTAssertNil(controller.takeNoticedLogin(tabID: tab), "the login Dew has already: no offer")
    send(controller, #"{"type":"submit","token":"\#(token)","username":"octo","password":"hunter3"}"#)
    XCTAssertEqual(controller.takeNoticedLogin(tabID: tab)?.isUpdate, true, "another password: the offer to update")

    controller.evaluate = { _, _ in #"{"user":true,"pass":true,"submitted":true}"# }
    let filled = await controller.agentFill(tabID: tab, credential: SavedCredential(host: "github.com", username: "octo"))
    XCTAssertEqual(filled.outcome, .filled(password: true, submitted: true), "Dew Agent's fill on a watched tab")

    // The watch is for the site: the same site's next page keeps it; another site ends it, with what it
    // noticed.
    var clock = Date(timeIntervalSince1970: 1_000)
    controller.now = { clock }
    pageURL = URL(string: "https://github.com/session")!
    controller.tabDidNavigate(tab)
    XCTAssertTrue(controller.agentTabs.contains(tab), "the same site's next page: still watched")
    send(controller, #"{"type":"submit","token":"\#(token)","username":"ana","password":"p2"}"#)
    pageURL = URL(string: "https://evil.example/")!
    controller.tabDidNavigate(tab)
    XCTAssertFalse(controller.agentTabs.contains(tab), "another site: the watch ends")
    XCTAssertNil(controller.takeNoticedLogin(tabID: tab), "with what it noticed")
    send(controller, #"{"type":"submit","token":"\#(token)","username":"ana","password":"p3"}"#, origin: "https://evil.example")
    XCTAssertNil(controller.takeNoticedLogin(tabID: tab), "a later document can't queue an offer")

    // A watch lasts a while only, and ends once Dew Agent's offer is answered or its sign-in finished.
    pageURL = URL(string: "https://github.com/login")!
    controller.watchForAgent(tab)
    XCTAssertTrue(controller.agentTabs.contains(tab))
    send(controller, #"{"type":"submit","token":"\#(token)","username":"ana","password":"p4"}"#)
    clock += controller.agentWatchLifetime + 1
    XCTAssertFalse(controller.agentTabs.contains(tab), "past its time: no longer watched")
    XCTAssertNil(controller.takeNoticedLogin(tabID: tab), "what it noticed goes with it")
    controller.watchForAgent(tab)
    controller.endAgentWatch(tab)
    XCTAssertFalse(controller.agentTabs.contains(tab), "ended")
  }

  func testSavePrompt() throws {
    let controller = makeController()
    var prompts: [PasswordsController.PendingSave] = []
    controller.onPendingSave = { _, pending in prompts.append(pending) }

    send(controller, #"{"type":"submit","token":"\#(token)","username":"octo","password":"hunter2"}"#)
    XCTAssertTrue(prompts.isEmpty, "already saved")
    // The login Dew suggests and fills on any host of the site, sent from another one of its hosts, or with the username
    // in another case (an email the page or the person typed in capitals).
    send(controller, #"{"type":"submit","token":"\#(token)","username":"octo","password":"hunter2"}"#, origin: "https://login.github.com")
    send(controller, #"{"type":"submit","token":"\#(token)","username":"Octo","password":"hunter2"}"#)
    XCTAssertTrue(prompts.isEmpty, "already saved for the site")
    send(controller, #"{"type":"submit","token":"\#(token)","username":"octo","password":"other-pass"}"#, origin: "https://login.github.com")
    XCTAssertEqual(prompts.last, .init(host: "github.com", username: "octo", password: "other-pass", isUpdate: true),
                   "a changed password updates the site's saved login, not a new one for the frame's host")
    // A copy on another host already has the password typed here, but the frame's host's own login (the one Dew fills
    // here) is stale: it's offered the update.
    try controller.store.save(host: "login.github.com", username: "octo", password: "fresh", label: "")
    controller.storeDidChange()
    send(controller, #"{"type":"submit","token":"\#(token)","username":"octo","password":"fresh"}"#)
    XCTAssertEqual(prompts.last, .init(host: "github.com", username: "octo", password: "fresh", isUpdate: true))
    try controller.store.delete(host: "login.github.com", username: "octo")
    controller.storeDidChange()
    send(controller, #"{"type":"submit","token":"\#(token)","username":"octo","password":"new-pass"}"#)
    XCTAssertEqual(prompts.last, .init(host: "github.com", username: "octo", password: "new-pass", isUpdate: true))
    send(controller, #"{"type":"submit","token":"\#(token)","username":"amy","password":"pw"}"#, origin: "https://gist.github.com", main: false)
    XCTAssertEqual(prompts.last, .init(host: "gist.github.com", username: "amy", password: "pw", isUpdate: false),
                   "saved for the submitting frame's host")

    let revision = controller.revision
    try controller.confirmSave(tabID: tab, username: "amy2", password: "pw2")
    XCTAssertNil(controller.pendingSaves[tab])
    XCTAssertEqual(try controller.store.password(host: "gist.github.com", username: "amy2"), "pw2")
    XCTAssertNil(try controller.store.password(host: "gist.github.com", username: "amy"))
    XCTAssertGreaterThan(controller.revision, revision)

    // An update declined from another host of the site isn't offered again there.
    send(controller, #"{"type":"submit","token":"\#(token)","username":"octo","password":"newer-pass"}"#, origin: "https://login.github.com")
    XCTAssertEqual(prompts.last?.host, "github.com")
    let asked = prompts.count
    controller.dismissSave(tabID: tab)
    send(controller, #"{"type":"submit","token":"\#(token)","username":"octo","password":"newer-pass"}"#, origin: "https://login.github.com")
    XCTAssertEqual(prompts.count, asked)
  }

  func testUpdatingFromThePromptKeepsTheLabelAndOtherLogins() throws {
    let controller = makeController([(SavedCredential(host: "github.com", username: "octo", label: "work"), "hunter2")])
    send(controller, #"{"type":"submit","token":"\#(token)","username":"octo","password":"new-pass"}"#)
    XCTAssertEqual(controller.pendingSaves[tab]?.isUpdate, true)
    try controller.confirmSave(tabID: tab, username: "octo", password: "new-pass")
    XCTAssertEqual(try controller.store.password(host: "github.com", username: "octo"), "new-pass")
    XCTAssertEqual(try controller.store.credentials().first?.label, "work", "the label survives a password update")

    // A username edited in the prompt saves a new login; the one the page submitted under stays.
    send(controller, #"{"type":"submit","token":"\#(token)","username":"octo","password":"newer-pass"}"#)
    try controller.confirmSave(tabID: tab, username: "octo-2", password: "newer-pass")
    XCTAssertEqual(try controller.store.password(host: "github.com", username: "octo"), "new-pass")
    XCTAssertEqual(try controller.store.password(host: "github.com", username: "octo-2"), "newer-pass")
  }

  func testAFailedReadIsRetriedLaterNotOnEveryCall() {
    let store = FlakyPasswordStore()
    let controller = PasswordsController(store: store)
    var clock = Date(timeIntervalSinceReferenceDate: 0)
    controller.now = { clock }
    store.failing = true
    for _ in 0..<5 { XCTAssertEqual(controller.allCredentials(), []) }
    XCTAssertEqual(store.reads, 1, "a refused read (a locked keychain's unlock prompt) isn't repeated on every call")

    store.failing = false
    clock += controller.retryAfterFailedRead - 1
    XCTAssertEqual(controller.allCredentials(), [])
    XCTAssertEqual(store.reads, 1)
    clock += 1
    XCTAssertEqual(controller.allCredentials().map(\.username), ["octo"], "asked again once the retry delay passed")
    XCTAssertEqual(store.reads, 2)

    store.failing = true
    controller.storeDidChange()
    XCTAssertEqual(controller.allCredentials(), [])
    store.failing = false
    controller.storeDidChange()
    XCTAssertEqual(controller.allCredentials().map(\.username), ["octo"], "a store change asks again at once")
    XCTAssertEqual(store.reads, 4)
  }

  func testNoSavePromptWhileTheStoreCantSave() {
    let store = FlakyPasswordStore()
    store.saves = false
    let controller = PasswordsController(store: store)
    var prompts = 0
    controller.onPendingSave = { _, _ in prompts += 1 }
    controller.handle(name: PasswordsPageScript.messageName, body: #"{"type":"submit","token":"\#(token)","username":"u","password":"p"}"#,
                      origin: URL(string: "https://github.com"), isMainFrame: true, tabID: tab)
    XCTAssertEqual(prompts, 0)
    XCTAssertNil(controller.pendingSaves[tab])
    store.saves = true
    store.failing = true
    controller.handle(name: PasswordsPageScript.messageName, body: #"{"type":"submit","token":"\#(token)","username":"u","password":"p"}"#,
                      origin: URL(string: "https://github.com"), isMainFrame: true, tabID: tab)
    XCTAssertEqual(prompts, 0, "a store that won't say whether the login is saved (a refused read) asks nothing")
    store.failing = false
    controller.handle(name: PasswordsPageScript.messageName, body: #"{"type":"submit","token":"\#(token)","username":"u","password":"p"}"#,
                      origin: URL(string: "https://github.com"), isMainFrame: true, tabID: tab)
    XCTAssertEqual(prompts, 1)
  }

  func testDeclinedLoginsArentOfferedAgainInTheTab() {
    let controller = makeController([])
    var prompts = 0
    controller.onPendingSave = { _, _ in prompts += 1 }
    let body = #"{"type":"submit","token":"\#(token)","username":"u","password":"p"}"#
    send(controller, body)
    send(controller, body)
    XCTAssertEqual(prompts, 1, "a pending prompt isn't repeated")
    controller.dismissSave(tabID: tab)
    send(controller, body)
    send(controller, #"{"type":"submit","token":"\#(token)","username":"u","password":"other"}"#)
    XCTAssertEqual(prompts, 1, "Not now sticks for the tab")
    controller.tabDidClose(tab)
    send(controller, body)
    XCTAssertEqual(prompts, 2)
  }

  func testThePromptGoesWithItsPageUnlessAnotherPageHasTheSameLoginPending() {
    let controller = makeController([])
    let other = UUID()
    let body = #"{"type":"submit","token":"\#(token)","username":"u","password":"p"}"#
    send(controller, body)
    XCTAssertTrue(controller.isPromptOrphaned(byClosing: tab, host: "github.com", username: "u"), "its only page closing takes the prompt")
    XCTAssertFalse(controller.isPromptOrphaned(byClosing: tab, host: "github.com", username: "someone-else"), "another login's prompt stays")
    XCTAssertFalse(controller.isPromptOrphaned(byClosing: tab, host: "gist.github.com", username: "u"), "another site's prompt stays")
    XCTAssertFalse(controller.isPromptOrphaned(byClosing: other, host: "github.com", username: "u"), "closing a page with nothing pending")

    controller.handle(name: PasswordsPageScript.messageName, body: body, origin: URL(string: "https://github.com"), isMainFrame: true, tabID: other)
    XCTAssertFalse(controller.isPromptOrphaned(byClosing: tab, host: "github.com", username: "u"),
                   "the same login pending in another page: the prompt still has a page to save for")
    controller.tabDidClose(other)
    XCTAssertTrue(controller.isPromptOrphaned(byClosing: tab, host: "github.com", username: "u"))
    controller.tabDidClose(tab)
    XCTAssertFalse(controller.isPromptOrphaned(byClosing: tab, host: "github.com", username: "u"), "nothing left pending once it closed")

    // The prompt shows the page's first login; a second one on the page (its own form after a frame's) replaces the
    // pending save, and the prompt still goes with the page.
    send(controller, body)
    controller.promptDidShow(for: tab)
    controller.handle(name: PasswordsPageScript.messageName, body: #"{"type":"submit","token":"\#(token)","username":"v","password":"q"}"#,
                      origin: URL(string: "https://gitlab.com"), isMainFrame: true, tabID: tab)
    XCTAssertEqual(controller.pendingSaves[tab]?.host, "gitlab.com")
    XCTAssertFalse(controller.isPromptOrphaned(byClosing: other, host: "github.com", username: "u"), "another page closing leaves it")
    XCTAssertTrue(controller.isPromptOrphaned(byClosing: tab, host: "github.com", username: "u"), "the page it was shown for closing takes it")
  }

  // A site's sign-in pop-up is a page of its own (`PasswordsSystem+Popups`) that closes once its login is submitted:
  // its unanswered save goes to the page that opened it, which asks.
  func testAClosingPageHandsItsUnansweredSaveToTheOneThatAsks() {
    let controller = makeController([])
    let opener = UUID()
    let body = #"{"type":"submit","token":"\#(token)","username":"u","password":"p"}"#
    send(controller, body)
    controller.promptDidShow(for: tab)
    XCTAssertEqual(controller.tabDidClose(tab, handingSaveTo: opener), .init(host: "github.com", username: "u", password: "p", isUpdate: false))
    XCTAssertNil(controller.pendingSaves[tab])
    XCTAssertEqual(controller.pendingSaves[opener]?.username, "u", "the opener has it to ask")
    XCTAssertTrue(controller.isPromptOrphaned(byClosing: opener, host: "github.com", username: "u"), "a prompt shown for it now goes with the opener")

    // Declined in the pop-up stays declined; the opener's own pending save isn't replaced; nothing pending hands nothing.
    let popup = UUID(), other = UUID()
    controller.handle(name: PasswordsPageScript.messageName, body: #"{"type":"submit","token":"\#(token)","username":"w","password":"x"}"#,
                      origin: URL(string: "https://github.com"), isMainFrame: true, tabID: popup)
    controller.dismissSave(tabID: popup)
    controller.handle(name: PasswordsPageScript.messageName, body: body, origin: URL(string: "https://github.com"), isMainFrame: true, tabID: popup)
    XCTAssertNil(controller.tabDidClose(popup, handingSaveTo: opener), "the opener keeps the save it has")
    XCTAssertEqual(controller.pendingSaves[opener]?.username, "u")
    XCTAssertNil(controller.pendingSaves[popup])
    controller.dismissSave(tabID: opener)
    controller.handle(name: PasswordsPageScript.messageName, body: #"{"type":"submit","token":"\#(token)","username":"w","password":"x"}"#,
                      origin: URL(string: "https://github.com"), isMainFrame: true, tabID: opener)
    XCTAssertNil(controller.pendingSaves[opener], "a login declined in the pop-up isn't asked again over its opener")
    XCTAssertNil(controller.tabDidClose(other, handingSaveTo: opener))
  }

  func testTwoStepLoginsUseTheRememberedUsername() {
    let controller = makeController([])
    var now = Date(timeIntervalSince1970: 1000)
    controller.now = { now }
    send(controller, #"{"type":"username","token":"\#(token)","username":"me@x.io"}"#, origin: "https://accounts.github.com")
    send(controller, #"{"type":"submit","token":"\#(token)","username":"","password":"pw"}"#)
    XCTAssertEqual(controller.pendingSaves[tab]?.username, "me@x.io")

    controller.dismissSave(tabID: tab)
    now = now.addingTimeInterval(601)
    send(controller, #"{"type":"submit","token":"\#(token)","username":"","password":"pw2"}"#)
    XCTAssertNil(controller.pendingSaves[tab], "stale usernames aren't used")

    let separateSites = makeController([])
    send(separateSites, #"{"type":"username","token":"\#(token)","username":"fixture-user"}"#, origin: "https://first.wordpress.com")
    send(separateSites, #"{"type":"submit","token":"\#(token)","username":"","password":"fixture-password"}"#,
         origin: "https://second.wordpress.com")
    XCTAssertNil(separateSites.pendingSaves[tab], "a two-step username belongs only to its password site")
  }

  func testBlurHidesUnlessThePointerIsOnTheList() async throws {
    let controller = makeController()
    focus(controller)
    send(controller, #"{"type":"blur","token":"\#(token)"}"#)
    controller.cancelHide(tab)
    try await Task.sleep(for: .milliseconds(40))
    XCTAssertEqual(controller.suggestions[tab]?.visible, true)
    send(controller, #"{"type":"blur","token":"\#(token)"}"#)
    try await Task.sleep(for: .milliseconds(40))
    XCTAssertEqual(controller.suggestions[tab]?.visible, false)
  }
}

/// Lists one login (counting `reads`), or throws while `failing` (a locked keychain); `saves` false is a signed-out store.
private final class FlakyPasswordStore: PasswordStore, @unchecked Sendable {
  var failing = false
  var saves = true
  var canSave: Bool { saves }
  private(set) var reads = 0
  func credentials() throws -> [SavedCredential] {
    reads += 1
    if failing { throw PasswordStoreError.keychain(-25308) }
    return [SavedCredential(host: "github.com", username: "octo")]
  }
  func password(host: String, username: String) throws -> String? {
    if failing { throw PasswordStoreError.keychain(-25308) }
    return nil
  }
  func save(host: String, username: String, password: String, label: String) throws {}
  func delete(host: String, username: String) throws {}
}
