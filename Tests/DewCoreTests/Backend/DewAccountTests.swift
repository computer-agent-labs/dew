import Security
import XCTest
@testable import DewCore

/// Sign-in flows (emailed code and link, Apple, Google), the check-in and log out against a fake Dew server.
@MainActor
final class DewAccountTests: XCTestCase {
  var transport: FakeDewTransport!
  var defaults: UserDefaults!
  private var suite: String!
  private var accounts: [DewAccount] = []

  override func setUp() async throws {
    transport = FakeDewTransport()
    suite = "dew-account-tests-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suite)
  }

  override func tearDown() async throws {
    for account in accounts { account.stop() }
    accounts.removeAll()
    defaults.removePersistentDomain(forName: suite)
  }

  func account(token: String? = nil, store: (any DewTokenStore)? = nil) -> DewAccount {
    let api = DewAPIClient(config: DewTestConfig.config, transport: transport)
    let account = DewAccount(api: api, tokenStore: store ?? MemoryDewTokenStore(token: token), defaults: defaults)
    accounts.append(account)
    return account
  }

  /// The server's answers for one account: sign-ins give `token`, the check-in the user (and `head`).
  func serve(token: String = "dew_session", name: String = "Ann", isNew: Bool = false, head: [String: Any]? = nil,
                     userFields: [String: Any] = [:]) {
    let user = DewTestConfig.user(email: "ann@x.com", name: name).merging(userFields) { $1 }
    let signIn: [String: Any] = ["token": token, "user": user, "isNew": isNew]
    transport.set("POST", "/v1/auth/email/start", .json(["sent": true, "expiresIn": 600], status: 202))
    transport.set("POST", "/v1/auth/email/verify", .json(signIn))
    transport.set("POST", "/v1/auth/email/link-info", .json(["email": "ann@x.com"]))
    transport.set("POST", "/v1/auth/apple", .json(signIn))
    transport.set("POST", "/v1/auth/google/code", .json(signIn))
    transport.set("POST", "/v1/auth/logout", Response204.value)
    transport.set("GET", "/v1/me", .json(DewTestConfig.me(user: user, head: head, used: 0.1)))
  }

  /// Setup on this Mac follows the server's flags: never finished, or finished with nothing synced,
  /// the whole setup; finished with a synced library, the short one; a server without the flags, as before them.
  func testSetupRouteFollowsTheServersFlags() async {
    let cases: [([String: Any], DewAccount.SetupRoute)] = [
      ([:], .serverWithoutFlag),
      (["setupFinished": false, "hasSyncedLibrary": false], .full),
      (["setupFinished": false, "hasSyncedLibrary": true], .full),
      (["setupFinished": true, "hasSyncedLibrary": false], .full),
      (["setupFinished": true, "hasSyncedLibrary": true], .short),
    ]
    for (fields, route) in cases {
      serve(userFields: fields)
      let a = account()
      XCTAssertNil(a.setupRoute, "signed out: none")
      await a.signIn(email: "ann@x.com")
      await a.submitCode("123456")
      XCTAssertEqual(a.setupRoute, route, "\(fields)")
      a.logOut(notifyServer: false)
    }
  }

  /// Finishing setup tells the server once; the profile keeps its answer (so a launch before the check-in knows it).
  func testFinishingSetupTellsTheServerOnce() async throws {
    serve(userFields: ["setupFinished": false, "hasSyncedLibrary": false])
    let finished = DewTestConfig.user(email: "ann@x.com", name: "Ann").merging(["setupFinished": true, "hasSyncedLibrary": false]) { $1 }
    transport.set("PATCH", "/v1/me", .json(["user": finished]))
    let a = account()
    await a.signIn(email: "ann@x.com")
    await a.submitCode("123456")
    a.finishedSetup()
    for _ in 0..<100 where a.profile?.setupFinished != true { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(transport.requests("PATCH", "/v1/me").first?.jsonBody as? [String: Bool], ["setupFinished": true])
    XCTAssertEqual(a.profile?.setupFinished, true)
    a.finishedSetup()
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(transport.requests("PATCH", "/v1/me").count, 1, "already finished: not again")
    let cached = try XCTUnwrap(defaults.data(forKey: DewAccount.profileDefaultsKey))
    XCTAssertEqual(try JSONDecoder().decode(DewAccount.Profile.self, from: cached).setupFinished, true, "kept on the cached profile")
  }

  /// The server's test-cohort flags ride on the profile and its cached copy, so a launch knows them before the check-in;
  /// a profile cached before flags says it doesn't know; an answer without them is a server that has none; signed out,
  /// the Mac has none.
  func testCohortFlagsAreKeptWithTheProfile() async throws {
    defaults.set(try JSONEncoder().encode(DewAccount.Profile(email: "ann@x.com")), forKey: DewAccount.profileDefaultsKey)
    XCTAssertNil(DewAccount.storedFlags(in: defaults), "cached before flags: not known")
    serve(userFields: ["flags": ["classic_sidebar", "some_new_flag"]])
    let a = account()
    await a.signIn(email: "ann@x.com")
    await a.submitCode("123456")
    XCTAssertEqual(a.profile?.has(.classicSidebar), true)
    XCTAssertEqual(DewAccount.storedFlags(in: defaults), ["classic_sidebar", "some_new_flag"])
    serve(userFields: ["flags": []])
    await a.checkIn()
    XCTAssertEqual(a.profile?.has(.classicSidebar), false, "taken out of the cohort")
    XCTAssertEqual(DewAccount.storedFlags(in: defaults), [])
    serve(userFields: ["flags": ["classic_sidebar"]])
    await a.checkIn()
    serve(userFields: [:])
    await a.checkIn()
    XCTAssertEqual(DewAccount.storedFlags(in: defaults), [], "an answer without flags: none, not unknown")
    serve(userFields: ["flags": ["classic_sidebar"]])
    await a.checkIn()
    a.logOut(notifyServer: false)
    XCTAssertEqual(DewAccount.storedFlags(in: defaults), [], "signed out: none")
  }

  /// The server's update channel reaches the app with the account, at sign-in and every check-in; an answer without it
  /// (a server from before) is none.
  func testTheServersUpdateChannelComesWithTheAccount() async {
    serve(userFields: ["updateChannel": "stable"])
    let a = account()
    var channels: [String?] = []
    a.onUserRefreshed = { user, _ in channels.append(user.updateChannel) }
    await a.signIn(email: "ann@x.com")
    await a.submitCode("123456")
    serve(userFields: ["updateChannel": "nightly"])
    await a.checkIn()
    serve(userFields: [:])
    await a.checkIn()
    XCTAssertEqual(Array(channels.suffix(3)), ["stable", "nightly", nil])
  }

  func testEmailCodeSignsIn() async {
    serve(head: DewTestConfig.head(version: 2))
    let store = MemoryDewTokenStore()
    let a = account(store: store)
    var refreshed: [(DewUser, Bool)] = []
    a.onUserRefreshed = { refreshed.append(($0, $1)) }
    await a.signIn(email: " ann@x.com ")
    XCTAssertEqual(a.signInStep, .waitingForCode(email: "ann@x.com"))
    XCTAssertEqual(transport.requests("POST", "/v1/auth/email/start").first?.jsonBody?["email"] as? String, "ann@x.com")
    XCTAssertFalse(a.isSignedIn)

    await a.submitCode("12 34 5")
    XCTAssertTrue(transport.requests("POST", "/v1/auth/email/verify").isEmpty, "five digits aren't a code")
    await a.submitCode("123-456")
    XCTAssertEqual(transport.requests("POST", "/v1/auth/email/verify").first?.jsonBody as? [String: String], ["email": "ann@x.com", "code": "123456"])
    XCTAssertTrue(a.isSignedIn)
    XCTAssertEqual(a.signInStep, .idle)
    XCTAssertEqual(store.load(), "dew_session")
    XCTAssertEqual(a.profile?.email, "ann@x.com")
    XCTAssertEqual(a.profile?.signInMethod, .email)
    XCTAssertEqual(a.dewAgentUsage?.used, 0.1)
    XCTAssertEqual(refreshed.count, 1)
    XCTAssertEqual(refreshed.first?.1, true, "after sign-in")
    XCTAssertFalse(a.isNewAccount)
  }

  func testPreloadedTokenSkipsDuplicateStoreReadAndReloadReadsFresh() {
    final class CountingStore: DewTokenStore, @unchecked Sendable {
      var token: String?
      var loads = 0
      init(_ token: String?) { self.token = token }
      func load() -> String? { loads += 1; return token }
      func save(_ token: String) { self.token = token }
      func delete() { token = nil }
    }
    let signedOutStore = CountingStore("dew_should_not_be_read")
    let signedOut = DewAccount(api: DewAPIClient(config: DewTestConfig.config, transport: transport),
                               tokenStore: signedOutStore, defaults: defaults, preloadedToken: .some(nil))
    XCTAssertEqual(signedOutStore.loads, 0, "preloaded nil skips Keychain/store load at launch")
    XCTAssertFalse(signedOut.isSignedIn)

    signedOut.reloadStoredSession()
    XCTAssertEqual(signedOutStore.loads, 1, "explicit reload always reads fresh from the store")
    XCTAssertTrue(signedOut.isSignedIn)

    let signedInStore = CountingStore("dew_disk")
    let signedIn = DewAccount(api: DewAPIClient(config: DewTestConfig.config, transport: transport),
                              tokenStore: signedInStore, defaults: defaults, preloadedToken: .some("dew_preloaded"))
    XCTAssertEqual(signedInStore.loads, 0, "preloaded token avoids duplicate Keychain IPC")
    XCTAssertEqual(signedIn.token, "dew_preloaded")
    XCTAssertTrue(signedIn.isSignedIn)
  }

  func testBackingOutWaitsForTheCodeBeingChecked() async {
    serve()
    let a = account()
    await a.signIn(email: "ann@x.com")
    let (held, release) = AsyncStream<Void>.makeStream()
    transport.gate = { key in
      guard key == "POST /v1/auth/email/verify" else { return }
      for await _ in held {}
    }
    let check = Task { await a.submitCode("123456") }
    while !a.isSubmittingCode { await Task.yield() }

    a.resetSignIn()
    await a.resendCode()
    XCTAssertEqual(a.signInStep, .waitingForCode(email: "ann@x.com"), "the code on screen is still being checked")
    XCTAssertEqual(transport.requests("POST", "/v1/auth/email/start").count, 1)

    release.finish()
    await check.value
    XCTAssertTrue(a.isSignedIn)
    XCTAssertEqual(a.profile?.email, "ann@x.com")
  }

  func testWrongCodeAndInvalidEmailSayPlainWords() async {
    serve()
    transport.set("POST", "/v1/auth/email/verify", .json(["error": ["code": "invalid_code", "message": "x"]], status: 401))
    let a = account()
    await a.signIn(email: "not an email")
    XCTAssertEqual(a.signInStep, .failed("Enter a valid email address."))
    XCTAssertTrue(transport.requests("POST", "/v1/auth/email/start").isEmpty)
    await a.signIn(email: "ann@x.com")
    await a.submitCode("000000")
    XCTAssertEqual(a.codeError, "That code isn't right, or it has expired. Check the email or ask for a new one.")
    XCTAssertEqual(a.signInStep, .waitingForCode(email: "ann@x.com"), "a typo keeps the code screen")
    XCTAssertFalse(a.isSignedIn)
    XCTAssertFalse(a.isSubmittingCode)
    // The same email's code still works, typed right.
    serve()
    await a.submitCode("123456")
    XCTAssertTrue(a.isSignedIn)
    XCTAssertNil(a.codeError)
  }

  func testResendAndTheServersRateLimit() async {
    serve()
    let a = account()
    await a.signIn(email: "ann@x.com")
    await a.resendCode()
    XCTAssertEqual(transport.requests("POST", "/v1/auth/email/start").count, 2)
    XCTAssertEqual(a.signInStep, .waitingForCode(email: "ann@x.com"))
    XCTAssertTrue(a.codeResent)
    transport.set("POST", "/v1/auth/email/start", .json(["error": ["code": "rate_limited", "message": "Too many sign-in emails."]], status: 429))
    await a.resendCode()
    XCTAssertEqual(a.codeError, "Too many tries. Wait a few minutes, then try again.")
    XCTAssertEqual(a.signInStep, .waitingForCode(email: "ann@x.com"), "the code already mailed can still be typed")
    XCTAssertFalse(a.codeResent)
    a.resetSignIn()
    XCTAssertNil(a.codeError, "another email starts clean")
  }

  func testANewAccountWithoutANameIsAskedOnceSignedIn() async {
    serve(name: "", isNew: true)
    transport.set("PATCH", "/v1/me", .json(["user": DewTestConfig.user(email: "ann@x.com", name: "Ann")]))
    let a = account()
    await a.signIn(email: "ann@x.com")
    await a.submitCode("123456")
    XCTAssertTrue(a.isSignedIn)
    XCTAssertEqual(a.signInStep, .askForName)
    XCTAssertTrue(a.isNewAccount, "the server said it's new")
    a.resetSignIn()
    XCTAssertEqual(a.signInStep, .askForName, "Cancel doesn't drop the question: Skip does")
    await a.continueSignIn(name: "  Ann ")
    XCTAssertEqual(transport.requests("PATCH", "/v1/me").first?.jsonBody as? [String: String], ["name": "Ann"])
    XCTAssertEqual(a.profile?.name, "Ann")
    XCTAssertEqual(a.signInStep, .idle)
    a.finishedSetup()
    XCTAssertFalse(a.isNewAccount)

    serve(name: "", isNew: true)
    let b = account()
    await b.signIn(email: "ann@x.com")
    await b.submitCode("123456")
    XCTAssertEqual(b.signInStep, .askForName)
    let before = transport.requests("PATCH", "/v1/me").count
    let mascot = MemberMascot.name(MemberMascot.key(for: "u_1"))
    transport.set("PATCH", "/v1/me", .json(["user": DewTestConfig.user(email: "ann@x.com", name: mascot)]))
    b.skipName()
    XCTAssertEqual(b.signInStep, .idle)
    XCTAssertTrue(b.isSignedIn)
    await b.mascotNameSave?.value
    XCTAssertEqual(transport.requests("PATCH", "/v1/me").count, before + 1)
    XCTAssertEqual(transport.requests("PATCH", "/v1/me").last?.jsonBody as? [String: String], ["name": mascot],
                   "Skip names the account after its mascot")
    XCTAssertEqual(b.profile?.name, mascot)
  }

  /// The name step stays up while the name saves (the welcome window's card is held only for it), and a failure is said
  /// under the field, where it can be tried again or skipped.
  func testANameThatCantBeSavedKeepsTheQuestion() async {
    serve(name: "", isNew: true)
    let a = account()
    var settled = 0
    a.onSignInSettled = { settled += 1 }
    await a.signIn(email: "ann@x.com")
    await a.submitCode("123456")
    XCTAssertEqual(a.signInStep, .askForName)
    let held = HeldCheckIn()
    transport.set("PATCH", "/v1/me", .json(["error": ["code": "server", "message": "Down."]], status: 503))
    transport.gate = { key in if key == "PATCH /v1/me" { await held.gate("GET /v1/me") } }
    let save = Task { await a.continueSignIn(name: "Ann") }
    for _ in 0..<200 where !held.isHolding { try? await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(a.signInStep, .askForName, "still the name step while it saves")
    XCTAssertTrue(a.isSavingName)
    held.release()
    await save.value
    XCTAssertEqual(a.signInStep, .askForName)
    XCTAssertFalse(a.isSavingName)
    XCTAssertEqual(a.nameError, "Dew is having trouble right now. Please try again in a few minutes.")
    XCTAssertEqual(settled, 0)
    transport.set("PATCH", "/v1/me", .json(["user": DewTestConfig.user(email: "ann@x.com", name: "Ann")]))
    await a.continueSignIn(name: "Ann")
    XCTAssertEqual(a.signInStep, .idle)
    XCTAssertNil(a.nameError)
    XCTAssertEqual(a.profile?.name, "Ann")
    XCTAssertEqual(settled, 1)
  }

  /// A name save that failed, then a session that ended without Skip: the next account's name step starts clean.
  func testANameErrorDoesntOutliveItsSession() async {
    serve(name: "", isNew: true)
    transport.set("PATCH", "/v1/me", .json(["error": ["code": "server", "message": "Down."]], status: 503))
    let a = account()
    await a.signIn(email: "ann@x.com")
    await a.submitCode("123456")
    await a.continueSignIn(name: "Ann")
    XCTAssertNotNil(a.nameError)
    a.logOut(reason: "Your Dew session ended. Sign in again.", notifyServer: false)
    XCTAssertNil(a.nameError, "gone with the session")
    await a.signIn(email: "ann@x.com")
    await a.submitCode("123456")
    XCTAssertEqual(a.signInStep, .askForName)
    XCTAssertNil(a.nameError, "the next name step starts clean")
  }

  func testTheSameLinkTwiceIsHandledOnce() async {
    serve()
    let a = account()
    let link = DewMagicLink(token: "LINK")
    async let first = a.completeMagicLink(link)
    async let second = a.completeMagicLink(link)
    let results = await [first, second]
    XCTAssertTrue(results.contains(true))
    XCTAssertEqual(transport.requests("POST", "/v1/auth/email/verify").count, 1)
    XCTAssertEqual(transport.requests("POST", "/v1/auth/email/verify").first?.jsonBody as? [String: String], ["linkToken": "LINK"])
    XCTAssertEqual(a.signInStep, .idle)
    a.logOut()
    let replay = await a.completeMagicLink(link)
    XCTAssertFalse(replay, "a replay of a link just used (after logging out) is ignored")
    XCTAssertEqual(transport.requests("POST", "/v1/auth/email/verify").count, 1)
    XCTAssertEqual(a.signInStep, .idle, "and doesn't show an error")
  }

  func testLinksFromPagesAreConfirmedFirst() async {
    serve()
    let store = MemoryDewTokenStore()
    let a = account(store: store)
    let link = DewMagicLink(token: "PAGE-LINK")
    let signedIn = await a.completeMagicLink(link, confirm: true)
    XCTAssertFalse(signedIn)
    XCTAssertEqual(a.signInStep, .confirmLink(email: "ann@x.com", link: link))
    XCTAssertEqual(transport.requests("POST", "/v1/auth/email/link-info").first?.jsonBody as? [String: String], ["linkToken": "PAGE-LINK"])
    XCTAssertTrue(transport.requests("POST", "/v1/auth/email/verify").isEmpty, "the link isn't used before the user confirms")
    XCTAssertFalse(a.isSignedIn)
    XCTAssertNil(store.load())
    let other = DewMagicLink(token: "PAGE-LINK-OTHER")
    await a.completeMagicLink(other, confirm: true)
    XCTAssertEqual(a.signInStep, .confirmLink(email: "ann@x.com", link: link), "one question at a time")
    a.resetSignIn()
    XCTAssertEqual(a.signInStep, .idle, "Cancel drops the pending link")
    await a.completeMagicLink(other, confirm: true)
    XCTAssertEqual(a.signInStep, .idle, "no new question for a minute after the user declined one")
    let pastedOK = await a.completeMagicLink(DewMagicLink(token: "PASTED"))
    XCTAssertTrue(pastedOK, "a link the user pasted still signs in")
    a.logOut()
    // Still within that minute: a sign-in the person starts asks for its own link again.
    await a.signIn(email: "ann@x.com")
    let own = DewMagicLink(token: "OWN-LINK")
    await a.completeMagicLink(own, confirm: true)
    XCTAssertEqual(a.signInStep, .confirmLink(email: "ann@x.com", link: own), "the link the person asked for asks")
    a.resetSignIn()

    let a2 = account(store: store)
    await a2.completeMagicLink(DewMagicLink(token: "PAGE-LINK-2"), confirm: true)
    let confirmed = await a2.confirmPendingLink()
    XCTAssertTrue(confirmed)
    XCTAssertTrue(a2.isSignedIn)
    XCTAssertEqual(transport.requests("POST", "/v1/auth/email/verify").last?.jsonBody as? [String: String], ["linkToken": "PAGE-LINK-2"])
    XCTAssertEqual(store.load(), "dew_session")
  }

  func testAUsedLinkSaysSo() async {
    serve()
    transport.set("POST", "/v1/auth/email/verify", .json(["error": ["code": "invalid_code", "message": "x"]], status: 401))
    let a = account()
    let ok = await a.completeMagicLink(DewMagicLink(token: "OLD"))
    XCTAssertFalse(ok)
    XCTAssertEqual(a.signInStep, .failed("This sign-in link has expired or was already used. Ask for a new one."))
  }

  func testAppleAndGoogleSendTheirAnswers() async {
    serve()
    let a = account()
    await a.signInWithApple(idToken: "apple.jwt.sig", nonce: "raw-nonce", name: "Ann Apple")
    XCTAssertTrue(a.isSignedIn)
    XCTAssertEqual(a.profile?.signInMethod, .apple)
    XCTAssertEqual(transport.requests("POST", "/v1/auth/apple").first?.jsonBody as? [String: String],
                   ["idToken": "apple.jwt.sig", "nonce": "raw-nonce", "name": "Ann Apple"])
    a.logOut()
    await a.signInWithGoogle(GoogleSignIn.Grant(code: "4/0Ab+c", verifier: "the-verifier", nonce: "raw-google-nonce"))
    XCTAssertTrue(a.isSignedIn)
    XCTAssertEqual(a.profile?.signInMethod, .google)
    XCTAssertEqual(transport.requests("POST", "/v1/auth/google/code").first?.jsonBody as? [String: String],
                   ["code": "4/0Ab+c", "codeVerifier": "the-verifier", "nonce": "raw-google-nonce"], "the server exchanges Google's code")

    transport.set("POST", "/v1/auth/google/code", .json(["error": ["code": "email_unverified",
                                                              "message": "An account with this email already exists. Sign in with email, then connect this provider."]],
                                                    status: 409))
    a.logOut()
    await a.signInWithGoogle(GoogleSignIn.Grant(code: "x", verifier: "v", nonce: "n"))
    XCTAssertEqual(a.signInStep, .failed("An account with this email already exists. Sign in with email, then connect this provider."),
                   "the server's words, when it has some")
    a.reportSignInFailure(DewAPIError.invalidInput("Google sign-in was cancelled."))
    XCTAssertEqual(a.signInStep, .idle, "cancelling isn't a failure")
  }

  func testSigningInAsSomeoneElseEndsThePreviousSession() async {
    serve(token: "dew_second")
    let a = account(token: "dew_first")
    await a.signInWithGoogle(GoogleSignIn.Grant(code: "g", verifier: "v", nonce: "n"))
    XCTAssertEqual(a.token, "dew_second")
    for _ in 0..<50 where transport.requests("POST", "/v1/auth/logout").isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(transport.requests("POST", "/v1/auth/logout").first?.value(forHTTPHeaderField: "Authorization"), "Bearer dew_first")
  }

  func testCheckInLogsOutWhenTheTokenIsRefused() async {
    serve()
    transport.set("GET", "/v1/me", .json(["error": ["code": "unauthorized", "message": "Sign in again."]], status: 401))
    let a = account(token: "dew_t")
    var signedOut = 0
    a.onSignedOut = { signedOut += 1 }
    await a.checkIn()
    XCTAssertFalse(a.isSignedIn)
    XCTAssertEqual(a.signedOutReason, "Your Dew session ended. Sign in again.")
    XCTAssertEqual(signedOut, 1)
    XCTAssertTrue(transport.requests("POST", "/v1/auth/logout").isEmpty, "the server already ended it")
  }

  /// Holds the first `GET /v1/me` until `release()`; later ones answer at once.
  private final class HeldCheckIn: @unchecked Sendable {
    private let lock = NSLock()
    private var held = false
    private var released = false
    func gate(_ key: String) async {
      guard key == "GET /v1/me", lock.withLock({ () -> Bool in defer { held = true }; return !held }) else { return }
      while !lock.withLock({ released }) { try? await Task.sleep(for: .milliseconds(5)) }
    }
    var isHolding: Bool { lock.withLock { held && !released } }
    func release() { lock.withLock { released = true } }
  }

  /// A sign-in ends the session before it on the server, so a check-in of that session still on its way answers 401:
  /// that answer is about the old session, and the new one (its token stored) stays.
  func testACheckInOfTheSessionBeforeASignInNeverSignsTheNewOneOut() async {
    serve(token: "dew_second")
    transport.set("GET", "/v1/me", .json(["error": ["code": "unauthorized", "message": "Sign in again."]], status: 401))
    let held = HeldCheckIn()
    transport.gate = { await held.gate($0) }
    let store = MemoryDewTokenStore(token: "dew_first")
    let a = account(store: store)
    let checkIn = Task { await a.checkIn() }
    for _ in 0..<200 where !held.isHolding { try? await Task.sleep(for: .milliseconds(5)) }
    await a.signInWithGoogle(GoogleSignIn.Grant(code: "g", verifier: "v", nonce: "n"))
    XCTAssertEqual(a.token, "dew_second")
    held.release()
    await checkIn.value
    XCTAssertTrue(a.isSignedIn)
    XCTAssertEqual(a.token, "dew_second")
    XCTAssertEqual(store.load(), "dew_second", "the new session stays stored")
    XCTAssertNil(a.signedOutReason)
  }

  /// Another account's data opened meanwhile (`stop()`): the stopped account's late 401 leaves the Mac's stored session
  /// (by then the next account's) alone.
  func testAStoppedAccountsLateCheckInLeavesTheStoredSession() async {
    serve()
    transport.set("GET", "/v1/me", .json(["error": ["code": "unauthorized", "message": "Sign in again."]], status: 401))
    let held = HeldCheckIn()
    transport.gate = { await held.gate($0) }
    let store = MemoryDewTokenStore(token: "dew_t")
    let a = account(store: store)
    let checkIn = Task { await a.checkIn() }
    for _ in 0..<200 where !held.isHolding { try? await Task.sleep(for: .milliseconds(5)) }
    a.stop()
    try? store.save("dew_next")
    held.release()
    await checkIn.value
    XCTAssertEqual(store.load(), "dew_next")
    XCTAssertNil(a.signedOutReason)
  }

  func testCheckInKeepsTheSessionOnNetworkErrorsAndAsksForAMissingName() async {
    let a = account(token: "dew_t")
    await a.checkIn()   // no routes: 404
    XCTAssertTrue(a.isSignedIn)
    XCTAssertNotNil(a.lastError)
    serve(name: "")
    var asked = 0
    a.onMissingName = { asked += 1 }
    await a.checkIn()
    XCTAssertNil(a.lastError)
    XCTAssertEqual(asked, 1)
    XCTAssertEqual(a.profile?.email, "ann@x.com")
    XCTAssertEqual(a.profile?.createdAt, Date(timeIntervalSince1970: 1_790_000_000))
  }

  // MARK: Tokens that aren't Dew's

  /// A token in the store that isn't a Dew session: signed out, never sent, and a sign-in replaces it.
  func testAStoredTokenThatIsntDewsIsSignedOut() async {
    defaults.set(try? JSONEncoder().encode(DewAccount.Profile(email: "ann@x.com", name: "Ann")), forKey: DewAccount.profileDefaultsKey)
    let store = MemoryDewTokenStore(token: "older-token")
    let a = account(store: store)
    XCTAssertFalse(a.isSignedIn)
    XCTAssertNil(a.token)
    XCTAssertNil(a.profile, "the cached profile isn't shown without a Dew session")
    a.start()
    await a.checkIn()
    let dewAgent = await a.authorizeDewAgent()
    XCTAssertEqual(dewAgent, .signedOut)
    XCTAssertTrue(transport.requests.isEmpty, "nothing is sent with it")

    serve(token: "dew_session")
    await a.signIn(email: "ann@x.com")
    await a.submitCode("123456")
    XCTAssertEqual(a.token, "dew_session")
    XCTAssertEqual(store.load(), "dew_session")
  }

  /// A Mac on 0.0.42 (2026-11-04): a token that isn't a Dew session was in another copy of Dew's login-keychain item,
  /// which this build can read but not delete. The save answered -25299, and the Keychain error signed the person out.
  func testATokenInAnotherAppsItemNeverBlocksASignIn() async throws {
    serve(token: "dew_session")
    let keychain = FakeKeychain()
    keychain.entitled = false
    keychain.foreignAccounts = ["com.dewbrowser.macos"]
    keychain.seed([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: KeychainDewTokenStore.service,
                   kSecAttrAccount as String: "com.dewbrowser.macos", kSecValueData as String: Data("older-token".utf8)], login: true)
    let launch = { self.account(store: KeychainDewTokenStore(profileKey: "com.dewbrowser.macos", keychain: keychain)) }

    let a = launch()
    XCTAssertFalse(a.isSignedIn, "the other app's token isn't a Dew session")
    await a.signIn(email: "ann@x.com")
    await a.submitCode("123456")
    XCTAssertEqual(a.token, "dew_session")
    XCTAssertTrue(a.isSignedIn)
    XCTAssertNil(a.signedOutReason)

    let relaunched = launch()
    XCTAssertEqual(relaunched.token, "dew_session", "the next launch keeps the Dew session")
    relaunched.logOut()
    let afterLogOut = launch()
    XCTAssertFalse(afterLogOut.isSignedIn, "a Log out sticks")
  }

  /// A sign-in method Dew doesn't have, stored with the profile or among `/v1/me`'s providers, reads as none.
  func testAnUnknownSignInMethodReadsAsNone() async throws {
    let stored = #"{"userID":"dew_user_1","email":"ann@x.com","name":"Ann","signInMethod":"retired","providers":["retired","google"]}"#
    let profile = try JSONDecoder().decode(DewAccount.Profile.self, from: Data(stored.utf8))
    XCTAssertNil(profile.signInMethod)
    XCTAssertEqual(profile.providers, [.google])
    defaults.set(Data(stored.utf8), forKey: DewAccount.profileDefaultsKey)
    let user = DewTestConfig.user(id: "dew_user_1", email: "ann@x.com", name: "Ann", providers: ["email", "retired"])
    transport.set("GET", "/v1/me", .json(DewTestConfig.me(user: user)))
    let a = account(token: "dew_moved")
    await a.checkIn()
    XCTAssertTrue(a.isSignedIn)
    XCTAssertNil(a.profile?.signInMethod)
    XCTAssertEqual(a.profile?.providers, [.email])
  }

  func testCachedProfilesFromOlderBuildsStillDecode() throws {
    let old = #"{"userID":"8A1F7C1E-6A8B-4F2B-9C1D-0E8F2B3A4C5D","email":"ann@x.com","name":"Ann","plan":"Pro","status":"Onboarded","isPaying":true}"#
    let profile = try JSONDecoder().decode(DewAccount.Profile.self, from: Data(old.utf8))
    XCTAssertEqual(profile.userID, "8A1F7C1E-6A8B-4F2B-9C1D-0E8F2B3A4C5D")
    XCTAssertEqual(profile.name, "Ann")
    XCTAssertEqual(profile.accountMarks, ["isPaying": true], "a yes/no it has no field for is kept as it came")
    let again = try JSONDecoder().decode(DewAccount.Profile.self, from: JSONEncoder().encode(profile))
    XCTAssertEqual(again, profile, "and stored again as it came")
  }

  func testDewAgentNeedsOnlyAnAccount() async {
    let a = account()
    let signedOut = await a.authorizeDewAgent()
    XCTAssertEqual(signedOut, .signedOut)
    let b = account(token: "dew_t")
    let allowed = await b.authorizeDewAgent()
    XCTAssertEqual(allowed, .allowed)
    XCTAssertTrue(transport.requests.isEmpty, "no quota round trip: the server keeps the budget")
  }

  func testSetAsProfilePhotoPatchesTheAccountAndKeepsIt() async throws {
    serve()
    let photo = URL(string: "https://i.com/me.png")!
    transport.set("PATCH", "/v1/me", .json(["user": DewTestConfig.user(email: "ann@x.com", picture: photo.absoluteString)]))
    let a = account(token: "dew_t")
    await a.checkIn()
    try await a.updateProfilePicture(photo)
    XCTAssertEqual(transport.requests("PATCH", "/v1/me").first?.jsonBody as? [String: String], ["pictureUrl": "https://i.com/me.png"])
    XCTAssertEqual(a.profile?.profileURL, photo)
    XCTAssertEqual(account(token: "dew_t").profile?.profileURL, photo, "kept for the next launch")
    do {
      try await a.updateProfilePicture(URL(string: "http://i.com/me.png")!)
      XCTFail("http pictures are refused")
    } catch {}
    a.logOut()
    do {
      try await a.updateProfilePicture(photo)
      XCTFail("signed out")
    } catch {}
    XCTAssertEqual(transport.requests("PATCH", "/v1/me").count, 1)
  }

  func testLogOutEndsTheSessionOnTheServerAndKeepsNothing() async {
    serve()
    let a = account(token: "dew_t")
    await a.checkIn()
    a.logOut()
    XCTAssertNil(a.profile)
    XCTAssertNil(a.token)
    XCTAssertNil(a.dewAgentUsage)
    XCTAssertNil(defaults.data(forKey: DewAccount.profileDefaultsKey))
    for _ in 0..<50 where transport.requests("POST", "/v1/auth/logout").isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(transport.requests("POST", "/v1/auth/logout").first?.value(forHTTPHeaderField: "Authorization"), "Bearer dew_t")
  }

  /// Settings › Account › Delete account: `DELETE /v1/me` with the session, then signed out here with nothing kept (the
  /// server already ended the session, so no log-out call).
  func testDeleteAccountDeletesOnTheServerThenSignsOut() async throws {
    serve()
    transport.set("DELETE", "/v1/me", Response204.value)
    let a = account(token: "dew_t")
    await a.checkIn()
    XCTAssertTrue(a.isSignedIn)
    try await a.deleteAccount()
    XCTAssertEqual(transport.requests("DELETE", "/v1/me").first?.value(forHTTPHeaderField: "Authorization"), "Bearer dew_t")
    XCTAssertFalse(a.isSignedIn)
    XCTAssertFalse(a.isDeletingAccount)
    XCTAssertNil(a.profile)
    XCTAssertNil(a.token)
    XCTAssertNil(a.signedOutReason)
    XCTAssertNil(defaults.data(forKey: DewAccount.profileDefaultsKey))
    try? await Task.sleep(for: .milliseconds(50))
    XCTAssertTrue(transport.requests("POST", "/v1/auth/logout").isEmpty)
  }

  /// A delete the server refuses changes nothing here: still signed in, the server's words thrown.
  func testDeleteAccountThatFailsStaysSignedIn() async {
    serve()
    transport.set("DELETE", "/v1/me", .json(["error": ["code": "server", "message": "Down."]], status: 503))
    let a = account(token: "dew_t")
    await a.checkIn()
    do {
      try await a.deleteAccount()
      XCTFail("expected the delete to fail")
    } catch {
      XCTAssertEqual(DewAccount.message(error), "Down.")
    }
    XCTAssertTrue(a.isSignedIn)
    XCTAssertFalse(a.isDeletingAccount)
    XCTAssertEqual(a.token, "dew_t")
    XCTAssertNotNil(a.profile)
  }

  /// Signed out there's nothing to delete, and nothing is sent.
  func testDeleteAccountSignedOutSendsNothing() async {
    let a = account()
    do {
      try await a.deleteAccount()
      XCTFail("expected notSignedIn")
    } catch {}
    XCTAssertTrue(transport.requests("DELETE", "/v1/me").isEmpty)
  }

  func testAvatarHashAndInitialSymbol() {
    // `strHash`: a djb2 variant with 127 and a 56-bit mask.
    var expected = UInt64(5381)
    for byte in "ann@x.com".utf8 { expected = 127 * (expected & 0x00ff_ffff_ffff_ffff) + UInt64(byte) }
    XCTAssertEqual(DewAccount.Profile.strHash("ann@x.com"), Int(expected))
    XCTAssertEqual(DewAccount.Profile(email: "ann@x.com", name: "Zed").initialSymbol, "z.circle.fill")
    XCTAssertEqual(DewAccount.Profile(email: "7@x.com", name: "").initialSymbol, "person.circle.fill")
  }
}
