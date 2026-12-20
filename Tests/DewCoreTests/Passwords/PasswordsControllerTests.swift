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

  /// A store that answers by site (Apple Passwords): not connected yet (it pairs once each launch), only the person's
  /// click asks to connect it, and a Cancel loads nothing; the list opens once the site's logins come, on the field still
  /// focused, and a fill asks for the password first.
  func testAStoreThatAnswersBySiteLoadsAsTheFieldShows() async throws {
    let store = BySiteStore(["github.com": [("octo", "hunter2")]])
    store.needsConnecting = true
    let controller = PasswordsController(store: store, importedPasswords: false)
    controller.runScript = { [unowned self] _, script in scripts.append(script) }
    controller.mainFrameURL = { [unowned self] _ in pageURL }
    var asks = 0, connects = false
    controller.onConnectNeeded = { _ in
      asks += 1
      store.needsConnecting = !connects
      return connects
    }
    focus(controller)
    await controller.siteLoads["github.com"]?.value
    XCTAssertEqual(asks, 0, "a field the page focused by itself asks nothing")
    var personInput: Date?
    controller.lastPersonFocusInput = { _ in personInput }
    personInput = Date()
    focus(controller)
    await controller.siteLoads["github.com"]?.value
    XCTAssertEqual(asks, 1, "the person's click asks to connect")
    XCTAssertEqual(store.loads, ["github.com"], "canceled: only the page's own focus reached the store")
    // Connected: the dialog closing gives the field its focus back (a newer focus, with nothing to list yet) before the
    // logins come; the list opens on that field once they do.
    connects = true
    personInput = Date()
    func focusMessage(_ seq: Int) -> String {
      #"{"type":"focus","token":"\#(token)","field":"password","rect":{"x":100,"y":200,"width":240,"height":30},"dpr":2,"empty":true,"typed":"","seq":\#(seq)}"#
    }
    controller.onConnectNeeded = { [unowned self] _ in
      asks += 1
      store.needsConnecting = false
      send(controller, focusMessage(6))
      return true
    }
    send(controller, focusMessage(5))
    XCTAssertNotEqual(controller.suggestions[tab]?.visible, true, "nothing loaded yet")
    await controller.siteLoads["github.com"]?.value
    XCTAssertEqual(asks, 2)
    XCTAssertEqual(controller.suggestions[tab]?.credentials.map(\.username), ["octo"], "opened on the field once they came")
    XCTAssertEqual(controller.suggestions[tab]?.showsImportRow, true, "Dew Keychain's import, as without it")
    XCTAssertEqual(store.loads, ["github.com", "github.com"])
    focus(controller)
    await controller.siteLoads["github.com"]?.value
    XCTAssertEqual(asks, 2, "connected: not asked again")
    XCTAssertEqual(store.loads, ["github.com", "github.com", "github.com"], "asked again, nothing changed, nothing redone")

    let octo = SavedCredential(host: "github.com", username: "octo")
    try await controller.fillAndConfirm(tabID: tab, credential: octo)
    XCTAssertEqual(store.readied, [octo.id])
    XCTAssertTrue(scripts.last!.contains("hunter2"))

    // A sign-in is checked against the copy the fill left, and no password is asked for (that would ask for Touch ID):
    // the same one asks nothing, a new one asks Replace.
    send(controller, #"{"type":"submit","token":"\#(token)","username":"octo","password":"hunter2"}"#)
    XCTAssertNil(controller.pendingSaves[tab], "already saved")
    send(controller, #"{"type":"submit","token":"\#(token)","username":"octo","password":"hunter3"}"#)
    XCTAssertEqual(controller.pendingSaves[tab]?.isUpdate, true)
    XCTAssertEqual(store.readied, [octo.id], "nothing readied for the check")
    try controller.confirmSave(tabID: tab, username: "octo", password: "hunter3")
    XCTAssertEqual(store.promptSaved, ["github.com octo hunter3"], "Dew's prompt saves to Dew Keychain")
    XCTAssertNil(controller.pendingSaves[tab])

    // Saving through the source's own panel (Apple Passwords connected): no prompt of Dew's. Its Not Now holds for the
    // tab, as Dew's "Not now" does; when the source can't take the login, Dew's own prompt asks after all.
    var prompts: [String] = [], saved = 0
    controller.onPendingSave = { _, pending in prompts.append(pending.username) }
    controller.onSavedThroughPanel = { saved += 1 }
    store.savesThroughPanel = true
    store.panel = .notSaved
    send(controller, #"{"type":"submit","token":"\#(token)","username":"octo","password":"hunter4"}"#)
    XCTAssertNil(controller.pendingSaves[tab], "no prompt of Dew's")
    await controller.lastPanelSave?.value
    send(controller, #"{"type":"submit","token":"\#(token)","username":"octo","password":"hunter4"}"#)
    await controller.lastPanelSave?.value
    XCTAssertEqual(store.panelSaved, ["github.com octo hunter4"], "Not Now: not sent again from this tab")
    store.panel = .saved
    send(controller, #"{"type":"submit","token":"\#(token)","username":"amy","password":"amy-1"}"#)
    await controller.lastPanelSave?.value
    XCTAssertEqual(saved, 1)
    store.panel = nil
    send(controller, #"{"type":"submit","token":"\#(token)","username":"lin","password":"lin-1"}"#)
    await controller.lastPanelSave?.value
    XCTAssertEqual(prompts, ["lin"], "only where the source couldn't take it")
    XCTAssertEqual(controller.pendingSaves[tab]?.username, "lin")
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

  /// Touch ID in the list: a touch picks only the row its wait was armed for, while that row is still the highlighted one
  /// of the same list on the same field, and only once; never in the list's first half second, and never a row a touch
  /// doesn't pick (Apple Passwords' passkey, More Passwords). Its proof fills once.
  func testATouchPicksOnlyTheArmedRowStillHighlighted() throws {
    let controller = makeController([(SavedCredential(host: "github.com", username: "octo"), "hunter2"),
                                     (SavedCredential(host: "github.com", username: "amy"), "pw")])
    var clock = Date(timeIntervalSince1970: 1_000)
    controller.now = { clock }
    // Every list here opened on the person's own click (`byPerson`; `testATouchPicksOnlyFromAFieldThePersonFocused`).
    controller.lastPersonFocusInput = { _ in clock }
    var touched: [PasswordsController.RowAction] = []
    var proofs: [TouchProof] = []
    controller.onTouchedRowAction = { _, action, proof in touched.append(action); proofs.append(proof) }
    let dew = PasswordsController.PasskeyOffer(credentialID: Data([1]), rpID: "github.com", userName: "octocat")
    let icloud = PasswordsController.PasskeyOffer(credentialID: Data([2]), rpID: "github.com", userName: "octo", inDew: false)
    // The list shown anew (the page's passkey request again, as a pick ends it), past its first half second.
    func reopen() {
      controller.setPasskeyRequest(tabID: tab, passkeys: [dew, icloud], otherDevice: false)
      focus(controller)
      clock += 0.5
    }
    controller.setPasskeyRequest(tabID: tab, passkeys: [dew, icloud], otherDevice: false)
    focus(controller)
    // Rows: Dew's passkey, Apple Passwords' passkey, the two logins in the list's order, More Passwords.
    let logins = try XCTUnwrap(controller.suggestions[tab]?.credentials)
    XCTAssertEqual(logins.count, 2)
    XCTAssertEqual(controller.touchRow(tabID: tab), .passkey(Data([1])))
    XCTAssertNil(controller.armTouch(tabID: tab), "not in the list's first half second")
    clock += 0.5
    let passkey = try XCTUnwrap(controller.armTouch(tabID: tab))
    XCTAssertTrue(controller.touched(passkey))
    XCTAssertEqual(touched, [.usePasskey(dew)], "Dew's passkey, with the touch's proof")
    XCTAssertFalse(controller.touched(passkey), "one pick per arm")

    let rows: [(index: Int, row: ListTouchRow?)] = [(1, nil), (2, .login(logins[0].id)), (3, .login(logins[1].id)), (4, nil)]
    reopen()
    for (index, row) in rows {
      controller.highlight(tabID: tab, index: index)
      XCTAssertEqual(controller.touchRow(tabID: tab), row, "row \(index)")
      XCTAssertEqual(controller.armTouch(tabID: tab) == nil, row == nil, "row \(index) arms only where a touch picks it")
    }
    // The logins' source asks for itself (Apple's helper with Touch ID): no touch on a login, so a fill asks once; Dew's
    // passkey keeps its touch.
    controller.sourceAsksToFill = { _ in true }
    reopen()
    for (index, row) in [(0, ListTouchRow.passkey(Data([1]))), (2, nil), (3, nil)] as [(Int, ListTouchRow?)] {
      controller.highlight(tabID: tab, index: index)
      XCTAssertEqual(controller.touchRow(tabID: tab), row, "row \(index) while the source asks")
    }
    controller.sourceAsksToFill = { _ in false }

    // Armed on the first login, then the highlight moved to the second: the touch for the first picks nothing.
    controller.highlight(tabID: tab, index: 2)
    let first = try XCTUnwrap(controller.armTouch(tabID: tab))
    controller.highlight(tabID: tab, index: 3)
    XCTAssertFalse(controller.touched(first), "a row no longer highlighted")
    // Back on the first: still nothing, the arm was spent; a new arm, then a newer one: only the newest picks.
    controller.highlight(tabID: tab, index: 2)
    XCTAssertFalse(controller.touched(first), "a spent arm")
    let older = try XCTUnwrap(controller.armTouch(tabID: tab))
    let newer = try XCTUnwrap(controller.armTouch(tabID: tab))
    XCTAssertFalse(controller.touched(older), "an arm since replaced")
    controller.disarmTouch(tabID: tab)
    XCTAssertFalse(controller.touched(newer), "disarmed")
    // The list hid, or the person moved to another field: nothing.
    let hidden = try XCTUnwrap(controller.armTouch(tabID: tab))
    controller.hide(tabID: tab)
    XCTAssertFalse(controller.touched(hidden), "list hidden")
    reopen()
    let elsewhere = try XCTUnwrap(controller.armTouch(tabID: tab))
    focus(controller, token: "tok9876543210")
    XCTAssertFalse(controller.touched(elsewhere), "another field")
    // Another page: nothing.
    reopen()
    let navigated = try XCTUnwrap(controller.armTouch(tabID: tab))
    controller.tabDidNavigate(tab)
    XCTAssertFalse(controller.touched(navigated), "another page")
    XCTAssertEqual(touched.count, 1, "none of those filled")
    XCTAssertTrue(actions.isEmpty, "nor asked")

    // The highlighted login, armed and touched: its fill, and the proof holds for one fill only.
    reopen()
    controller.highlight(tabID: tab, index: 3)
    let second = try XCTUnwrap(controller.armTouch(tabID: tab))
    XCTAssertTrue(controller.touched(second))
    XCTAssertEqual(touched.last, .fill(logins[1]))
    XCTAssertEqual(controller.suggestions[tab]?.visible, false, "the list goes, as for a click")
    XCTAssertEqual(proofs.last.map { [$0.take(), $0.take()] }, [true, false])
  }

  /// A server's sign-in card's list (`HTTPAuthLoginList`): as a page field's list, a touch picks only the login its wait
  /// was armed for while that login is still highlighted, once per arm, and never in the list's first half second.
  func testASignInCardsTouchPicksOnlyTheArmedLoginStillHighlighted() throws {
    let octo = SavedCredential(host: "localhost", username: "octo"), amy = SavedCredential(host: "localhost", username: "amy")
    XCTAssertNil(HTTPAuthLoginList(logins: [octo]).armTouch(tabID: tab), "not in the list's first half second")
    let list = HTTPAuthLoginList(logins: [octo, amy], shownAt: Date(timeIntervalSinceNow: -1))
    var filled: [String] = []
    list.onTouch = { login, proof in if proof.take() { filled.append(login.username) } }
    let first = try XCTUnwrap(list.armTouch(tabID: tab))
    list.selected = 1
    XCTAssertFalse(list.touched(first), "a login no longer highlighted")
    list.selected = 0
    XCTAssertFalse(list.touched(first), "a spent arm")
    let older = try XCTUnwrap(list.armTouch(tabID: tab))
    let newer = try XCTUnwrap(list.armTouch(tabID: tab))
    XCTAssertFalse(list.touched(older), "an arm since replaced")
    list.disarmTouch(tabID: tab)
    XCTAssertFalse(list.touched(newer), "disarmed")
    XCTAssertTrue(filled.isEmpty, "none of those filled")
    list.selected = 1
    let second = try XCTUnwrap(list.armTouch(tabID: tab))
    XCTAssertTrue(list.touched(second))
    XCTAssertFalse(list.touched(second), "one pick per arm")
    XCTAssertEqual(filled, ["amy"], "the highlighted login, with the touch's proof")
  }

  /// A touch picks only from a list on a field the person focused themselves (their click or Tab just before), or that
  /// field again with no click or Tab of theirs since (the window back in front): never from one a page's or an agent's
  /// focus opened, even in the same frame as the person's field, and the person's own focus counts from then on.
  func testATouchPicksOnlyFromAFieldThePersonFocused() throws {
    let controller = makeController()
    var clock = Date(timeIntervalSince1970: 1_000)
    var lastInput: Date?
    controller.now = { clock }
    controller.lastPersonFocusInput = { _ in lastInput }
    func focus(_ field: String, id: Int) {
      send(controller, #"{"type":"focus","token":"\#(token)","field":"\#(field)","rect":{"x":100,"y":200,"width":240,"height":30},"dpr":2,"empty":true,"typed":"","fieldId":\#(id)}"#)
      clock += 0.5
    }
    func byPerson() -> Bool? { controller.suggestions[tab]?.byPerson }

    lastInput = clock
    focus("password", id: 1)
    XCTAssertEqual(byPerson(), true, "the person's click")
    XCTAssertNotNil(controller.touchRow(tabID: tab))
    clock += 2
    focus("username", id: 2)
    XCTAssertEqual(byPerson(), false, "same frame, another field, moved by the page")
    XCTAssertNil(controller.touchRow(tabID: tab), "no touch for it")
    focus("password", id: 1)
    XCTAssertEqual(byPerson(), true, "the person's field again, no click since (the window back)")
    // The same, under one of the page's cards (Dew's fill card): no list until it's answered.
    var underCard = true
    controller.opensLists = { _ in !underCard }
    controller.hide(tabID: tab)
    focus("password", id: 1)
    XCTAssertNotEqual(controller.suggestions[tab]?.visible, true, "no list under the page's card")
    XCTAssertNil(controller.touchRow(tabID: tab), "and no touch")
    underCard = false
    focus("password", id: 1)
    XCTAssertEqual(controller.suggestions[tab]?.visible, true, "the card answered: the field's focus opens it again")
    // The same field kind and id in another frame (a sub-frame of the page): not the person's field.
    clock += 2
    send(controller, #"{"type":"focus","token":"\#(token)","field":"password","rect":{"x":100,"y":200,"width":240,"height":30},"dpr":2,"empty":true,"typed":"","fieldId":1}"#,
         origin: "https://login.github.com", main: false)
    XCTAssertNotEqual(controller.suggestions[tab]?.frameOrigin, "https://github.com", "the sub-frame's list")
    XCTAssertEqual(byPerson(), false, "another frame, same kind and id")
    focus("password", id: 1)
    XCTAssertEqual(byPerson(), true, "the person's own frame and field again")
    lastInput = clock
    clock += 2
    focus("password", id: 1)
    XCTAssertEqual(byPerson(), false, "a click elsewhere since, then the page focused it")

    // A field the page focused (autofocus), then the person's click on another: theirs from then on.
    controller.tabDidNavigate(tab)
    lastInput = nil
    focus("username", id: 3)
    XCTAssertEqual(byPerson(), false, "autofocus")
    lastInput = clock
    focus("password", id: 4)
    XCTAssertEqual(byPerson(), true, "the person's click on the password field")
  }

  /// A page's passkey autofill request (patch 0067): its passkeys first, then "Use a phone or security key", then the
  /// logins; rows keep their actions; picking one ends the request; the next page has none.
  func testPasskeyRowsComeFirst() throws {
    let controller = makeController()
    let octo = PasswordsController.PasskeyOffer(credentialID: Data([1]), rpID: "github.com", userName: "octocat")
    // The request arrives with a list already up: the passkeys show in it.
    focus(controller)
    controller.setPasskeyRequest(tabID: tab, passkeys: [octo], otherDevice: true)
    var suggestion = try XCTUnwrap(controller.suggestions[tab])
    XCTAssertEqual(suggestion.passkeys, [octo])
    XCTAssertEqual(suggestion.firstCredentialRow, 2)
    XCTAssertEqual(suggestion.rowCount, 4, "passkey + another device + login + More Passwords…")
    controller.selectRow(tabID: tab, index: 2)
    XCTAssertEqual(actions.last, .fill(SavedCredential(host: "github.com", username: "octo")))
    controller.setPasskeyRequest(tabID: tab, passkeys: [octo], otherDevice: true)
    focus(controller)
    controller.selectRow(tabID: tab, index: 3)
    XCTAssertEqual(actions.last, .moreCredentials(host: "github.com", typedUsername: ""))
    focus(controller)
    controller.selectRow(tabID: tab, index: 1)
    XCTAssertEqual(actions.last, .passkeyFromAnotherDevice)
    XCTAssertNil(controller.passkeyRequests[tab], "the request went to the passkey card")

    // A site with no login saved: the list shows for its passkeys alone, and a pick is the passkey.
    let empty = makeController([])
    empty.setPasskeyRequest(tabID: tab, passkeys: [octo], otherDevice: false)
    focus(empty)
    suggestion = try XCTUnwrap(empty.suggestions[tab])
    XCTAssertEqual(suggestion.rowCount, 2, "passkey + More Passwords…")
    empty.selectRow(tabID: tab, index: 0)
    XCTAssertEqual(actions.last, .usePasskey(octo))
    XCTAssertNil(empty.passkeyRequests[tab])
    focus(empty)
    XCTAssertEqual(empty.suggestions[tab]?.visible, false, "used: nothing left to suggest")

    // Aborted by the page: the rows go, and the list with them, passwords imported or not (it never stays with only More
    // Passwords and the import row); a new page starts with none.
    for imported in [false, true] {
      let aborted = makeController([], imported: imported)
      aborted.setPasskeyRequest(tabID: tab, passkeys: [octo], otherDevice: false)
      focus(aborted)
      XCTAssertEqual(aborted.suggestions[tab]?.visible, true, "imported \(imported): open for the passkey")
      aborted.endPasskeyRequest(tabID: tab)
      XCTAssertEqual(aborted.suggestions[tab]?.visible, false, "imported \(imported)")
      aborted.setPasskeyRequest(tabID: tab, passkeys: [octo], otherDevice: false)
      aborted.tabDidNavigate(tab)
      XCTAssertNil(aborted.passkeyRequests[tab])
    }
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
    controller.evaluate = { _, script in
      evaluated.append(script)
      if script == PasswordsPageScript.agentStreamScript { return #""stream01234567""# }
      return answer
    }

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

    // No form reported yet (an email first): bound to the top frame's live stream token; a first step comes back as one.
    answer = #"{"user":true,"pass":false,"submitted":true}"#
    let first = await controller.agentFill(tabID: tab, credential: octo)
    XCTAssertEqual(first.outcome, .filled(password: false, submitted: true))
    XCTAssertTrue(try XCTUnwrap(evaluated.last).contains(#""token":"""#))
    XCTAssertTrue(evaluated.last!.contains(#""streamToken":"stream01234567""#))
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
    local.evaluate = { _, script in
      script == PasswordsPageScript.agentStreamScript ? #""stream01234567""# : #"{"user":true,"pass":true,"submitted":false}"#
    }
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
    controller.evaluate = { _, script in
      evaluated.append(script)
      if script == PasswordsPageScript.agentStreamScript { return #""stream01234567""# }
      return answer
    }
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

    controller.evaluate = { _, script in
      script == PasswordsPageScript.agentStreamScript ? #""stream01234567""# : #"{"user":true,"pass":true,"submitted":true}"#
    }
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

  /// A server's own sign-in (HTTP Basic): "Save password?" once the server lets the page load, on the challenge's host
  /// (a local server's port and scheme aside, as the store keeps neither), never for an answer it turned down, a page
  /// that went elsewhere or came too late, a proxy, or while another password manager is the default.
  func testServerSignInIsOfferedForSavingOnceTheServerTakesIt() throws {
    let controller = makeController()
    var clock = Date(timeIntervalSinceReferenceDate: 0)
    controller.now = { clock }
    var prompts: [PasswordsController.PendingSave] = []
    controller.onPendingSave = { _, pending in prompts.append(pending) }
    let server = URL(string: "http://localhost:8080")!
    let page = URL(string: "http://localhost:8080/")!

    // Turned down (the server asks the same origin and realm again): forgotten, nothing offered when the page loads.
    controller.httpAuthAnswered(tabID: tab, origin: server, realm: "Admin", isProxy: false, username: "dev", password: "wrong")
    _ = controller.httpAuthChallenged(tabID: tab, origin: server, realm: "Admin")
    controller.httpAuthPageLoaded(tabID: tab, url: page)
    XCTAssertTrue(prompts.isEmpty, "a turned-down answer is never offered")
    // Then taken; another server's question in between isn't this one's no.
    controller.httpAuthAnswered(tabID: tab, origin: server, realm: "Admin", isProxy: false, username: "dev", password: "right")
    _ = controller.httpAuthChallenged(tabID: tab, origin: URL(string: "http://localhost:8081")!, realm: "Admin")
    XCTAssertTrue(prompts.isEmpty, "nothing before the page loads")
    controller.httpAuthPageLoaded(tabID: tab, url: page)
    XCTAssertEqual(prompts, [.init(host: "localhost", username: "dev", password: "right", isUpdate: false, overPlainHTTP: true)])
    controller.httpAuthPageLoaded(tabID: tab, url: page)
    XCTAssertEqual(prompts.count, 1, "once")
    try controller.confirmSave(tabID: tab, username: "dev", password: "right")
    XCTAssertEqual(try controller.store.password(host: "localhost", username: "dev"), "right")
    XCTAssertEqual(try controller.store.credentials().first { $0.host == "localhost" }?.overPlainHTTP, true, "saved over plain http")

    // Saved already: nothing; a changed password: the update.
    controller.httpAuthAnswered(tabID: tab, origin: server, realm: "Admin", isProxy: false, username: "dev", password: "right")
    controller.httpAuthPageLoaded(tabID: tab, url: page)
    XCTAssertEqual(prompts.count, 1, "already saved")
    controller.httpAuthAnswered(tabID: tab, origin: URL(string: "https://localhost")!, realm: "Admin", isProxy: false,
                                username: "dev", password: "newer")
    controller.httpAuthPageLoaded(tabID: tab, url: URL(string: "https://localhost/admin")!)
    XCTAssertEqual(prompts.last, .init(host: "localhost", username: "dev", password: "newer", isUpdate: true))
    controller.dismissSave(tabID: tab)

    func offered(_ answer: () -> Void, loads url: URL = page) -> Bool {
      let before = prompts.count
      answer()
      controller.httpAuthPageLoaded(tabID: tab, url: url)
      return prompts.count > before
    }
    XCTAssertFalse(offered({ controller.httpAuthAnswered(tabID: tab, origin: server, realm: "Admin", isProxy: false,
                                                         username: "dev", password: "newer") }), "declined in this page")
    XCTAssertFalse(offered({ controller.httpAuthAnswered(tabID: tab, origin: server, realm: "Admin", isProxy: false,
                                                         username: "amy", password: "pw") }, loads: URL(string: "http://example.com/")!),
                   "the page went to another host")
    XCTAssertFalse(offered({
      controller.httpAuthAnswered(tabID: tab, origin: server, realm: "Admin", isProxy: false, username: "amy", password: "pw")
      clock += PasswordsController.httpAuthSaveWindow + 1
    }), "the page came too late to be the server's answer")
    XCTAssertFalse(offered({ controller.httpAuthAnswered(tabID: tab, origin: server, realm: "Proxy", isProxy: true,
                                                         username: "amy", password: "pw") }), "a proxy's sign-in")
    XCTAssertFalse(offered({ controller.httpAuthAnswered(tabID: tab, origin: URL(string: "ftp://localhost")!, realm: "Admin",
                                                         isProxy: false, username: "amy", password: "pw") }), "not a web page")
    controller.isActive = false
    XCTAssertFalse(offered({ controller.httpAuthAnswered(tabID: tab, origin: server, realm: "Admin", isProxy: false,
                                                         username: "amy", password: "pw") }), "another password manager")
    controller.isActive = true
    XCTAssertTrue(offered({ controller.httpAuthAnswered(tabID: tab, origin: server, realm: "Admin", isProxy: false,
                                                        username: "amy", password: "pw") }))
    controller.httpAuthAnswered(tabID: tab, origin: server, realm: "Admin", isProxy: false, username: "bo", password: "pw")
    controller.tabDidClose(tab)
    controller.httpAuthPageLoaded(tabID: tab, url: page)
    XCTAssertNotEqual(prompts.last?.username, "bo", "a closed page's answer goes with it")
  }

  /// A server's sign-in is saved by its own host's logins, as its card fills: another host of the site's login is neither
  /// updated with it (that host's form would get this server's password) nor counts as saving it (its card would never
  /// fill).
  func testServerSignInIsSavedForItsOwnHostNotItsSite() {
    let controller = makeController([(SavedCredential(host: "example.com", username: "bob"), "site-pass"),
                                     (SavedCredential(host: "admin.example.com", username: "Ann"), "ann-pass")])
    var prompts: [PasswordsController.PendingSave] = []
    controller.onPendingSave = { _, pending in prompts.append(pending) }
    let admin = URL(string: "https://admin.example.com")!
    func signIn(_ username: String, _ password: String, on origin: URL = admin) {
      controller.httpAuthAnswered(tabID: tab, origin: origin, realm: "Admin", isProxy: false, username: username, password: password)
      controller.httpAuthPageLoaded(tabID: tab, url: origin.appendingPathComponent("home"))
    }
    signIn("bob", "admin-pass")
    XCTAssertEqual(prompts.last, .init(host: "admin.example.com", username: "bob", password: "admin-pass", isUpdate: false),
                   "a new login for the server, not an update of the site's form login")
    controller.dismissSave(tabID: tab)
    signIn("carol", "site-pass", on: URL(string: "https://intranet.example.com")!)
    XCTAssertEqual(prompts.last, .init(host: "intranet.example.com", username: "carol", password: "site-pass", isUpdate: false))
    signIn("bob", "site-pass", on: URL(string: "https://wiki.example.com")!)
    XCTAssertEqual(prompts.last, .init(host: "wiki.example.com", username: "bob", password: "site-pass", isUpdate: false),
                   "the same password saved on another host of the site still asks: this server's card fills only its own")
    let asked = prompts.count
    signIn("ann", "ann-pass")
    XCTAssertEqual(prompts.count, asked, "saved for this host already (the username's case aside)")
    signIn("Ann", "new-pass")
    XCTAssertEqual(prompts.last, .init(host: "admin.example.com", username: "Ann", password: "new-pass", isUpdate: true))
  }

  /// A fill the server turned down isn't filled again in the page, also after the person's own wrong answer, until the
  /// page's next document.
  func testServerSignInRefusedFillIsntRepeatedUntilThePageLoads() {
    let controller = makeController()
    let server = URL(string: "http://localhost:8080")!
    XCTAssertTrue(controller.httpAuthChallenged(tabID: tab, origin: server, realm: "Admin"), "a first question fills")
    controller.httpAuthAnswered(tabID: tab, origin: server, realm: "Admin", isProxy: false, username: "dev", password: "old", filled: true)
    XCTAssertFalse(controller.httpAuthChallenged(tabID: tab, origin: server, realm: "Admin"), "the fill was turned down")
    XCTAssertTrue(controller.httpAuthChallenged(tabID: tab, origin: server, realm: "Other"), "another realm's card")
    controller.httpAuthAnswered(tabID: tab, origin: server, realm: "Admin", isProxy: false, username: "dev", password: "typo")
    XCTAssertFalse(controller.httpAuthChallenged(tabID: tab, origin: server, realm: "Admin"), "still, after a typed answer turned down")
    controller.httpAuthPageLoaded(tabID: tab, url: URL(string: "http://localhost:8080/")!)
    XCTAssertTrue(controller.httpAuthChallenged(tabID: tab, origin: server, realm: "Admin"), "the page's next document fills again")
  }

  /// The logins a server's sign-in card fills with: the challenge host's own (any port), never its site's other hosts.
  func testServerSignInFillsWithTheHostsOwnLogins() {
    let controller = makeController([(SavedCredential(host: "localhost", username: "dev"), "pw"),
                                     (SavedCredential(host: "github.com", username: "octo"), "hunter2"),
                                     (SavedCredential(host: "api.github.com", username: "bot"), "token")])
    XCTAssertEqual(controller.httpAuthCredentials(origin: URL(string: "http://localhost:8080"), isProxy: false).map(\.username), ["dev"])
    XCTAssertEqual(controller.httpAuthCredentials(origin: URL(string: "https://api.github.com"), isProxy: false).map(\.username), ["bot"])
    XCTAssertEqual(controller.httpAuthCredentials(origin: URL(string: "https://gist.github.com"), isProxy: false), [])
    XCTAssertEqual(controller.httpAuthCredentials(origin: URL(string: "http://localhost:8080"), isProxy: true), [], "a proxy's")
    controller.isActive = false
    XCTAssertEqual(controller.httpAuthCredentials(origin: URL(string: "http://localhost:8080"), isProxy: false), [],
                   "another password manager is the default")
  }

  /// On plain http (not loopback) a server's sign-in card fills only with a login last saved over plain http, from a
  /// card or a form page there; on https any of the host's logins fill; loopback fills as https does. A login saved over
  /// https, typed into the plain-http card, asks to be saved for it.
  func testServerSignInOnPlainHTTPFillsOnlyLoginsSavedOverPlainHTTP() throws {
    let controller = makeController([(SavedCredential(host: "router.lan", username: "admin"), "https-pass"),
                                     (SavedCredential(host: "nas.lan", username: "admin", overPlainHTTP: true), "http-pass"),
                                     (SavedCredential(host: "localhost", username: "dev"), "pw"),
                                     (SavedCredential(host: "127.0.0.1", username: "dev"), "pw")])
    func fills(_ origin: String) -> [String] {
      controller.httpAuthCredentials(origin: URL(string: origin), isProxy: false).map { "\($0.host) \($0.username)" }
    }
    XCTAssertEqual(fills("http://router.lan"), [], "saved over https: never sent to a plain-http card")
    XCTAssertEqual(fills("https://router.lan"), ["router.lan admin"], "https: any of the host's logins")
    XCTAssertEqual(fills("http://nas.lan:8080"), ["nas.lan admin"], "saved over plain http: fills plain http on its host")
    XCTAssertEqual(fills("https://nas.lan"), ["nas.lan admin"])
    XCTAssertEqual(fills("http://localhost:8080"), ["localhost dev"], "loopback never leaves the Mac")
    XCTAssertEqual(fills("http://127.0.0.1:8080"), ["127.0.0.1 dev"])
    XCTAssertFalse(PasswordsController.httpAuthNeedsPlainHTTPLogin(URL(string: "http://[::1]:8080")!), "IPv6 loopback")
    XCTAssertTrue(PasswordsController.httpAuthNeedsPlainHTTPLogin(URL(string: "http://192.168.1.20:8080")!), "a LAN address")

    var prompts: [PasswordsController.PendingSave] = []
    controller.onPendingSave = { _, pending in prompts.append(pending) }
    let router = URL(string: "http://router.lan")!
    controller.httpAuthAnswered(tabID: tab, origin: router, realm: "Router", isProxy: false, username: "admin", password: "https-pass")
    controller.httpAuthPageLoaded(tabID: tab, url: URL(string: "http://router.lan/status")!)
    XCTAssertEqual(prompts.last, .init(host: "router.lan", username: "admin", password: "https-pass", isUpdate: false, overPlainHTTP: true),
                   "saved, but not for plain http: asks, and saving marks it")
    try controller.confirmSave(tabID: tab, username: "admin", password: "https-pass")
    XCTAssertEqual(fills("http://router.lan"), ["router.lan admin"])
    controller.httpAuthAnswered(tabID: tab, origin: URL(string: "https://router.lan")!, realm: "Router", isProxy: false,
                                username: "admin", password: "changed")
    controller.httpAuthPageLoaded(tabID: tab, url: URL(string: "https://router.lan/status")!)
    try controller.confirmSave(tabID: tab, username: "admin", password: "changed")
    XCTAssertEqual(fills("http://router.lan"), [], "the latest save decides: a password changed over https isn't sent to plain http")

    // A form page's save records its scheme too, and the router's form login then fills its plain-http card.
    send(controller, #"{"type":"submit","token":"\#(token)","username":"admin","password":"form-pass"}"#, origin: "http://router.lan")
    XCTAssertEqual(prompts.last?.overPlainHTTP, true)
    try controller.confirmSave(tabID: tab, username: "admin", password: "form-pass")
    XCTAssertEqual(fills("http://router.lan"), ["router.lan admin"])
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
    XCTAssertEqual(controller.credentials(forPageHost: "github.com"), [])
    XCTAssertEqual(store.reads, 1)
    clock += 1
    XCTAssertEqual(controller.credentials(forPageHost: "github.com").map(\.username), ["octo"],
                   "indexed lookup recovers once the retry delay passes")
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

  // not timing: the hide is at least 300 ms after the blur however slow the Mac; only the canceled hide comes sooner
  func testBlurHidesUnlessThePointerIsOnTheList() async throws {
    let controller = makeController()
    focus(controller)
    // A hide sends the page its list as not showing: awaited, and timed from the second blur.
    let clock = ContinuousClock()
    var hiddenAt: ContinuousClock.Instant?
    let hidden = expectation(description: "the second blur hides the list")
    let runScript = controller.runScript
    controller.runScript = { tabID, script in
      runScript(tabID, script)
      if script.contains(#""showing":false"#), hiddenAt == nil { hiddenAt = clock.now; hidden.fulfill() }
    }
    send(controller, #"{"type":"blur","token":"\#(token)"}"#)
    controller.cancelHide(tab)
    XCTAssertEqual(controller.suggestions[tab]?.visible, true)
    // The canceled hide was due 10 ms on; this one is due 300 ms on, so one sooner is the canceled one.
    controller.blurDelay = .milliseconds(300)
    let blurred = clock.now
    send(controller, #"{"type":"blur","token":"\#(token)"}"#)
    await fulfillment(of: [hidden], timeout: 5)
    XCTAssertEqual(controller.suggestions[tab]?.visible, false)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(hiddenAt) - blurred, .milliseconds(300), "the canceled hide never ran")
  }

  func testFillTargetRejectsReplacementFramePromotedDuringAuthentication() async throws {
    let octo = SavedCredential(host: "github.com", username: "octo")
    let controller = makeController([(octo, "hunter2")])
    let seed = try XCTUnwrap(OneTimeCodeSeed.parse("JBSWY3DPEHPK3PXP"))
    try controller.store.saveOneTimeCode(seed, host: "github.com", username: "octo")
    controller.storeDidChange()

    // Two same-site frames report login forms (B then A so A is selected); resetting A promotes B,
    // and the pre-Touch-ID target captured for A must be rejected.
    send(controller, #"{"type":"fields","token":"frameb000002","hasPassword":true,"fieldId":1}"#, origin: "https://auth.github.com", main: false)
    send(controller, #"{"type":"fields","token":"framea000001","hasPassword":true,"fieldId":2}"#, origin: "https://login.github.com", main: false)
    let target = try XCTUnwrap(controller.passwordFillTarget(tabID: tab))
    XCTAssertEqual(target.token, "framea000001")
    send(controller, #"{"type":"reset","token":"framea000001"}"#, origin: "https://login.github.com", main: false)
    XCTAssertEqual(controller.passwordFillTarget(tabID: tab)?.token, "frameb000002", "frame B is promoted after A resets")
    XCTAssertThrowsError(try controller.fill(tabID: tab, credential: octo, target: target)) {
      XCTAssertEqual($0 as? PasswordsController.FillError, .noLoginField, "promoted replacement frame must not receive fill")
    }

    // Focusing a code field in the SAME frame during Touch ID must block a password fill captured for that frame.
    send(controller, #"{"type":"focus","token":"frameb000002","field":"password","rect":{"x":0,"y":0,"width":100,"height":24},"dpr":2,"empty":true,"typed":""}"#,
         origin: "https://auth.github.com", main: false)
    let pwTarget = try XCTUnwrap(controller.passwordFillTarget(tabID: tab, code: false))
    XCTAssertEqual(pwTarget.token, "frameb000002")
    send(controller, #"{"type":"focus","token":"frameb000002","field":"code","rect":{"x":0,"y":0,"width":100,"height":24},"dpr":2,"empty":true,"typed":""}"#,
         origin: "https://auth.github.com", main: false)
    XCTAssertThrowsError(try controller.fill(tabID: tab, credential: octo, target: pwTarget)) {
      XCTAssertEqual($0 as? PasswordsController.FillError, .noLoginField, "password-to-code focus change in same frame must reject password fill")
    }

    // Focusing a code field with NO saved one-time codes (so suggestions stays hidden/stale as password) still
    // invalidates an in-flight password target, while picking a login from the title bar falls back to reportedForms.
    try controller.store.saveOneTimeCode(nil, host: "github.com", username: "octo")
    controller.storeDidChange()
    send(controller, #"{"type":"focus","token":"frameb000002","field":"password","rect":{"x":0,"y":0,"width":100,"height":24},"dpr":2,"empty":true,"typed":""}"#,
         origin: "https://auth.github.com", main: false)
    let noCodePwTarget = try XCTUnwrap(controller.passwordFillTarget(tabID: tab, code: false))
    XCTAssertTrue(noCodePwTarget.fromFocus)
    send(controller, #"{"type":"focus","token":"frameb000002","field":"code","rect":{"x":0,"y":0,"width":100,"height":24},"dpr":2,"empty":true,"typed":""}"#,
         origin: "https://auth.github.com", main: false)
    XCTAssertThrowsError(try controller.fill(tabID: tab, credential: octo, target: noCodePwTarget)) {
      XCTAssertEqual($0 as? PasswordsController.FillError, .noLoginField, "code focus with no saved codes must invalidate password target")
    }
    let modalFallbackTarget = try XCTUnwrap(controller.passwordFillTarget(tabID: tab, code: false), "title-bar pick falls back to reported login form while cursor is in code box")
    XCTAssertEqual(modalFallbackTarget.token, "frameb000002")
    XCTAssertFalse(modalFallbackTarget.fromFocus)

    // fillAndConfirm throws .noLoginField when the renderer refuses or fails to write, and succeeds on write confirmation.
    var frameReply: String? = #"{"user":false,"pass":false}"#
    controller.evaluateInFrame = { _, _ in frameReply }
    do {
      try await controller.fillAndConfirm(tabID: tab, credential: octo, target: modalFallbackTarget)
      XCTFail("unwritten login fill must throw .noLoginField")
    } catch let err as PasswordsController.FillError {
      XCTAssertEqual(err, .noLoginField)
    }
    frameReply = nil
    do {
      try await controller.fillAndConfirm(tabID: tab, credential: octo, target: modalFallbackTarget)
      XCTFail("vanished frame must throw .noLoginField")
    } catch let err as PasswordsController.FillError {
      XCTAssertEqual(err, .noLoginField)
    }
    frameReply = #"{"user":true,"pass":true}"#
    try await controller.fillAndConfirm(tabID: tab, credential: octo, target: modalFallbackTarget)
    controller.evaluateInFrame = nil
    try controller.store.saveOneTimeCode(seed, host: "github.com", username: "octo")
    controller.storeDidChange()

    // Same for code fills when a replacement code field takes focus during authentication.
    send(controller, #"{"type":"focus","token":"framea000001","field":"code","rect":{"x":0,"y":0,"width":100,"height":24},"dpr":2,"empty":true,"typed":""}"#,
         origin: "https://login.github.com", main: false)
    let codeTarget = try XCTUnwrap(controller.passwordFillTarget(tabID: tab, code: true))
    send(controller, #"{"type":"reset","token":"framea000001"}"#, origin: "https://login.github.com", main: false)
    send(controller, #"{"type":"focus","token":"frameb000002","field":"code","rect":{"x":0,"y":0,"width":100,"height":24},"dpr":2,"empty":true,"typed":""}"#,
         origin: "https://auth.github.com", main: false)
    XCTAssertThrowsError(try controller.fillCode(tabID: tab, credential: octo, target: codeTarget)) {
      XCTAssertEqual($0 as? PasswordsController.FillError, .noLoginField, "replacement code frame must not receive code")
    }

    // Dew Agent unreported-form fill rejects a stream-token rotation during its one-time-code wait.
    controller.tabDidNavigate(tab)
    var currentStream = "stream000001"
    var dispatchCount = 0
    controller.evaluate = { _, script in
      if script == PasswordsPageScript.agentStreamScript { return "\"\(currentStream)\"" }
      dispatchCount += 1
      return #"{"user":true,"pass":true,"submitted":true}"#
    }
    var late = Date(timeIntervalSince1970: 1_700_000_038)
    controller.now = { late }
    controller.sleep = { _ in
      currentStream = "stream000002"
      late = late.addingTimeInterval(2)
    }
    let aborted = await controller.agentFill(tabID: tab, credential: octo)
    XCTAssertEqual(aborted.outcome, .noLoginField)
    XCTAssertEqual(dispatchCount, 0, "changed stream token aborts before dispatching secrets")

    // Ending Dew Agent's watch during the second stream probe must abort before reading or dispatching the password.
    controller.tabDidNavigate(tab)
    controller.isActive = false
    controller.watchForAgent(tab)
    var probes = 0
    controller.evaluate = { _, script in
      if script == PasswordsPageScript.agentStreamScript {
        probes += 1
        if probes == 2 { controller.endAgentWatch(self.tab) }
        return "\"stream000003\""
      }
      dispatchCount += 1
      return #"{"user":true,"pass":true,"submitted":true}"#
    }
    late = Date(timeIntervalSince1970: 1_700_000_038)
    controller.sleep = { _ in late = late.addingTimeInterval(2) }
    let ended = await controller.agentFill(tabID: tab, credential: octo)
    XCTAssertEqual(ended.outcome, .unavailable, "watch ended during final stream probe must refuse fill")
    XCTAssertEqual(dispatchCount, 0)
  }

  func testResetFromNeverReportedTokenDoesNotRetireOverflowFrame() {
    let controller = makeController()
    // Main frame locks selectsTarget=false for subframes so reports past 512 spill directly into overflowFrameOrigins.
    send(controller, #"{"type":"fields","token":"tokmain00001","hasPassword":true}"#, origin: "https://github.com", main: true)
    for i in 0..<513 {
      let tok = String(format: "tok%08x", i)
      send(controller, #"{"type":"fields","token":"\#(tok)","hasPassword":true}"#, origin: "https://login.github.com", main: false)
    }
    send(controller, #"{"type":"reset","token":"tokmain00001"}"#, origin: "https://github.com", main: true)
    for i in 0..<511 {
      let tok = String(format: "tok%08x", i)
      send(controller, #"{"type":"reset","token":"\#(tok)"}"#, origin: "https://login.github.com", main: false)
    }
    XCTAssertTrue(controller.tabsWithLoginFields.contains(tab), "overflow frames keep the key lit")
    send(controller, #"{"type":"reset","token":"neverrep0001"}"#, origin: "https://login.github.com", main: false)
    send(controller, #"{"type":"reset","token":"neverrep0002"}"#, origin: "https://login.github.com", main: false)
    XCTAssertTrue(controller.tabsWithLoginFields.contains(tab), "never-reported token resets must not retire overflow frames")
    send(controller, #"{"type":"reset","token":"\#(String(format: "tok%08x", 511))"}"#, origin: "https://login.github.com", main: false)
    send(controller, #"{"type":"reset","token":"\#(String(format: "tok%08x", 512))"}"#, origin: "https://login.github.com", main: false)
    XCTAssertFalse(controller.tabsWithLoginFields.contains(tab), "retiring the actual overflow tokens clears the key")
  }

  func testResetRunsWhileInactiveAndEnforcesOffsetOwnership() {
    let controller = makeController()
    focus(controller, token: "subframe0001", origin: "https://login.github.com", main: false)
    send(controller, #"{"type":"offset","token":"subframe0001","x":40,"y":50}"#)
    XCTAssertEqual(controller.suggestions[tab]?.pageRect, CGRect(x: 140, y: 250, width: 240, height: 30))

    // A spoofed reset from the main frame or another origin must not clear the subframe's suggestion or offset.
    send(controller, #"{"type":"reset","token":"subframe0001"}"#, origin: "https://github.com", main: true)
    XCTAssertNotNil(controller.suggestions[tab])
    focus(controller, token: "subframe0001", origin: "https://login.github.com", main: false)
    XCTAssertEqual(controller.suggestions[tab]?.pageRect, CGRect(x: 140, y: 250, width: 240, height: 30))

    // Switching password managers does not drop frame retirements.
    controller.isActive = false
    send(controller, #"{"type":"reset","token":"subframe0001"}"#, origin: "https://login.github.com", main: false)
    XCTAssertNil(controller.suggestions[tab])
    XCTAssertFalse(controller.tabsWithLoginFields.contains(tab))
  }

  func testFieldIdTargetBindingStaleHideAndIPv6Origin() async throws {
    let controller = makeController()
    controller.blurDelay = .milliseconds(40)
    let octo = SavedCredential(host: "github.com", username: "octo")

    // Two login forms in one frame: moving focus from fieldId 1 to fieldId 2 during Touch ID invalidates the target.
    send(controller, #"{"type":"focus","token":"\#(token)","field":"username","fieldId":1,"rect":{"x":10,"y":20,"width":200,"height":30},"dpr":2,"empty":true,"typed":"","seq":1}"#)
    let form1Target = try XCTUnwrap(controller.passwordFillTarget(tabID: tab))
    XCTAssertEqual(form1Target.fieldId, 1)
    send(controller, #"{"type":"focus","token":"\#(token)","field":"username","fieldId":2,"rect":{"x":10,"y":80,"width":200,"height":30},"dpr":2,"empty":true,"typed":"","seq":2}"#)
    XCTAssertThrowsError(try controller.fill(tabID: tab, credential: octo, target: form1Target)) { err in
      XCTAssertEqual(err as? PasswordsController.FillError, .noLoginField)
    }

    // Stale hide (wrong token or older seq) must not cancel a pending blur-hide timer.
    let blurHidden = expectation(description: "blur timer hides suggestion")
    let prevRunScript = controller.runScript
    controller.runScript = { tabID, script in
      prevRunScript(tabID, script)
      if script.contains(#""showing":false"#) { blurHidden.fulfill() }
    }
    send(controller, #"{"type":"focus","token":"\#(token)","field":"password","fieldId":2,"rect":{"x":10,"y":80,"width":200,"height":30},"dpr":2,"empty":true,"typed":"","seq":3}"#)
    XCTAssertEqual(controller.suggestions[tab]?.visible, true)
    send(controller, #"{"type":"blur","token":"\#(token)","seq":4}"#)
    controller.hide(tabID: tab, token: "wrongtoken01", seq: 99)
    controller.hide(tabID: tab, token: token, seq: 2)
    await fulfillment(of: [blurHidden], timeout: 1)
    controller.runScript = prevRunScript
    XCTAssertEqual(controller.suggestions[tab]?.visible, false, "stale hide must not cancel pending blur hide")

    // Cross-frame focus with no credentials still dismisses the prior frame's picker.
    send(controller, #"{"type":"focus","token":"\#(token)","field":"password","fieldId":2,"rect":{"x":10,"y":80,"width":200,"height":30},"dpr":2,"empty":true,"typed":"","seq":5}"#)
    XCTAssertEqual(controller.suggestions[tab]?.visible, true)
    send(controller, #"{"type":"focus","token":"otherframe01","field":"code","fieldId":1,"rect":{"x":10,"y":80,"width":200,"height":30},"dpr":2,"empty":true,"typed":"","seq":1}"#,
         origin: "https://login.github.com", main: false)
    XCTAssertEqual(controller.suggestions[tab]?.visible, false, "no-credentials focus in another frame must dismiss prior picker")

    // IPv6 host preserves RFC 3986 brackets in originString.
    XCTAssertEqual(PasswordsController.originString(URL(string: "http://[::1]:8080/login")!), "http://[::1]:8080")
    XCTAssertEqual(PasswordsController.originString(URL(string: "https://[::1]:443/login")!), "https://[::1]")

    // Strict loopback parsing: reject public DNS names starting with "127." over plaintext HTTP.
    XCTAssertFalse(PasswordsController.isSecureForAgent(URL(string: "http://127.evil.com/login")))
    XCTAssertFalse(PasswordsController.isSecureForAgent(URL(string: "http://127.0.0.1.evil.com/login")))
    XCTAssertFalse(PasswordsController.isSecureForAgent(URL(string: "http://127.0.0.999/login")))
    XCTAssertTrue(PasswordsController.isSecureForAgent(URL(string: "http://127.0.0.1:8080/login")))
    XCTAssertTrue(PasswordsController.isSecureForAgent(URL(string: "http://localhost:3000/login")))
    XCTAssertTrue(PasswordsController.isSecureForAgent(URL(string: "http://[::1]:8080/login")))

    // Title-bar fill (`fromFocus: false`) rejects when focus moves to another form during Touch ID.
    let titleTab = UUID()
    let titleController = PasswordsController(store: InMemoryPasswordStore([(octo, "secret")]), isActive: true)
    titleController.mainFrameURL = { _ in URL(string: "https://github.com/login") }
    titleController.handle(name: PasswordsPageScript.messageName,
                           body: #"{"type":"fields","token":"titletok0001","hasPassword":true,"fieldId":1}"#,
                           origin: URL(string: "https://github.com/login"), isMainFrame: true, tabID: titleTab)
    let titleTarget = try XCTUnwrap(titleController.passwordFillTarget(tabID: titleTab))
    XCTAssertFalse(titleTarget.fromFocus)
    XCTAssertEqual(titleTarget.fieldId, 1)
    titleController.handle(name: PasswordsPageScript.messageName,
                           body: #"{"type":"focus","token":"titletok0001","field":"password","fieldId":2,"rect":{"x":10,"y":20,"width":200,"height":30},"dpr":2,"empty":true,"typed":"","seq":1}"#,
                           origin: URL(string: "https://github.com/login"), isMainFrame: true, tabID: titleTab)
    XCTAssertThrowsError(try titleController.fill(tabID: titleTab, credential: octo, target: titleTarget)) { err in
      XCTAssertEqual(err as? PasswordsController.FillError, .noLoginField)
    }

    // Detached blur retires stale focus so a fresh title-bar pick targets the replacement form while in-flight Touch ID still rejects.
    let inFlightFocus = try XCTUnwrap(titleController.passwordFillTarget(tabID: titleTab))
    XCTAssertTrue(inFlightFocus.fromFocus)
    XCTAssertEqual(inFlightFocus.fieldId, 2)
    titleController.handle(name: PasswordsPageScript.messageName,
                           body: #"{"type":"blur","token":"titletok0001","seq":2,"detached":true}"#,
                           origin: URL(string: "https://github.com/login"), isMainFrame: true, tabID: titleTab)
    titleController.handle(name: PasswordsPageScript.messageName,
                           body: #"{"type":"fields","token":"titletok0001","hasPassword":true,"fieldId":3}"#,
                           origin: URL(string: "https://github.com/login"), isMainFrame: true, tabID: titleTab)
    XCTAssertThrowsError(try titleController.fill(tabID: titleTab, credential: octo, target: inFlightFocus)) { err in
      XCTAssertEqual(err as? PasswordsController.FillError, .noLoginField)
    }
    let freshAfterRedraw = try XCTUnwrap(titleController.passwordFillTarget(tabID: titleTab))
    XCTAssertFalse(freshAfterRedraw.fromFocus)
    XCTAssertEqual(freshAfterRedraw.fieldId, 3)

    // Reattaching and refocusing an input with the same fieldId after detached blur must NOT revive inFlightFocus.
    titleController.handle(name: PasswordsPageScript.messageName,
                           body: #"{"type":"focus","token":"titletok0001","field":"password","fieldId":2,"rect":{"x":10,"y":20,"width":200,"height":30},"dpr":2,"empty":true,"typed":"","seq":3}"#,
                           origin: URL(string: "https://github.com/login"), isMainFrame: true, tabID: titleTab)
    XCTAssertThrowsError(try titleController.fill(tabID: titleTab, credential: octo, target: inFlightFocus)) { err in
      XCTAssertEqual(err as? PasswordsController.FillError, .noLoginField)
    }

    // Turning Dew off invalidates any pending manual fill target (even if re-enabled before fill).
    let activeTarget = try XCTUnwrap(titleController.passwordFillTarget(tabID: titleTab))
    titleController.isActive = false
    XCTAssertThrowsError(try titleController.fill(tabID: titleTab, credential: octo, target: activeTarget)) { err in
      XCTAssertEqual(err as? PasswordsController.FillError, .noLoginField)
    }
    titleController.isActive = true
    XCTAssertThrowsError(try titleController.fill(tabID: titleTab, credential: octo, target: activeTarget)) { err in
      XCTAssertEqual(err as? PasswordsController.FillError, .noLoginField)
    }

    // Partial split-code write marks codeReachedPage = true and consumes Dew Agent's codeOnly allowance.
    let partialStandalone = PasswordsController.agentFillOutcome(#"{"user":false,"pass":false,"submitted":false,"partialCode":true}"#)
    XCTAssertEqual(partialStandalone.outcome, .noLoginField)
    XCTAssertTrue(partialStandalone.codeReachedPage)
    var partialInline = PasswordsController.agentFillOutcome(#"{"user":true,"pass":true,"submitted":false,"partialCode":true,"codeKind":"app","button":"Sign in"}"#)
    partialInline.code = "123456"
    XCTAssertEqual(partialInline.outcome, .formChanged, "interrupted inline code must decode to .formChanged so Dew Agent does not record a sign-in")
    XCTAssertTrue(partialInline.passwordReachedPage)
    XCTAssertTrue(partialInline.codeReachedPage)
    XCTAssertNil(partialInline.button, "interrupted inline code must not advertise a button")

    // Username + code fill (no password) and unanswered password-only dispatch both consume the full allowance,
    // while a confirmed zero-write `.noLoginField` keeps the allowance active.
    let userPlusCode = PasswordsController.agentFillOutcome(#"{"user":true,"pass":false,"code":true,"submitted":true}"#)
    var unansweredPassword = PasswordsController.AgentFill(.noLoginField, password: "secret", code: nil)
    unansweredPassword.passwordReachedPage = true
    let confirmedZero = PasswordsController.AgentFill(.noLoginField, password: "secret", code: nil)
    let notDispatched = PasswordsController.agentFillOutcome(#"{"user":false,"pass":false,"submitted":false,"notDispatched":true}"#)
    XCTAssertEqual(notDispatched.outcome, .noLoginField)
    XCTAssertFalse(notDispatched.passwordReachedPage)
    XCTAssertFalse(notDispatched.codeReachedPage)

    // Direct-frame authenticated fill (`evaluateInFrame`) refuses a target lacking a positive fieldId.
    let unboundTab = UUID()
    let unboundController = PasswordsController(store: InMemoryPasswordStore([(octo, "secret")]), isActive: true)
    unboundController.mainFrameURL = { _ in URL(string: "https://github.com/login") }
    unboundController.evaluateInFrame = { _, _ in #"{"user":true,"pass":true}"# }
    unboundController.handle(name: PasswordsPageScript.messageName,
                             body: #"{"type":"fields","token":"unbound00001","hasPassword":true}"#,
                             origin: URL(string: "https://github.com/login"), isMainFrame: true, tabID: unboundTab)
    let unboundTarget = try XCTUnwrap(unboundController.passwordFillTarget(tabID: unboundTab))
    XCTAssertNil(unboundTarget.fieldId)
    do {
      try await unboundController.fillAndConfirm(tabID: unboundTab, credential: octo, target: unboundTarget)
      XCTFail("authenticated direct-frame fill without fieldId must be rejected")
    } catch let err as PasswordsController.FillError {
      XCTAssertEqual(err, .noLoginField)
    }

    // Incomplete login fill (username filled, planned password skipped/failed) fails didFillLogin; genuine username-only succeeds.
    XCTAssertFalse(PasswordsController.didFillLogin(#"{"user":true,"pass":false,"incomplete":true}"#))
    XCTAssertTrue(PasswordsController.didFillLogin(#"{"user":true,"pass":false}"#))

    // Dew Agent decodes incomplete login replies as `.formChanged` (suppressing submit instructions and dropping allowance)
    // while retaining password/code disclosure flags when a secret reached the page.
    let agentIncomplete = PasswordsController.agentFillOutcome(#"{"user":true,"pass":false,"submitted":false,"incomplete":true}"#)
    XCTAssertEqual(agentIncomplete.outcome, .formChanged)
    XCTAssertFalse(agentIncomplete.passwordReachedPage)
    let agentIncompleteDisclosed = PasswordsController.agentFillOutcome(#"{"user":true,"pass":true,"submitted":false,"incomplete":true,"partialCode":true}"#)
    XCTAssertEqual(agentIncompleteDisclosed.outcome, .formChanged)
    XCTAssertTrue(agentIncompleteDisclosed.passwordReachedPage)
    XCTAssertTrue(agentIncompleteDisclosed.codeReachedPage)

    // Deferred submit cancellation on a code-only step returns `.formChanged` (never `.code(submitted: false)`),
    // retains `codeFilled`/`codeReachedPage`, and drops a code-only allowance.
    let agentCodeCancelled = PasswordsController.agentFillOutcome(#"{"code":true,"submitted":false,"incomplete":true,"codeKind":"app"}"#)
    XCTAssertEqual(agentCodeCancelled.outcome, .formChanged)
    XCTAssertTrue(agentCodeCancelled.codeFilled)
    XCTAssertTrue(agentCodeCancelled.codeReachedPage)

    // In-page departure (detached blur) invalidates a pre-Touch-ID target while keeping title-bar fill working via reportedForms
    // and carrying explicit fromFocus flags to the renderer.
    let leaveTab = UUID()
    let leaveController = PasswordsController(store: InMemoryPasswordStore([(octo, "secret")]), isActive: true)
    leaveController.mainFrameURL = { _ in URL(string: "https://github.com/login") }
    var sentPayloads: [PasswordsPageScript.DispatchPayload] = []
    leaveController.evaluateInFrame = { _, payload in
      sentPayloads.append(payload)
      return #"{"user":true,"pass":true}"#
    }
    leaveController.handle(name: PasswordsPageScript.messageName,
                           body: #"{"type":"fields","token":"leavetok0001","hasPassword":true,"fieldId":1}"#,
                           origin: URL(string: "https://github.com/login"), isMainFrame: true, tabID: leaveTab)
    leaveController.handle(name: PasswordsPageScript.messageName,
                           body: #"{"type":"focus","token":"leavetok0001","field":"password","fieldId":1,"rect":{"x":0,"y":0,"width":100,"height":24},"dpr":2,"empty":true,"typed":"","seq":1}"#,
                           origin: URL(string: "https://github.com/login"), isMainFrame: true, tabID: leaveTab)
    let beforeLeaveTarget = try XCTUnwrap(leaveController.passwordFillTarget(tabID: leaveTab))
    try await leaveController.fillAndConfirm(tabID: leaveTab, credential: octo, target: beforeLeaveTarget)
    XCTAssertEqual(sentPayloads.last?.fromFocus, true, "focused fill must carry fromFocus:true to renderer")
    leaveController.handle(name: PasswordsPageScript.messageName,
                           body: #"{"type":"blur","token":"leavetok0001","seq":2,"detached":true}"#,
                           origin: URL(string: "https://github.com/login"), isMainFrame: true, tabID: leaveTab)
    leaveController.handle(name: PasswordsPageScript.messageName,
                           body: #"{"type":"fields","token":"leavetok0001","hasPassword":true,"fieldId":2}"#,
                           origin: URL(string: "https://github.com/login"), isMainFrame: true, tabID: leaveTab)
    do {
      try await leaveController.fillAndConfirm(tabID: leaveTab, credential: octo, target: beforeLeaveTarget)
      XCTFail("in-page departure during Touch ID must invalidate prior FillTarget")
    } catch let err as PasswordsController.FillError {
      XCTAssertEqual(err, .noLoginField)
    }
    let titleBarTarget = try XCTUnwrap(leaveController.passwordFillTarget(tabID: leaveTab))
    XCTAssertFalse(titleBarTarget.fromFocus)
    XCTAssertEqual(titleBarTarget.fieldId, 2)
    try await leaveController.fillAndConfirm(tabID: leaveTab, credential: octo, target: titleBarTarget)
    XCTAssertEqual(sentPayloads.last?.fromFocus, false, "title-bar fill must carry fromFocus:false to renderer")

    // Repeated username focus with a renewed fieldId (e.g. paired password replaced during Touch ID) bumps focusGeneration
    // and invalidates the prior Touch-ID target.
    leaveController.handle(name: PasswordsPageScript.messageName,
                           body: #"{"type":"focus","token":"leavetok0001","field":"username","fieldId":3,"rect":{"x":0,"y":0,"width":100,"height":24},"dpr":2,"empty":true,"typed":"","seq":3}"#,
                           origin: URL(string: "https://github.com/login"), isMainFrame: true, tabID: leaveTab)
    let userTarget1 = try XCTUnwrap(leaveController.passwordFillTarget(tabID: leaveTab))
    leaveController.handle(name: PasswordsPageScript.messageName,
                           body: #"{"type":"focus","token":"leavetok0001","field":"username","fieldId":4,"rect":{"x":0,"y":0,"width":100,"height":24},"dpr":2,"empty":true,"typed":"","seq":4}"#,
                           origin: URL(string: "https://github.com/login"), isMainFrame: true, tabID: leaveTab)
    do {
      try await leaveController.fillAndConfirm(tabID: leaveTab, credential: octo, target: userTarget1)
      XCTFail("renewed username fieldId after paired password replacement must invalidate prior Touch-ID target")
    } catch let err as PasswordsController.FillError {
      XCTAssertEqual(err, .noLoginField)
    }

    // Active tokens report pinned picker/focus/reported tokens, and dropping an evicted binding clears controller state.
    XCTAssertEqual(leaveController.activeTokens(for: leaveTab), ["leavetok0001"])
    let beforeDropTarget = try XCTUnwrap(leaveController.passwordFillTarget(tabID: leaveTab))
    leaveController.dropFrameBinding(token: "leavetok0001", origin: URL(string: "https://github.com/login"), isMainFrame: true, tabID: leaveTab)
    XCTAssertTrue(leaveController.activeTokens(for: leaveTab).isEmpty)
    XCTAssertNil(leaveController.suggestions[leaveTab])
    do {
      try await leaveController.fillAndConfirm(tabID: leaveTab, credential: octo, target: beforeDropTarget)
      XCTFail("evicted frame binding must invalidate its pending fill target")
    } catch let err as PasswordsController.FillError {
      XCTAssertEqual(err, .noLoginField)
    }
  }

  func testIndexedCredentialLookupMatchesSiteMatchingAndInvalidatesOnStoreChanges() throws {
    let seed: [(SavedCredential, String)] = [
      (SavedCredential(host: "github.com", username: "zed"), "p1"),
      (SavedCredential(host: "github.com", username: "octo", label: "work"), "p2"),
      (SavedCredential(host: "github.com", username: "Alice"), "p3"),
      (SavedCredential(host: "github.com", username: "alice"), "p4"),
      (SavedCredential(host: "gist.github.com", username: "amy"), "p5"),
      (SavedCredential(host: "login.github.com", username: "bob"), "p6"),
      (SavedCredential(host: "example.co.uk", username: "root"), "p7"),
      (SavedCredential(host: "login.example.co.uk", username: "sub"), "p8"),
      (SavedCredential(host: "alice.wordpress.com", username: "alice"), "p9"),
      (SavedCredential(host: "bob.wordpress.com", username: "bob"), "p10"),
      (SavedCredential(host: "alpha.example.invalid", username: "a"), "p11"),
      (SavedCredential(host: "beta.example.invalid", username: "b"), "p12"),
      (SavedCredential(host: "localhost", username: "local"), "p13"),
      (SavedCredential(host: "app.localhost", username: "applocal"), "p14"),
      (SavedCredential(host: "127.0.0.1", username: "loop"), "p15"),
      (SavedCredential(host: "192.168.1.10", username: "lan"), "p16"),
      (SavedCredential(host: "[::1]", username: "v6bracket"), "p17"),
      (SavedCredential(host: "::1", username: "v6raw"), "p18"),
      (SavedCredential(host: "[2001:db8::1]", username: "v6doc"), "p19"),
      (SavedCredential(host: "bücher.de", username: "idn"), "p20"),
      (SavedCredential(host: "shop.bücher.de", username: "shop"), "p21"),
      (SavedCredential(host: "xn--bcher-kva.de", username: "puny"), "p22"),
      (SavedCredential(host: "MixedCase.Example.ORG", username: "mixed"), "p23"),
    ]
    let store = InMemoryPasswordStore(seed)
    let controller = PasswordsController(store: store)
    let all = controller.allCredentials()

    let queries: [(String, String)] = [
      ("github.com", ""),
      ("github.com", "Ze"),
      ("github.com", "al"),
      ("gist.github.com", ""),
      ("GITHUB.COM.", "oc"),
      ("https://login.github.com:8443/signin", ""),
      ("example.co.uk", ""),
      ("login.example.co.uk", ""),
      ("alice.wordpress.com", ""),
      ("charlie.wordpress.com", ""),
      ("alpha.example.invalid", ""),
      ("localhost", ""),
      ("localhost:3000", ""),
      ("app.localhost", ""),
      ("127.0.0.1", ""),
      ("127.0.0.1:8080", ""),
      ("192.168.1.10", ""),
      ("[::1]", ""),
      ("::1", ""),
      ("[2001:db8::1]", ""),
      ("bücher.de", ""),
      ("bu\u{0308}cher.de", ""),
      ("xn--bcher-kva.de", ""),
      ("shop.bücher.de", "sh"),
      ("mixedcase.example.org", ""),
      ("unmatched.example.net", ""),
      ("", ""),
      ("not a host", "x"),
    ]
    for (host, typed) in queries {
      XCTAssertEqual(
        controller.credentials(forPageHost: host, typedUsername: typed),
        SiteMatching.credentials(all, forPageHost: host, typedUsername: typed),
        "mismatch for host=\(host) typed=\(typed)"
      )
    }

    // Save, update, and delete invalidate the site index on `storeDidChange()`.
    try store.save(host: "api.github.com", username: "ci", password: "pw", label: "")
    controller.storeDidChange()
    XCTAssertTrue(controller.credentials(forPageHost: "github.com").contains(SavedCredential(host: "api.github.com", username: "ci")))

    try controller.savePrompted(host: "github.com", username: "octo", password: "updated")
    controller.storeDidChange()
    XCTAssertEqual(controller.credentials(forPageHost: "github.com").first { $0.username == "octo" }?.label, "work",
                   "savePrompted preserves the existing label via the site index")

    try store.delete(host: "api.github.com", username: "ci")
    controller.storeDidChange()
    XCTAssertFalse(controller.credentials(forPageHost: "github.com").contains(SavedCredential(host: "api.github.com", username: "ci")))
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

/// A store that can't list every login and answers by site, as Apple Passwords does.
private final class BySiteStore: PasswordStore, @unchecked Sendable {
  private let saved: [String: [(String, String)]]
  private var loaded: Set<String> = []
  private var ready: Set<String> = []
  private(set) var loads: [String] = []
  private(set) var readied: [String] = []

  init(_ saved: [String: [(String, String)]]) { self.saved = saved }

  var answersBySite: Bool { true }
  var needsConnecting = false
  func credentials() throws -> [SavedCredential] {
    loaded.sorted().flatMap { host in (saved[host] ?? []).map { SavedCredential(host: host, username: $0.0) } }
  }
  /// Dew's own copies: a fill from the source leaves one.
  private var kept: [String: String] = [:]
  func password(host: String, username: String) throws -> String? {
    let id = SavedCredential(host: host, username: username).id
    guard ready.remove(id) != nil else { return kept[id] }
    kept[id] = saved[host]?.first { $0.0 == username }?.1
    return kept[id]
  }
  private(set) var promptSaved: [String] = []
  var savesThroughPanel = false
  /// What the panel answers; nil: the source can't take the login.
  var panel: PanelSave? = .saved
  private(set) var panelSaved: [String] = []
  func saveThroughPanel(host: String, username: String, password: String) async throws -> PanelSave {
    guard let panel else { throw PasswordStoreError.noAccount }
    panelSaved.append("\(host) \(username) \(password)")
    return panel
  }
  func save(host: String, username: String, password: String, label: String) throws {
    promptSaved.append("\(host) \(username) \(password)")
  }
  func delete(host: String, username: String) throws {}
  func loadLogins(forHost host: String) async -> Bool {
    loads.append(host)
    return !needsConnecting && loaded.insert(host).inserted
  }
  func loadPassword(host: String, username: String) async {
    let id = SavedCredential(host: host, username: username).id
    readied.append(id)
    ready.insert(id)
  }
}
