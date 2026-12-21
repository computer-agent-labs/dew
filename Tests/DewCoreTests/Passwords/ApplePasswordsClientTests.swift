import BigInt
import CryptoKit
import XCTest
@testable import DewCore

/// Apple Passwords' client against a fake of Apple's Passwords helper that does the helper's side on its own: its SRP
/// (the verifier from the code it showed, its B, its check of M, its HAMK) and its encryption (requests with the IV after
/// the ciphertext, replies with it first). Then the helper as a real process: the framing, and what Dew does when it
/// quits or doesn't answer.
final class ApplePasswordsClientTests: XCTestCase {
  func testPairsWithTheShownCodeAndReadsLogins() async throws {
    let helper = FakeAppleHelper(code: "482913", logins: [
      "github.com": [["USR": "octo", "PWD": "hunter2", "sites": ["github.com"]], ["USR": "work", "PWD": "s3cret", "sites": "github.com"]],
    ])
    let client = ApplePasswordsClient(transport: helper)
    try await client.requestCode()
    let session = try await client.verify(code: "482913")
    XCTAssertEqual(session.key, helper.sessionKey, "both sides made the same key")

    let logins = try await client.siteLogins(host: "github.com").logins
    XCTAssertEqual(logins.map(\.username), ["octo", "work"], "Entry_0, Entry_1… in number order")
    XCTAssertEqual(logins.map(\.sites), [["github.com"], ["github.com"]], "a single site as a string too")
    XCTAssertNil(logins.first?.password, "the list carries no passwords")
    let login = try await client.password(host: "github.com", username: "work")
    XCTAssertEqual(login?.password, "s3cret")
    let none = try await client.siteLogins(host: "example.com").logins
    XCTAssertEqual(none, [], "status 3: nothing saved for the site")
  }

  /// A wrong code: the helper's code is used up, so the next try starts with a new one.
  func testAWrongCodeNeedsANewCode() async throws {
    let helper = FakeAppleHelper(code: "482913", group: FakeAppleHelper.fastGroup)
    let client = ApplePasswordsClient(transport: helper, srpGroup: FakeAppleHelper.fastGroup)
    try await client.requestCode()
    await assertThrows(.wrongCode) { try await client.verify(code: "111111") }
    await assertThrows(.notPaired) { try await client.verify(code: "482913") }
    try await client.requestCode()
    try await client.verify(code: "482913")
  }

  /// Dew never trusts a reply it can't check: a HAMK that isn't the helper's proof, another session's reply, or one that
  /// doesn't decrypt.
  func testRepliesDewCantCheckAreRefused() async throws {
    let forged = FakeAppleHelper(code: "000001", group: FakeAppleHelper.fastGroup)
    forged.forgeHAMK = true
    let client = ApplePasswordsClient(transport: forged, srpGroup: FakeAppleHelper.fastGroup)
    try await client.requestCode()
    await assertThrows(.unreadable("the helper's proof")) { try await client.verify(code: "000001") }
    let noSession = await client.session
    XCTAssertNil(noSession)

    let helper = FakeAppleHelper(code: "000001", logins: ["a.com": [["USR": "u", "PWD": "p"]]], group: FakeAppleHelper.fastGroup)
    let paired = ApplePasswordsClient(transport: helper, srpGroup: FakeAppleHelper.fastGroup)
    try await paired.requestCode()
    try await paired.verify(code: "000001")
    helper.replyTID = "someone else"
    await assertThrows(.unreadable("another session's reply")) { _ = try await paired.siteLogins(host: "a.com") }
    helper.replyTID = nil
    helper.replyKey = Data(repeating: 9, count: 32)
    await assertThrows(.unreadable("doesn't decrypt")) { _ = try await paired.siteLogins(host: "a.com") }
    helper.replyKey = nil
    helper.status = 9
    await assertThrows(.notPaired) { _ = try await paired.siteLogins(host: "a.com") }
    helper.status = 1
    await assertThrows(.status(1)) { _ = try await paired.siteLogins(host: "a.com") }
  }

  /// The store over the client: a site's logins as they come, a password readied for one fill only, "not answering"
  /// until the helper answers again, and a pairing the helper no longer knows dropped.
  func testTheStoreLoadsBySiteAndTracksTheHelper() async throws {
    let helper = FakeAppleHelper(code: "123456", logins: ["github.com": [["USR": "octo", "PWD": "hunter2"]]], group: FakeAppleHelper.fastGroup)
    let store = ApplePasswordsStore(transport: helper, srpGroup: FakeAppleHelper.fastGroup)
    XCTAssertEqual(store.state, .notConnected)
    let notConnected = await store.loadLogins(forHost: "github.com")
    XCTAssertFalse(notConnected, "nothing is asked before pairing")
    try await store.client.requestCode()
    await store.connected(try await store.client.verify(code: "123456"))

    let changed = await store.loadLogins(forHost: "github.com")
    XCTAssertTrue(changed)
    XCTAssertEqual(try store.credentials(), [SavedCredential(host: "github.com", username: "octo")])
    XCTAssertNil(try store.password(host: "github.com", username: "octo"), "not readied")
    await store.loadPassword(host: "github.com", username: "octo")
    XCTAssertEqual(try store.password(host: "github.com", username: "octo"), "hunter2")
    XCTAssertNil(try store.password(host: "github.com", username: "octo"), "once")

    // Saving: a new login and a new password for a saved one go the same way, naming no login they replace (the helper
    // works out which, and its own panel asks), so Dew reads no password first: that would ask for Touch ID for nothing.
    XCTAssertTrue(store.canSave)
    try await store.saveBySite(host: "github.com", username: "mona", password: "lisa-1")
    XCTAssertEqual(helper.saves.last?["URL"], "")
    XCTAssertEqual(helper.saves.last?["NUSR"], "mona")
    XCTAssertEqual(try store.credentials().map(\.username), ["mona", "octo"], "shows at once")
    let asked = helper.requests
    try await store.saveBySite(host: "github.com", username: "octo", password: "hunter3")
    XCTAssertEqual(helper.saves.last, ["URL": "", "USR": "", "PWD": "", "NURL": "github.com", "NUSR": "octo", "NPWD": "hunter3"])
    XCTAssertEqual(helper.requests, asked + 1, "the save alone, no password read first")
    XCTAssertEqual(helper.logins["github.com"]?.count, 2, "replaced, not added")
    await store.loadPassword(host: "github.com", username: "octo")
    XCTAssertEqual(try store.password(host: "github.com", username: "octo"), "hunter3")

    store.freshFor = 0
    helper.status = 1
    _ = await store.loadLogins(forHost: "github.com")
    XCTAssertEqual(store.state, .notAnswering)
    helper.status = nil
    _ = await store.loadLogins(forHost: "github.com")
    XCTAssertEqual(store.state, .connected, "back once it answers")
    helper.status = 9
    _ = await store.loadLogins(forHost: "github.com")
    XCTAssertEqual(store.state, .notConnected)
    XCTAssertEqual(try store.credentials(), [])
    XCTAssertFalse(store.canSave, "no ask for a save that would fail")
  }

  /// Apple Passwords as part of Dew Keychain: one list, a fill from the Passwords app leaves a copy, Dew's own prompt
  /// saves to Dew Keychain alone, a sign-in's login goes through Apple's panel, a login deleted there is kept and marked,
  /// and Dew Agent uses Dew's own copies alone, never through the helper.
  func testAppleAndDewKeychainAsOneStore() async throws {
    let helper = FakeAppleHelper(code: "123456", logins: ["github.com": [["USR": "octo", "PWD": "hunter2"], ["USR": "amy", "PWD": "amy-1"]]], group: FakeAppleHelper.fastGroup)
    let apple = ApplePasswordsStore(transport: helper, srpGroup: FakeAppleHelper.fastGroup)
    let keychain = InMemoryPasswordStore([(SavedCredential(host: "github.com", username: "octo"), "old"),
                                          (SavedCredential(host: "github.com", username: "mona"), "lisa")])
    let connected = LockedBox(false)
    let kept = LockedBox<Set<String>?>(nil)
    let links = ApplePasswordsLinks()
    links.onChange = { kept.value = $0.copied }
    let store = MergedPasswordStore(keychain: keychain, apple: apple, links: links, usesApple: { connected.value })
    store.sleep = { _ in }
    let octo = SavedCredential(host: "github.com", username: "octo"), amy = SavedCredential(host: "github.com", username: "amy")
    let mona = SavedCredential(host: "github.com", username: "mona")

    // Not connected: Dew Keychain alone, and a save is Dew Keychain's.
    XCTAssertFalse(store.answersBySite)
    XCTAssertEqual(try store.credentials().map(\.username), ["mona", "octo"])
    try store.saveFromDew(host: "example.com", username: "x", password: "y", label: "", overPlainHTTP: false)
    XCTAssertFalse(links.isKeptInDewOnly(SavedCredential(host: "example.com", username: "x").id), "no Passwords app to keep it from")
    XCTAssertEqual(try keychain.password(host: "example.com", username: "x"), "y")
    XCTAssertFalse(store.savesThroughPanel, "Dew's own prompt asks")
    do {
      _ = try await store.saveThroughPanel(host: "example.com", username: "x", password: "z")
      XCTFail("no panel to send it to")
    } catch {}

    connected.value = true
    try await apple.client.requestCode()
    await apple.connected(try await apple.client.verify(code: "123456"))
    XCTAssertTrue(store.answersBySite)
    _ = await store.loadLogins(forHost: "github.com")
    XCTAssertEqual(try store.credentials().filter { $0.host == "github.com" }.map(\.username), ["amy", "mona", "octo"],
                   "one list, a login in both once")

    // Dew Agent: Dew Keychain's logins alone, nothing asked of the helper.
    let asked = helper.requests
    XCTAssertFalse(store.agentMayUse(amy), "only in Apple Passwords")
    XCTAssertTrue(store.agentMayUse(mona))
    XCTAssertEqual(try store.agentPassword(host: "github.com", username: "octo"), "old", "Dew's copy as it is")
    XCTAssertNil(try store.agentPassword(host: "github.com", username: "amy"))
    XCTAssertEqual(helper.requests, asked)

    // A login in both fills from Apple Passwords, and Dew's copy comes up to date; one only Dew has fills from Dew,
    // asking the helper nothing.
    XCTAssertTrue(store.sourceAsksToFill(octo), "the helper asks")
    XCTAssertFalse(store.sourceAsksToFill(mona))
    await store.loadPassword(host: "github.com", username: "octo")
    XCTAssertEqual(try store.password(host: "github.com", username: "octo"), "hunter2")
    XCTAssertEqual(try keychain.password(host: "github.com", username: "octo"), "hunter2", "copied")
    let beforeMona = helper.requests
    await store.loadPassword(host: "github.com", username: "mona")
    XCTAssertEqual(try store.password(host: "github.com", username: "mona"), "lisa")
    XCTAssertEqual(helper.requests, beforeMona)
    // Filled from Apple Passwords, a login only it had is Dew's too, and Dew Agent's.
    await store.loadPassword(host: "github.com", username: "amy")
    XCTAssertEqual(try store.password(host: "github.com", username: "amy"), "amy-1")
    _ = try store.credentials()
    XCTAssertTrue(store.agentMayUse(amy))
    XCTAssertEqual(kept.value, [octo.id, amy.id], "kept for the next launch")

    // Where the helper won't ask (Touch ID autofill off, or no Touch ID), Dew asks for itself.
    helper.asksToFill = false
    apple.freshFor = 0
    _ = await store.loadLogins(forHost: "github.com")
    XCTAssertFalse(store.sourceAsksToFill(octo))

    // Dew's own prompt (shown only when the helper can't take a sign-in's login) saves to Dew Keychain alone: sent to the
    // Passwords app as well, its panel would ask a second time.
    let beforeDew = helper.saves.count
    try store.saveFromDew(host: "github.com", username: "lin", password: "lin-1", label: "", overPlainHTTP: false)
    XCTAssertEqual(try keychain.password(host: "github.com", username: "lin"), "lin-1")
    XCTAssertTrue(links.isKeptInDewOnly(SavedCredential(host: "github.com", username: "lin").id))
    XCTAssertEqual(helper.saves.count, beforeDew, "nothing sent to the Passwords app")

    // A sign-in's login through Apple's panel alone: its Save (or Update) keeps Dew's copy too; its Not Now keeps
    // nothing anywhere, on a new login or a new password; a site set to Never there gets nothing sent.
    XCTAssertTrue(store.savesThroughPanel)
    let pat = SavedCredential(host: "github.com", username: "pat")
    let sent = helper.saves.count
    var panel = try await store.saveThroughPanel(host: "github.com", username: "pat", password: "pat-1")
    XCTAssertEqual(panel, .saved)
    XCTAssertEqual(try keychain.password(host: "github.com", username: "pat"), "pat-1")
    XCTAssertTrue(links.copied.contains(pat.id), "a copy of the Passwords app's")
    panel = try await store.saveThroughPanel(host: "github.com", username: "pat", password: "pat-2")
    XCTAssertEqual(panel, .saved, "Update: its date moved")
    XCTAssertEqual(try keychain.password(host: "github.com", username: "pat"), "pat-2")
    helper.keepsNothingFor = ["github.com"]
    panel = try await store.saveThroughPanel(host: "github.com", username: "pat", password: "pat-3")
    XCTAssertEqual(panel, .notSaved, "Not Now on a new password")
    XCTAssertEqual(try keychain.password(host: "github.com", username: "pat"), "pat-2")
    panel = try await store.saveThroughPanel(host: "github.com", username: "sam", password: "sam-1")
    XCTAssertEqual(panel, .notSaved, "Not Now on a new login")
    XCTAssertNil(try keychain.password(host: "github.com", username: "sam"))
    // A helper that gives no dates: an update can't be told from a Not Now, so Dew keeps nothing new.
    helper.keepsNothingFor = []
    helper.givesDates = false
    panel = try await store.saveThroughPanel(host: "github.com", username: "pat", password: "pat-4")
    XCTAssertEqual(panel, .notSaved)
    XCTAssertEqual(try keychain.password(host: "github.com", username: "pat"), "pat-2")
    helper.givesDates = true
    helper.neverFor = ["example.org"]
    panel = try await store.saveThroughPanel(host: "example.org", username: "sam", password: "sam-1")
    XCTAssertEqual(panel, .neverForSite)
    XCTAssertEqual(helper.saves.count, sent + 5, "nothing sent for Never")
    XCTAssertFalse(try store.credentials().contains { $0.host == "example.org" }, "Never isn't a login")

    // Deleted in the Passwords app: Dew's copy stays, marked, and Dew Agent stops using it; back again, unmarked.
    helper.deleteLogin(host: "github.com", username: "octo")
    let marked = await store.loadLogins(forHost: "github.com")
    XCTAssertTrue(marked, "the list shows the mark")
    XCTAssertTrue(store.isDeletedInPasswords(octo))
    XCTAssertTrue(try store.credentials().contains(octo), "kept")
    XCTAssertFalse(store.agentMayUse(octo))
    XCTAssertNil(try store.agentPassword(host: "github.com", username: "octo"))
    XCTAssertFalse(store.isDeletedInPasswords(mona), "never Apple's: nothing to mark")
    helper.addLogin(host: "github.com", username: "octo", password: "hunter4")
    _ = await store.loadLogins(forHost: "github.com")
    XCTAssertFalse(store.isDeletedInPasswords(octo))
    // Its Remove deletes Dew's copy, and the link with it.
    helper.deleteLogin(host: "github.com", username: "amy")
    _ = await store.loadLogins(forHost: "github.com")
    try store.delete(host: "github.com", username: "amy")
    XCTAssertFalse(links.copied.contains(amy.id))
    XCTAssertFalse(store.isDeletedInPasswords(amy))
  }

  /// A password Dew's own prompt (or an edit in Settings) kept in Dew Keychain alone (the helper couldn't take it) isn't
  /// replaced by the Passwords app's older one on the next fill of that login, after a restart too: that fill puts in the
  /// password the person saved, from Dew Keychain, and Dew's copy keeps it. Once the Passwords app's copy changes (a
  /// newer password there), the login fills from it again.
  func testADewOnlySaveIsntReplacedByTheNextFill() async throws {
    let helper = FakeAppleHelper(code: "123456", logins: ["github.com": [["USR": "octo", "PWD": "old-in-apple",
                                                                            "ModDate": "2026-12-17 09:00:00"]]], group: FakeAppleHelper.fastGroup)
    let apple = ApplePasswordsStore(transport: helper, srpGroup: FakeAppleHelper.fastGroup)
    let keychain = InMemoryPasswordStore([(SavedCredential(host: "github.com", username: "octo"), "old-in-apple")])
    let kept = LockedBox(ApplePasswordsLinks.Kept())
    let links = ApplePasswordsLinks()
    links.onChange = { kept.value = $0 }
    var store = MergedPasswordStore(keychain: keychain, apple: apple, links: links, usesApple: { true })
    // Connected in Settings, but not paired this launch: Dew's own prompt, its Save.
    try store.saveFromDew(host: "github.com", username: "octo", password: "changed-on-site", label: "", overPlainHTTP: false)
    XCTAssertEqual(try keychain.password(host: "github.com", username: "octo"), "changed-on-site")

    // Dew starts again, then pairs again, and the next fill of that login.
    let restarted = ApplePasswordsLinks(kept.value)
    restarted.onChange = { kept.value = $0 }
    store = MergedPasswordStore(keychain: keychain, apple: apple, links: restarted, usesApple: { true })
    try await apple.client.requestCode()
    await apple.connected(try await apple.client.verify(code: "123456"))
    _ = await store.loadLogins(forHost: "github.com")
    let octo = SavedCredential(host: "github.com", username: "octo")
    XCTAssertFalse(store.sourceAsksToFill(octo), "a fill from Dew Keychain: Dew asks for itself")
    let asked = helper.requests
    await store.loadPassword(host: "github.com", username: "octo")
    XCTAssertEqual(try store.password(host: "github.com", username: "octo"), "changed-on-site", "fills the password saved")
    XCTAssertEqual(try keychain.password(host: "github.com", username: "octo"), "changed-on-site", "Dew's copy kept")
    XCTAssertEqual(helper.requests, asked, "no password asked of the helper")

    // A newer password in the Passwords app (its date moved): the login fills from it again, and Dew's copy follows.
    try await apple.client.save(host: "github.com", username: "octo", password: "newer-in-apple")
    apple.freshFor = 0
    _ = await store.loadLogins(forHost: "github.com")
    XCTAssertTrue(store.fillsFromApple(octo))
    await store.loadPassword(host: "github.com", username: "octo")
    XCTAssertEqual(try store.password(host: "github.com", username: "octo"), "newer-in-apple")
    XCTAssertEqual(try keychain.password(host: "github.com", username: "octo"), "newer-in-apple")
    XCTAssertEqual(kept.value.keptInDewOnly, [:], "kept for the next launch as it is now")

    // An import of older passwords isn't a save in Dew: the login still fills from the Passwords app.
    _ = store.importLogins([PasswordCSV.Row(host: "github.com", username: "octo", password: "older-in-file")], keepingSaved: false)
    XCTAssertTrue(store.fillsFromApple(octo))
    // An edit in Settings is: the Passwords app didn't take it either, so the next fill keeps it.
    try store.replace(octo, host: "github.com", username: "octo", password: "edited-in-settings", label: "")
    _ = await store.loadLogins(forHost: "github.com")
    XCTAssertFalse(store.fillsFromApple(octo))
    await store.loadPassword(host: "github.com", username: "octo")
    XCTAssertEqual(try store.password(host: "github.com", username: "octo"), "edited-in-settings")
  }

  /// Apple's helper keeps a pairing only while it runs: once another run answers (the helper quit and started again),
  /// or Dew quits it (another password manager chosen), the pairing is gone and Dew asks nothing of the new run.
  func testAPairingEndsWithTheHelpersRun() async throws {
    let helper = FakeAppleHelper(code: "123456", logins: ["github.com": [["USR": "octo", "PWD": "hunter2"]]], group: FakeAppleHelper.fastGroup)
    let store = ApplePasswordsStore(transport: helper, srpGroup: FakeAppleHelper.fastGroup)
    try await store.client.requestCode()
    await store.connected(try await store.client.verify(code: "123456"))
    let loaded = await store.loadLogins(forHost: "github.com")
    XCTAssertTrue(loaded)
    let asked = helper.requests
    store.freshFor = 0
    helper.run = 1
    _ = await store.loadLogins(forHost: "github.com")
    XCTAssertEqual(store.state, .notConnected, "a new run doesn't know the pairing")
    XCTAssertEqual(helper.requests, asked, "nothing sent to it")
    XCTAssertEqual(try store.credentials(), [])

    try await store.client.requestCode()
    await store.connected(try await store.client.verify(code: "123456"))
    XCTAssertEqual(store.state, .connected, "paired with the new run")
    store.quitHelper()
    XCTAssertEqual(store.state, .notConnected, "quitting the helper ends the pairing")
  }

  /// Connecting: a code to type, a wrong one gets a new code, the right one keeps the pairing; Cancel changes nothing;
  /// a helper that doesn't answer can be tried again.
  @MainActor
  func testConnectingStepByStep() async throws {
    let helper = FakeAppleHelper(code: "246810", group: FakeAppleHelper.fastGroup)
    let store = ApplePasswordsStore(transport: helper, srpGroup: FakeAppleHelper.fastGroup)
    let connect = ApplePasswordsConnect(store: store)
    connect.start()
    await connect.settle()
    XCTAssertEqual(connect.step, .enterCode)
    connect.submit("12345")
    XCTAssertEqual(connect.step, .enterCode, "not 6 digits: not sent")
    connect.submit("111111")
    await connect.settle()
    XCTAssertEqual(connect.step, .wrongCode)
    XCTAssertEqual(helper.offers, 2, "a new code for the next try")
    connect.submit("246810")
    await connect.settle()
    XCTAssertEqual(connect.step, .connected)
    XCTAssertEqual(store.state, .connected)

    let other = ApplePasswordsStore(transport: FakeAppleHelper(code: "246810", group: FakeAppleHelper.fastGroup), srpGroup: FakeAppleHelper.fastGroup)
    let cancelled = ApplePasswordsConnect(store: other)
    cancelled.start()
    cancelled.cancel()
    await cancelled.settle()
    XCTAssertEqual(cancelled.step, .cancelled)
    XCTAssertEqual(other.state, .notConnected)

    let silent = ApplePasswordsStore(transport: ApplePasswordsProcessTransport(executable: { nil }))
    let failing = ApplePasswordsConnect(store: silent)
    failing.start()
    await failing.settle()
    XCTAssertEqual(failing.step, .notAnswering)
  }

  /// The helper as a process: one framed message out, one back (`cat` hands Dew's own message back).
  func testFramesOverARealProcess() async throws {
    let transport = ApplePasswordsProcessTransport(executable: { URL(fileURLWithPath: "/bin/cat") }, arguments: [])
    let long = String(repeating: "x", count: 70_000)
    XCTAssertNil(transport.run, "not started before a message")
    for message in [#"{"cmd":14}"#, #"{"cmd":4,"payload":"\#(long)"}"#] {
      let reply = try await transport.send(Data(message.utf8), replies: [14, 4])
      XCTAssertEqual(String(decoding: reply, as: UTF8.self), message)
    }
    XCTAssertEqual(transport.run, 1, "one run for both")
    transport.stop()
    XCTAssertNil(transport.run)
    _ = try await transport.send(Data(#"{"cmd":14}"#.utf8), replies: [14])
    XCTAssertEqual(transport.run, 2, "started again: a new run")
    transport.stop()
  }

  /// A save is answered once the person answers Apple's Save panel, which can take far longer than any other message:
  /// a slow answer to it isn't a helper that stopped, and the helper, and the pairing it holds, go on.
  // not timing: the save it sends has no time limit; the 300 ms only bounds other messages, and none is sent
  func testASaveWaitsForThePanel() async throws {
    // Hands each message back a second late: past the 300 ms any other message gets.
    let transport = ApplePasswordsProcessTransport(executable: { URL(fileURLWithPath: "/bin/sh") },
                                                   arguments: ["-c", "sleep 1; exec cat"], timeout: .milliseconds(300))
    let save = #"{"cmd":6}"#
    let reply = try await transport.send(Data(save.utf8), replies: [6, 4])
    XCTAssertEqual(String(decoding: reply, as: UTF8.self), save)
    XCTAssertEqual(transport.run, 1, "the helper runs on")
    transport.stop()
  }

  /// A helper that quits, or doesn't answer in time, is "not answering"; no helper at all is its own answer.
  // not timing: a helper that quits never answers and one that sleeps answers nothing, however slow the Mac
  func testAHelperThatQuitsOrHangsIsNotAnswering() async {
    for path in ["/usr/bin/true", "/bin/sleep"] {
      let transport = ApplePasswordsProcessTransport(executable: { URL(fileURLWithPath: path) }, arguments: ["5"],
                                                     timeout: .milliseconds(300))
      do {
        _ = try await transport.send(Data(#"{"cmd":14}"#.utf8), replies: [14])
        XCTFail("\(path) answered")
      } catch {
        XCTAssertEqual(error as? ApplePasswordsHelperFailure, .notAnswering, path)
      }
      transport.stop()
    }
    let none = ApplePasswordsProcessTransport(executable: { nil })
    do {
      _ = try await none.send(Data("{}".utf8), replies: [14])
      XCTFail("answered without a helper")
    } catch {
      XCTAssertEqual(error as? ApplePasswordsHelperFailure, .noHelper)
    }
  }

  func testFramesSplitAcrossReads() async throws {
    let reader = FrameReader()
    var bytes = Data()
    for message in ["{\"a\":1}", "{\"b\":22}"] {
      bytes.append(contentsOf: withUnsafeBytes(of: UInt32(message.utf8.count).littleEndian) { Data($0) })
      bytes.append(Data(message.utf8))
    }
    for byte in bytes { reader.append(Data([byte])) }
    let far = ContinuousClock.now + .seconds(5)
    let first = try await reader.next(before: far), second = try await reader.next(before: far)
    XCTAssertEqual(first.map { String(decoding: $0, as: UTF8.self) }, "{\"a\":1}")
    XCTAssertEqual(second.map { String(decoding: $0, as: UTF8.self) }, "{\"b\":22}")
    reader.close()
    let closed = try await reader.next(before: far)
    XCTAssertNil(closed)
  }

  func testTheHelpersManifestNamesIt() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let manifest = folder.appendingPathComponent("m.json")
    try Data(#"{"name":"com.apple.passwordmanager","path":"/System/Helper.app/Contents/MacOS/Helper","type":"stdio"}"#.utf8)
      .write(to: manifest)
    XCTAssertEqual(ApplePasswordsProcessTransport.helper(manifest: manifest.path)?.path, "/System/Helper.app/Contents/MacOS/Helper")
    XCTAssertNil(ApplePasswordsProcessTransport.helper(manifest: folder.appendingPathComponent("none.json").path))
  }

  private func assertThrows(_ expected: ApplePasswordsClient.Failure, file: StaticString = #filePath, line: UInt = #line,
                            _ body: () async throws -> Void) async {
    do {
      try await body()
      XCTFail("no error, expected \(expected)", file: file, line: line)
    } catch {
      XCTAssertEqual(error as? ApplePasswordsClient.Failure, expected, file: file, line: line)
    }
  }
}

/// Apple's Passwords helper, as far as Dew's client sees it, written from the helper's side.
final class FakeAppleHelper: ApplePasswordsTransport, @unchecked Sendable {
  /// A 256-bit safe prime (2^256 - 36113, primitive root g = 5) for protocol, store and keeper tests: full SRP-6a
  /// framing and key exchange without Debug BigInt's ~5 s 3072-bit modexp on every test. 3072-bit RFC 5054 math stays
  /// covered by `ApplePasswordsSRPTests` and `ApplePasswordsClientTests.testPairsWithTheShownCodeAndReadsLogins`.
  static let fastGroup = ApplePasswordsSRP.Group(
    N: BigUInt("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF72EF", radix: 16)!,
    g: 5
  )
  private let lock = NSLock()
  private let code: String
  private(set) var logins: [String: [[String: Any]]]
  /// The save requests the helper got, decrypted.
  private(set) var saves: [[String: String]] = []
  var forgeHAMK = false
  /// Replies under another TID, with another key, or with this status instead of the real one.
  var replyTID: String?
  var replyKey: Data?
  var status: Int?
  /// Its `RequiresUserAuthenticationToFill`: Touch ID ready and Touch ID autofill on.
  var asksToFill = true
  /// Sites whose saves it answers OK and keeps nothing for (its panel's Not Now, or a site such as http://127.0.0.1).
  var keepsNothingFor: Set<String> = []
  /// Sites the person chose Never for: its "Passwords not saved" entry.
  var neverFor: Set<String> = []
  /// A save writes the login's `ModDate`; off, its entries carry no date.
  var givesDates = true
  private var clock = 0
  private(set) var sessionKey: Data?
  /// How many codes macOS would have shown.
  private(set) var offers = 0
  /// The run answering (a new value: the helper started again), and the encrypted requests it got.
  var run: Int? = 0
  private(set) var requests = 0
  private var tid = "", salt = Data(), b = BigUInt(), B = BigUInt(), v = BigUInt(), A = BigUInt()
  private let group: ApplePasswordsSRP.Group
  private var N: BigUInt { group.N }
  private var g: BigUInt { group.g }

  /// The person deleted the login in the Passwords app.
  func deleteLogin(host: String, username: String) {
    lock.withLock { logins[host]?.removeAll { $0["USR"] as? String == username } }
  }

  /// The person saved a login in the Passwords app.
  func addLogin(host: String, username: String, password: String) {
    lock.withLock { logins[host, default: []].append(["USR": username, "sites": [host], "PWD": password]) }
  }

  init(code: String, logins: [String: [[String: Any]]] = [:], group: ApplePasswordsSRP.Group = .rfc5054_3072) {
    self.code = code
    self.logins = logins
    self.group = group
  }

  private func H(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
  private func pad(_ n: BigUInt) -> Data { let d = n.serialize(); return Data(count: max(0, group.length - d.count)) + d }

  func send(_ message: Data, replies: Set<Int>) async throws -> Data {
    try lock.withLock { try answer(JSONSerialization.jsonObject(with: message) as! [String: Any]) }
  }

  private func answer(_ m: [String: Any]) throws -> Data {
    let cmd = m["cmd"] as! Int
    switch cmd {
    case 14:
      return try json(["cmd": 14, "payload": ["canFillOneTimeCodes": true, "shouldUseBase64": true,
                                              "operatingSystem": ["majorVersion": 27, "minorVersion": 2, "name": "macOS"]]])
    case 2:
      let msg = m["msg"] as! [String: Any]
      let pake = try JSONSerialization.jsonObject(with: Data(base64Encoded: msg["PAKE"] as! String)!) as! [String: Any]
      return try pake["MSG"] as! Int == 0 ? offer(pake) : check(pake)
    default:
      let payload = try JSONSerialization.jsonObject(with: Data((m["payload"] as! String).utf8)) as! [String: Any]
      let smsg = payload["SMSG"] as! [String: Any]
      let sealed = Data(base64Encoded: smsg["SDATA"] as! String)!
      requests += 1
      // Requests: ciphertext, tag, then the IV.
      let iv = sealed.suffix(16), body = sealed.dropLast(16)
      let key = SymmetricKey(data: sessionKey!.prefix(16))
      let plain = try AES.GCM.open(.init(nonce: .init(data: iv), ciphertext: body.dropLast(16), tag: body.suffix(16)), using: key)
      let request = try JSONSerialization.jsonObject(with: plain) as! [String: Any]
      var reply: [String: Any] = ["STATUS": 0]
      if cmd == 6 {
        // A "maybe add": a new login, or a new password for the site's saved login of that username (Apple's helper
        // asks "Update Password?" then).
        let fields = request.compactMapValues { $0 as? String }
        saves.append(fields)
        if keepsNothingFor.contains(fields["NURL"]!) { return try sealedReply(cmd: cmd, reply) }
        let host = fields["NURL"]!
        var entry: [String: Any] = ["USR": fields["NUSR"]!, "sites": [host], "PWD": fields["NPWD"]!]
        clock += 1
        if givesDates { entry["ModDate"] = "2026-12-17 10:00:\(clock)" }
        var site = logins[host] ?? []
        if let old = site.firstIndex(where: { $0["USR"] as? String == fields["NUSR"] }) {
          site[old] = entry
        } else {
          site.append(entry)
        }
        logins[host] = site
        return try sealedReply(cmd: cmd, reply)
      }
      let site = logins[request["URL"] as! String] ?? []
      if site.isEmpty { reply["STATUS"] = 3 }
      if cmd == 4 { reply["RequiresUserAuthenticationToFill"] = asksToFill }
      for (i, entry) in site.enumerated() {
        var e = entry
        if cmd == 4 { e["PWD"] = nil }
        if !givesDates { e["ModDate"] = nil }
        if cmd == 5, e["USR"] as? String != request["USR"] as? String { continue }
        reply["Entry_\(i)"] = e
      }
      if cmd == 4, neverFor.contains(request["URL"] as! String) {
        reply["STATUS"] = 0
        reply["Entry_\(site.count)"] = ["USR": "Passwords\u{a0}not\u{a0}saved", "sites": [request["URL"] as! String]]
      }
      return try sealedReply(cmd: cmd, reply)
    }
  }

  private func sealedReply(cmd: Int, _ reply: [String: Any]) throws -> Data {
      var reply = reply
      if let status { reply["STATUS"] = status }
      // Replies: the IV, then ciphertext and tag.
      let replyIV = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
      let box = try AES.GCM.seal(try json(reply), using: SymmetricKey(data: (replyKey ?? sessionKey!).prefix(16)),
                                 nonce: .init(data: replyIV))
      let out = replyIV + box.ciphertext + box.tag
      let smsgOut = try json(["TID": replyTID ?? tid, "SDATA": out.base64EncodedString()])
      return try json(["cmd": cmd, "payload": String(decoding: try json(["QID": "x", "SMSG": String(decoding: smsgOut, as: UTF8.self)]), as: UTF8.self)])
  }

  /// MSG 0 → MSG 1: B and the salt, and macOS would show the code.
  private func offer(_ pake: [String: Any]) throws -> Data {
    offers += 1
    tid = pake["TID"] as! String
    A = BigUInt(Data(base64Encoded: pake["A"] as! String)!)
    salt = Data((0..<16).map { _ in UInt8.random(in: 1...255) })
    let x = BigUInt(H(salt + H(Data("\(tid):\(code)".utf8))))
    v = g.power(x, modulus: N)
    b = BigUInt(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
    let k = BigUInt(H(N.serialize() + pad(g)))
    B = (k * v + g.power(b, modulus: N)) % N
    return try pakeReply(["TID": tid, "MSG": 1, "B": B.serialize().base64EncodedString(),
                          "s": salt.base64EncodedString(), "PROTO": 1, "VER": "1.0"])
  }

  /// MSG 2 → MSG 3: the helper's own M from the verifier; HAMK when they match, error 1 when not.
  private func check(_ pake: [String: Any]) throws -> Data {
    let u = BigUInt(H(pad(A) + pad(B)))
    let S = (A * v.power(u, modulus: N)).power(b, modulus: N)
    let K = BigUInt(H(S.serialize())).serialize()
    let xor = Data(zip(H(N.serialize()), H(pad(g))).map { $0 ^ $1 })
    let M = H(xor + H(Data(tid.utf8)) + BigUInt(salt).serialize() + A.serialize() + B.serialize() + K)
    guard Data(base64Encoded: pake["M"] as! String) == M else { return try pakeReply(["TID": tid, "MSG": 3, "ErrCode": 1]) }
    sessionKey = K
    let hamk = forgeHAMK ? Data(repeating: 0, count: 32) : H(A.serialize() + M + K)
    return try pakeReply(["TID": tid, "MSG": 3, "HAMK": hamk.base64EncodedString()])
  }

  private func pakeReply(_ pake: [String: Any]) throws -> Data {
    try json(["cmd": 2, "payload": ["QID": "m", "PAKE": try json(pake).base64EncodedString()]])
  }

  private func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
}
