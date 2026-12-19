import CryptoKit
import Security
import XCTest
@testable import DewCore

/// Dew's passkey authenticator, store and engine calls (docs/passkeys-dew-store.md). What a page gets is checked by
/// decoding it here independently (CBOR read back, the COSE key rebuilt into a CryptoKit key, the signature verified),
/// not by re-running the encoder.
final class PasskeyAuthenticatorTests: XCTestCase {
  let rp = "github.com"
  let clientHash = Data(SHA256.hash(data: Data("clientDataJSON".utf8)))
  let user = Data([1, 2, 3, 4])

  func makeRequest(algorithms: [Int] = [-8, -7, -257], exclude: [Data] = [], user: Data? = nil) -> PasskeyAuthenticator.MakeRequest {
    .init(rpID: rp, clientDataHash: clientHash, userHandle: user ?? self.user, userName: "octocat", displayName: "The Octocat",
          algorithms: algorithms, excludeList: exclude)
  }

  // MARK: CBOR (RFC 8949 Appendix A)

  func testCBORKnownAnswers() throws {
    let rows: [(CBOR, String)] = [
      (.int(0), "00"), (.int(23), "17"), (.int(24), "1818"), (.int(1000), "1903e8"), (.int(1_000_000), "1a000f4240"),
      (.int(-1), "20"), (.int(-1000), "3903e7"), (.bytes(Data([1, 2, 3, 4])), "4401020304"), (.text("IETF"), "6449455446"),
      (.array([.int(1), .int(2), .int(3)]), "83010203"),
      // Canonical order regardless of how the map is written: shorter keys first, then bytewise.
      (.map([(.int(3), .int(4)), (.int(1), .int(2))]), "a201020304"),
      (.map([(.text("authData"), .int(0)), (.text("fmt"), .int(0)), (.text("attStmt"), .int(0))]),
       "a363666d74006761747453746d7400686175746844617461" + "00"),
    ]
    for (value, hex) in rows {
      XCTAssertEqual(value.encoded.map { String(format: "%02x", $0) }.joined(), hex)
      XCTAssertEqual(try CBOR.decode(value.encoded), value)
    }
    XCTAssertEqual(Data(base64URLEncoded: "AQID-_8"), Data([1, 2, 3, 0xFB, 0xFF]))
    XCTAssertEqual(Data([1, 2, 3, 0xFB, 0xFF]).base64URLEncoded, "AQID-_8")
  }

  // MARK: Create

  func testCreateMakesAVerifiableNoneAttestation() throws {
    let store = InMemoryPasskeyStore(syncsNewItems: true)
    let created = try PasskeyAuthenticator(store: store).makeCredential(makeRequest(), userVerified: true)

    let object = try CBOR.decode(created.attestationObject)
    XCTAssertEqual(object[.text("fmt")], .text("none"))
    XCTAssertEqual(object[.text("attStmt")], .map([]))
    let authData = try XCTUnwrap(object[.text("authData")]?.dataValue)
    XCTAssertEqual(authData, created.authenticatorData)

    XCTAssertEqual(authData.prefix(32), Data(SHA256.hash(data: Data(rp.utf8))))
    // UP, UV, BE, BS, AT.
    XCTAssertEqual(authData[32], 0x01 | 0x04 | 0x08 | 0x10 | 0x40)
    XCTAssertEqual(Array(authData[33..<37]), [0, 0, 0, 0])
    XCTAssertEqual(UUID(uuid: authData[37..<53].withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }), PasskeyAuthenticator.aaguid)
    let idLength = Int(authData[53]) << 8 | Int(authData[54])
    XCTAssertEqual(idLength, 16)
    let credentialID = authData[55..<(55 + idLength)]
    XCTAssertEqual(Data(credentialID), created.passkey.credentialID)
    var index = 55 + idLength
    let cose = try CBOR.read(authData, &index)
    XCTAssertEqual(index, authData.endIndex, "nothing after the key (no extensions)")
    XCTAssertEqual(cose[.int(1)], .int(2))
    XCTAssertEqual(cose[.int(3)], .int(-7))
    XCTAssertEqual(cose[.int(-1)], .int(1))
    let x = try XCTUnwrap(cose[.int(-2)]?.dataValue), y = try XCTUnwrap(cose[.int(-3)]?.dataValue)
    let publicKey = try P256.Signing.PublicKey(x963Representation: Data([4]) + x + y)

    // The key that signs a sign-in is the one the site got at create.
    let assertion = try XCTUnwrap(PasskeyAuthenticator(store: store).getAssertion(.init(rpID: rp, clientDataHash: clientHash),
                                                                                 userVerified: true).first)
    let signature = try P256.Signing.ECDSASignature(derRepresentation: assertion.signature)
    XCTAssertTrue(publicKey.isValidSignature(signature, for: assertion.authenticatorData + clientHash))
    XCTAssertFalse(publicKey.isValidSignature(signature, for: assertion.authenticatorData + Data(repeating: 0, count: 32)))
    // No attested credential data on a sign-in; UP, UV, BE, BS.
    XCTAssertEqual(assertion.authenticatorData.count, 37)
    XCTAssertEqual(assertion.authenticatorData[32], 0x01 | 0x04 | 0x08 | 0x10)
    XCTAssertEqual(assertion.passkey.userHandle, user)
  }

  /// BE always (eligible: the item can sync), BS only while it does, UV only after Touch ID.
  func testFlagsFollowSyncAndVerification() throws {
    let rows: [(sync: Bool, uv: Bool, flags: UInt8)] = [
      (false, true, 0x01 | 0x04 | 0x08), (true, false, 0x01 | 0x08 | 0x10), (false, false, 0x01 | 0x08),
    ]
    for row in rows {
      let store = InMemoryPasskeyStore(syncsNewItems: row.sync)
      let auth = PasskeyAuthenticator(store: store)
      let created = try auth.makeCredential(makeRequest(), userVerified: row.uv)
      XCTAssertEqual(created.authenticatorData[32], row.flags | 0x40, "create \(row)")
      XCTAssertEqual(try auth.getAssertion(.init(rpID: rp, clientDataHash: clientHash), userVerified: row.uv)[0].authenticatorData[32],
                     row.flags, "get \(row)")
    }
  }

  func testCreateRules() throws {
    let store = InMemoryPasskeyStore()
    let auth = PasskeyAuthenticator(store: store)
    XCTAssertThrowsError(try auth.makeCredential(makeRequest(algorithms: [-8, -257]), userVerified: true)) {
      XCTAssertEqual($0 as? PasskeyAuthenticator.Failure, .noCommonAlgorithm)
    }
    let first = try auth.makeCredential(makeRequest(), userVerified: true).passkey
    // excludeCredentials naming one of Dew's passkeys for the site.
    XCTAssertThrowsError(try auth.makeCredential(makeRequest(exclude: [Data([9]), first.credentialID]), userVerified: true)) {
      XCTAssertEqual($0 as? PasskeyAuthenticator.Failure, .excluded)
    }
    // An exclude list of someone else's credentials doesn't stop it; the same user.id replaces the old passkey.
    let second = try auth.makeCredential(makeRequest(exclude: [Data([9])]), userVerified: true).passkey
    XCTAssertEqual(try store.passkeys().map(\.credentialID), [second.credentialID])
    // Another account on the site is kept beside it.
    _ = try auth.makeCredential(makeRequest(user: Data([7])), userVerified: true)
    XCTAssertEqual(try store.passkeys(rpID: "GitHub.com").count, 2)
    // Signed out with logins kept per account: nothing is saved.
    XCTAssertThrowsError(try PasskeyAuthenticator(store: InMemoryPasskeyStore(canSave: false)).makeCredential(makeRequest(), userVerified: true)) {
      XCTAssertEqual($0 as? PasskeyAuthenticator.Failure, .noAccount)
    }
  }

  func testAllowListsAndRelyingParties() throws {
    let store = InMemoryPasskeyStore()
    let auth = PasskeyAuthenticator(store: store)
    let a = try auth.makeCredential(makeRequest(), userVerified: true).passkey
    let b = try auth.makeCredential(makeRequest(user: Data([7])), userVerified: true).passkey
    // A passkey is the rpId's it was made for: not a subdomain's, not a parent's.
    for other in ["gist.github.com", "hub.com", "github.co"] {
      XCTAssertThrowsError(try auth.getAssertion(.init(rpID: other, clientDataHash: clientHash), userVerified: true)) {
        XCTAssertEqual($0 as? PasskeyAuthenticator.Failure, .notRecognized, other)
      }
    }
    XCTAssertEqual(Set(try auth.getAssertion(.init(rpID: rp, clientDataHash: clientHash), userVerified: true).map(\.passkey.credentialID)),
                   [a.credentialID, b.credentialID])
    XCTAssertEqual(try auth.getAssertion(.init(rpID: rp, clientDataHash: clientHash, allowList: [Data([5]), b.credentialID]),
                                         userVerified: true).map(\.passkey.credentialID), [b.credentialID])
    XCTAssertThrowsError(try auth.getAssertion(.init(rpID: rp, clientDataHash: clientHash, allowList: [Data([5])]), userVerified: true))
  }

  // MARK: Engine calls

  /// The site's account name in macOS's Touch ID sheet: plain words on one line, whatever the site gave.
  @MainActor
  func testTheSheetNamesTheAccountAsPlainWords() {
    XCTAssertEqual(PasskeyService.sheetName("octocat@example.com"), "octocat@example.com")
    XCTAssertEqual(PasskeyService.sheetName("ana\n\nApprove the payment"), "ana Approve the payment", "no new lines")
    XCTAssertEqual(PasskeyService.sheetName("\u{202E}moc.elgoog\u{202C} ana"), "moc.elgoog ana", "no direction overrides")
    XCTAssertNil(PasskeyService.sheetName(" \t\u{200B} "), "nothing left: the sheet names no account")
    XCTAssertEqual(PasskeyService.sheetName(String(repeating: "a", count: 80))?.count, 64)
  }

  @MainActor
  func testServiceAsksBeforeEveryUseAndAnswersTheEngine() async throws {
    let store = InMemoryPasskeyStore()
    let verifier = CountingVerifier()
    let service = PasskeyService(authenticator: PasskeyAuthenticator(store: store), verifier: verifier)
    var answered: [String] = []
    service.onAnswer = { rp, browser, status in answered.append("\(rp) \(browser?.rawValue ?? 0) \(status.rawValue)") }
    let make: [String: Any] = ["rpId": rp, "clientDataHash": clientHash.base64URLEncoded, "algorithms": [-7], "uv": "preferred",
                               "user": ["id": user.base64URLEncoded, "name": "octocat", "displayName": "The Octocat"]]
    var answer = try json(await service.handle(kind: "make", json: JSONSerialization.data(withJSONObject: make)))
    XCTAssertEqual(answer["status"] as? String, "ok")
    XCTAssertEqual(verifier.reasons, ["save a passkey for github.com"])
    // The asking page and the site go with the question: Dew's card for that page asks in itself.
    XCTAssertEqual(verifier.asked.last, PasskeyVerification(reason: "save a passkey for github.com", rpID: rp, browser: nil, isCreate: true,
                                                            account: "octocat"))
    let id = try XCTUnwrap(answer["credentialId"] as? String)
    XCTAssertNotNil(Data(base64URLEncoded: answer["attestationObject"] as? String ?? ""))

    answer = try json(await service.handle(kind: "list", json: JSONSerialization.data(withJSONObject: ["rpId": rp])))
    let listed = try XCTUnwrap((answer["passkeys"] as? [[String: Any]])?.first)
    XCTAssertEqual(listed["id"] as? String, id)
    XCTAssertEqual(listed["userId"] as? String, user.base64URLEncoded)
    XCTAssertEqual(listed["name"] as? String, "octocat")
    XCTAssertEqual(verifier.reasons.count, 1, "listing asks nobody")
    XCTAssertFalse(String(decoding: try JSONSerialization.data(withJSONObject: answer), as: UTF8.self)
      .contains(try XCTUnwrap(store.privateKey(credentialID: Data(base64URLEncoded: id)!)).base64URLEncoded), "no key in a list")

    let get: [String: Any] = ["rpId": rp, "clientDataHash": clientHash.base64URLEncoded, "allow": [id], "uv": "required"]
    answer = try json(await service.handle(kind: "get", json: JSONSerialization.data(withJSONObject: get)))
    XCTAssertEqual(answer["status"] as? String, "ok")
    XCTAssertEqual(verifier.reasons.last, "sign in to github.com as octocat", "the sheet names the one account")
    XCTAssertEqual((answer["assertions"] as? [[String: Any]])?.count, 1)

    // The person says no: nothing signed, nothing saved. The card on that page (only) says Touch ID was canceled.
    verifier.answer = false
    var fromTab = get
    fromTab["browserId"] = 7
    answer = try json(await service.handle(kind: "get", json: JSONSerialization.data(withJSONObject: fromTab)))
    XCTAssertEqual(answer["status"] as? String, "denied")
    XCTAssertEqual(verifier.asked.last, PasskeyVerification(reason: "sign in to github.com as octocat", rpID: rp, browser: BrowserID(7),
                                                            isCreate: false, account: "octocat"))
    XCTAssertEqual(answered, ["github.com 0 ok", "github.com 0 ok", "github.com 7 denied"], "each answer, to its page; a list is none")
    XCTAssertEqual(PasskeyService.recentStatus(for: rp, browser: BrowserID(7)), .denied)
    XCTAssertNil(PasskeyService.recentStatus(for: rp, browser: BrowserID(8)), "another tab on the site")
    answer = try json(await service.handle(kind: "make", json: JSONSerialization.data(withJSONObject: make)))
    XCTAssertEqual(answer["status"] as? String, "denied")
    XCTAssertEqual(try store.passkeys().map(\.credentialID.base64URLEncoded), [id])

    // Excluded only after the person said yes (§6.3.2: consent before revealing that it exists).
    verifier.answer = true
    var excluded = make
    excluded["exclude"] = [id]
    excluded["user"] = ["id": "Bw", "name": "other"]
    let asked = verifier.reasons.count
    answer = try json(await service.handle(kind: "make", json: JSONSerialization.data(withJSONObject: excluded)))
    XCTAssertEqual(answer["status"] as? String, "excluded")
    XCTAssertEqual(verifier.reasons.count, asked + 1)

    // No ES256: refused before asking. A passkey that's gone: before asking too.
    var es = make
    es["algorithms"] = [-257]
    answer = try json(await service.handle(kind: "make", json: JSONSerialization.data(withJSONObject: es)))
    XCTAssertEqual(answer["status"] as? String, "noAlgorithm")
    var gone = get
    gone["allow"] = ["AAAA"]
    answer = try json(await service.handle(kind: "get", json: JSONSerialization.data(withJSONObject: gone)))
    XCTAssertEqual(answer["status"] as? String, "notRecognized")
    XCTAssertEqual(verifier.reasons.count, asked + 1)

    // A Mac that can't verify the person: UV false where the site allows it, refused where it requires it.
    verifier.available = false
    answer = try json(await service.handle(kind: "get", json: JSONSerialization.data(withJSONObject: get)))
    XCTAssertEqual(answer["status"] as? String, "denied")
    var preferred = get
    preferred["uv"] = "preferred"
    answer = try json(await service.handle(kind: "get", json: JSONSerialization.data(withJSONObject: preferred)))
    let authData = try XCTUnwrap(Data(base64URLEncoded: ((answer["assertions"] as? [[String: Any]])?.first?["authenticatorData"] as? String) ?? ""))
    XCTAssertEqual(authData[32] & 0x04, 0)
  }

  /// A touch on Dew's passkey card before Chromium hands its request on (the card's first step) answers one question
  /// from the store: the same page, site, kind and account, in time. Anything else approves nothing.
  @MainActor
  func testACardsTouchApprovesOnlyItsOwnRequestOnce() {
    var clock = Date(timeIntervalSince1970: 1_000)
    let approvals = PasskeyPreApprovals()
    approvals.now = { clock }
    let card = UUID()
    func ask(_ browser: Int?, _ rp: String = "github.com", create: Bool = true, _ account: String? = "octocat") -> PasskeyVerification {
      PasskeyVerification(reason: "save a passkey for \(rp)", rpID: rp, browser: browser.map(BrowserID.init), isCreate: create, account: account)
    }
    let mismatched: [(String, PasskeyVerification)] = [
      ("another page", ask(8)), ("an unknown page", ask(nil)), ("another site", ask(7, "gitlab.com")),
      ("a sign-in, not a save", ask(7, create: false)), ("another account", ask(7, "github.com", "hubot")),
      ("no single account", ask(7, "github.com", nil)),
    ]
    approvals.approve(rpID: "GitHub.com", browser: BrowserID(7), isCreate: true, account: "octocat", owner: card)
    for (what, question) in mismatched { XCTAssertNil(approvals.take(question), what) }
    XCTAssertEqual(approvals.take(ask(7)), card, "its own request")
    XCTAssertNil(approvals.take(ask(7)), "once")

    approvals.approve(rpID: "github.com", browser: BrowserID(7), isCreate: true, account: "octocat", owner: card)
    approvals.drop(owner: card)
    XCTAssertNil(approvals.take(ask(7)), "the card went or its request was canceled")

    approvals.approve(rpID: "github.com", browser: BrowserID(7), isCreate: true, account: "octocat", owner: card)
    clock = clock.addingTimeInterval(PasskeyPreApprovals.lifetime)
    XCTAssertNil(approvals.take(ask(7)), "expired")
    XCTAssertTrue(approvals.isEmpty)
  }

  /// The page or Chromium cancels while Touch ID is up: the person's yes that follows saves and signs nothing (a
  /// create would replace the account's passkey the site still knows).
  @MainActor
  func testCanceledRequestSavesNothingAfterTouchID() async throws {
    let store = InMemoryPasskeyStore()
    let verifier = HeldVerifier()
    let service = PasskeyService(authenticator: PasskeyAuthenticator(store: store), verifier: verifier)
    let make: [String: Any] = ["rpId": rp, "clientDataHash": clientHash.base64URLEncoded, "algorithms": [-7],
                               "user": ["id": user.base64URLEncoded, "name": "octocat", "displayName": "The Octocat"]]
    let body = try JSONSerialization.data(withJSONObject: make)
    verifier.next = true
    let first = try json(await service.handle(kind: "make", json: body))
    let kept = try XCTUnwrap(first["credentialId"] as? String)

    for kind in ["make", "get"] {
      verifier.next = nil
      let request = kind == "make" ? body : try JSONSerialization.data(withJSONObject: [
        "rpId": rp, "clientDataHash": clientHash.base64URLEncoded, "allow": [kept]])
      let call = Task { await service.handle(kind: kind, json: request) }
      await verifier.asked()
      call.cancel()
      verifier.resolve(true)
      let answer = try json(await call.value)
      XCTAssertEqual(answer["status"] as? String, "denied", kind)
      XCTAssertNil(answer["assertions"], kind)
    }
    XCTAssertEqual(try store.passkeys().map(\.credentialID.base64URLEncoded), [kept], "the old passkey is still there")
  }

  /// Dew Agent's sign-in the person allowed (Allow, then Touch ID): the next sign-in from Dew Agent's tab's page on that site
  /// takes that passkey only, with no second prompt, once; the next one asks again; another tab, an iframe or another
  /// site never takes it; and whoever waits hears it was used. Without a verification at the Allow it never claims UV.
  // not timing: the sign-in has used the passkey before the wait starts, so the wait answers at once
  @MainActor
  func testAnAllowedDewAgentSignInIsOneSignInWithOnePasskey() async throws {
    let store = InMemoryPasskeyStore()
    let auth = PasskeyAuthenticator(store: store)
    let a = try auth.makeCredential(makeRequest(), userVerified: true).passkey
    let b = try auth.makeCredential(makeRequest(user: Data([7])), userVerified: true).passkey
    let verifier = CountingVerifier()
    verifier.answer = false
    let service = PasskeyService(authenticator: auth, verifier: verifier)
    let tab = BrowserID(7)
    let get: [String: Any] = ["rpId": rp, "clientDataHash": clientHash.base64URLEncoded, "uv": "required", "browserId": 7,
                              "mainFrame": true]
    func call(_ changes: [String: Any] = [:]) async throws -> [String: Any] {
      try json(await service.handle(kind: "get", json: JSONSerialization.data(withJSONObject: get.merging(changes) { $1 })))
    }
    service.allowOnce(rpID: "GitHub.com", credentialID: b.credentialID, browser: tab, verified: true)
    let use = service.expectUse(of: b.credentialID)
    var answer = try await call()
    let assertions = try XCTUnwrap(answer["assertions"] as? [[String: Any]])
    XCTAssertEqual(assertions.map { $0["credentialId"] as? String }, [b.credentialID.base64URLEncoded], "that passkey only")
    var authData = try XCTUnwrap(Data(base64URLEncoded: assertions[0]["authenticatorData"] as? String ?? ""))
    XCTAssertEqual(authData[32] & 0x04, 0x04, "UV: the Touch ID at the Allow")
    XCTAssertTrue(verifier.reasons.isEmpty, "no second prompt")
    let used = await service.waitForUse(use, timeout: .seconds(5))
    XCTAssertTrue(used)
    // Used up: the next sign-in asks (and here the person says no).
    answer = try await call()
    XCTAssertEqual(answer["status"] as? String, "denied")
    XCTAssertEqual(verifier.reasons.count, 1)

    // Another tab, an iframe on Dew Agent's page, a page the engine couldn't name, another site: each asks.
    service.allowOnce(rpID: rp, credentialID: a.credentialID, browser: tab, verified: true)
    for page: [String: Any] in [["browserId": 8], ["mainFrame": false], ["browserId": 0]] { _ = try await call(page) }
    service.allowOnce(rpID: "gitlab.com", credentialID: b.credentialID, browser: tab, verified: true)
    _ = try await call(["allow": [b.credentialID.base64URLEncoded]])
    XCTAssertEqual(verifier.reasons.count, 5)
    service.revokeAllowance(credentialID: a.credentialID)
    _ = try await call()
    XCTAssertEqual(verifier.reasons.count, 6, "revoked")

    // An expired one is gone.
    var clock = Date()
    service.now = { clock }
    service.allowOnce(rpID: rp, credentialID: a.credentialID, browser: tab, verified: true, for: 60)
    clock = clock.addingTimeInterval(61)
    _ = try await call()
    XCTAssertEqual(verifier.reasons.count, 7)

    // Allowed on a Mac that couldn't verify the person: refused where the site requires UV, UV 0 where it doesn't.
    service.allowOnce(rpID: rp, credentialID: a.credentialID, browser: tab, verified: false)
    answer = try await call()
    XCTAssertEqual(answer["status"] as? String, "denied")
    service.allowOnce(rpID: rp, credentialID: a.credentialID, browser: tab, verified: false)
    answer = try await call(["uv": "preferred"])
    authData = try XCTUnwrap(Data(base64URLEncoded: ((answer["assertions"] as? [[String: Any]])?.first?["authenticatorData"] as? String) ?? ""))
    XCTAssertEqual(authData[32] & 0x05, 0x01, "UP 1, no UV claimed")
    XCTAssertEqual(verifier.reasons.count, 7, "the allowance asked nobody")

    // Auto mode's (unverified) on a site that requires UV: the person's card and Touch ID first (`verifyNow`), then UV 1;
    // their no refuses it.
    var cards = 0
    service.allowOnce(rpID: rp, credentialID: a.credentialID, browser: tab, verified: false, verifyNow: { cards += 1; return true })
    answer = try await call()
    authData = try XCTUnwrap(Data(base64URLEncoded: ((answer["assertions"] as? [[String: Any]])?.first?["authenticatorData"] as? String) ?? ""))
    XCTAssertEqual(authData[32] & 0x05, 0x05, "UP and UV: the card's Touch ID")
    service.allowOnce(rpID: rp, credentialID: a.credentialID, browser: tab, verified: false, verifyNow: { cards += 1; return false })
    answer = try await call()
    XCTAssertEqual(answer["status"] as? String, "denied")
    XCTAssertEqual(cards, 2)
    XCTAssertEqual(verifier.reasons.count, 7, "the store's own Touch ID never ran")
  }

  // MARK: Keychain store

  func testKeychainItemsBesideLoginsPerAccountAndSync() throws {
    let keychain = RecordingAdds(FakeKeychain())
    let scope = PasswordAccountScope(accountID: "acct-1", adoptsUnscopedItems: false)
    let syncing = Toggle(true)
    let store = KeychainPasskeyStore(configuration: .init(accessGroup: "TEAM.com.dewbrowser.shared", synchronizable: { syncing.value },
                                                          account: scope), keychain: keychain)
    XCTAssertTrue(store.syncsNewItems)
    let auth = PasskeyAuthenticator(store: store)
    let created = try auth.makeCredential(makeRequest(), userVerified: true)
    XCTAssertTrue(created.passkey.synced)

    let item = try XCTUnwrap(keychain.inner.items.first)
    XCTAssertFalse(item.login)
    // A generic password, of Dew's creator and the passkey type (the store's queries; the fake keeps no class).
    let query = KeychainPasskeyStore.baseQuery(service: "dew-account:acct-1", dataProtection: true, accessGroup: "TEAM.com.dewbrowser.shared")
    XCTAssertEqual(query[kSecClass as String] as? String, kSecClassGenericPassword as String)
    XCTAssertEqual(item.attributes[kSecAttrCreator as String] as? NSNumber, NSNumber(value: KeychainPasswordStore.creator))
    XCTAssertEqual(item.attributes[kSecAttrType as String] as? NSNumber, NSNumber(value: KeychainPasskeyStore.itemType))
    XCTAssertEqual(item.attributes[kSecAttrService as String] as? String, "dew-account:acct-1")
    XCTAssertEqual(item.attributes[kSecAttrAccount as String] as? String, "github.com/\(created.passkey.credentialID.base64URLEncoded)")
    let added = try XCTUnwrap(keychain.adds.first)
    XCTAssertEqual(added[kSecAttrAccessGroup as String] as? String, "TEAM.com.dewbrowser.shared", "Dew's shared group")
    XCTAssertEqual(added[kSecUseDataProtectionKeychain as String] as? Bool, true)
    XCTAssertEqual(item.attributes[kSecAttrSynchronizable as String] as? Bool, true)
    XCTAssertEqual(item.attributes[kSecAttrLabel as String] as? String, "github.com (octocat)")
    // The key is the item's data only; the listed attributes carry no secret.
    let key = try XCTUnwrap(item.attributes[kSecValueData as String] as? Data)
    XCTAssertEqual(key.count, 32)
    let generic = try XCTUnwrap(item.attributes[kSecAttrGeneric as String] as? Data)
    XCTAssertNil(generic.range(of: key))

    let listed = try store.passkeys()
    XCTAssertEqual(listed.map(\.credentialID), [created.passkey.credentialID])
    XCTAssertEqual(listed.first?.userName, "octocat")
    XCTAssertEqual(listed.first?.synced, true)
    XCTAssertEqual(try store.privateKey(credentialID: created.passkey.credentialID), key)

    // Another account sees none of them; signed out, nothing is listed or saved.
    scope.accountID = "acct-2"
    XCTAssertEqual(try store.passkeys(), [])
    scope.accountID = nil
    XCTAssertFalse(store.canSave)
    XCTAssertThrowsError(try store.save(created.passkey, privateKey: key))
    scope.accountID = "acct-1"

    // Sync off: a new passkey stays on this Mac (BS 0); the earlier one keeps syncing.
    syncing.value = false
    let local = try auth.makeCredential(makeRequest(user: Data([7])), userVerified: true).passkey
    XCTAssertFalse(local.synced)
    XCTAssertEqual(try store.passkeys().map(\.synced), [true, false])

    try store.delete(credentialID: created.passkey.credentialID)
    XCTAssertEqual(try store.passkeys().map(\.credentialID), [local.credentialID])
  }

  /// A build without the keychain entitlement keeps passkeys in the login keychain, as its logins (no sync, BS 0).
  func testLoginKeychainWithoutEntitlement() throws {
    let keychain = FakeKeychain()
    keychain.entitled = false
    let store = KeychainPasskeyStore(configuration: .init(accessGroup: nil, synchronizable: { true }), keychain: keychain)
    XCTAssertFalse(store.syncsNewItems)
    let created = try PasskeyAuthenticator(store: store).makeCredential(makeRequest(), userVerified: true)
    XCTAssertFalse(created.passkey.synced)
    XCTAssertEqual(created.authenticatorData[32] & 0x10, 0)
    XCTAssertEqual(keychain.items.map(\.login), [true])
    XCTAssertEqual(keychain.items.first?.attributes[kSecAttrService as String] as? String, "dew-passkeys")
    XCTAssertEqual(try store.passkeys().count, 1)
  }

  private func json(_ data: Data) throws -> [String: Any] {
    try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }
}

private final class Toggle: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Bool
  init(_ value: Bool) { stored = value }
  var value: Bool {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }
}

@MainActor
private final class CountingVerifier: PasskeyVerifying {
  var available = true
  var answer = true
  var reasons: [String] = []
  var asked: [PasskeyVerification] = []
  var canVerify: Bool { available }
  func verify(reason: String) async -> Bool {
    reasons.append(reason)
    return answer
  }
  func verify(_ verification: PasskeyVerification) async -> Bool {
    asked.append(verification)
    return await verify(reason: verification.reason)
  }
}

/// A Touch ID prompt the test answers: `asked()` returns once it is up, `resolve` answers it (`next` answers at once).
@MainActor
private final class HeldVerifier: PasskeyVerifying {
  var next: Bool?
  private var pending: CheckedContinuation<Bool, Never>?
  private var waiting: CheckedContinuation<Void, Never>?
  var canVerify: Bool { true }
  func verify(reason: String) async -> Bool {
    if let next { return next }
    return await withCheckedContinuation { c in
      pending = c
      waiting?.resume()
      waiting = nil
    }
  }
  func asked() async {
    if pending != nil { return }
    await withCheckedContinuation { waiting = $0 }
  }
  func resolve(_ answer: Bool) {
    pending?.resume(returning: answer)
    pending = nil
  }
}

/// The fake Keychain, recording what each add asked for (it keeps no access group or class of its own).
private final class RecordingAdds: KeychainItems, @unchecked Sendable {
  let inner: FakeKeychain
  private(set) var adds: [[String: Any]] = []
  init(_ inner: FakeKeychain) { self.inner = inner }
  var hasDataProtectionKeychain: Bool { inner.hasDataProtectionKeychain }
  func copyMatching(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) { inner.copyMatching(query) }
  func add(_ attributes: [String: Any]) -> OSStatus {
    adds.append(attributes)
    return inner.add(attributes)
  }
  func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus { inner.update(query, attributes) }
  func delete(_ query: [String: Any]) -> OSStatus { inner.delete(query) }
}
