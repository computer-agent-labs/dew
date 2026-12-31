import JavaScriptCore
import Security
import XCTest
@testable import DewCore

final class PasswordCSVTests: XCTestCase {
  func testParsesQuotedFieldsNewlinesAndBOM() {
    let text = "\u{FEFF}a,\"b,c\",\"say \"\"hi\"\"\"\r\n1,\"multi\nline\",3\n\nlast,,"
    XCTAssertEqual(PasswordCSV.parse(text), [["a", "b,c", "say \"hi\""], ["1", "multi\nline", "3"], [""], ["last", "", ""]])
  }

  func testImportsPasswordsAppChromeAndBitwardenExports() throws {
    let apple = """
      Title,URL,Username,Password,Notes,OTPAuth
      github.com (octocat),https://github.com/login,octocat,"p,ss""1",,
      Old item,https://www.example.co.uk/,me@example.co.uk,secret,,
      App,android://com.example.app,user,pw,,
      Missing,https://nopass.example.com,user,,,
      """
    let parsed = try PasswordCSV.credentials(fromCSV: apple)
    XCTAssertEqual(parsed.rows, [
      PasswordCSV.Row(host: "github.com", username: "octocat", password: "p,ss\"1"),
      PasswordCSV.Row(host: "www.example.co.uk", username: "me@example.co.uk", password: "secret"),
    ])
    XCTAssertEqual(parsed.skipped, 2)

    let chrome = "name,url,username,password,note\nlinear.app,https://linear.app/login,a@b.c,x,\nlinear.app,https://linear.app/,a@b.c,y,\n"
    XCTAssertEqual(try PasswordCSV.credentials(fromCSV: chrome).rows, [PasswordCSV.Row(host: "linear.app", username: "a@b.c", password: "y")],
                   "the last duplicate wins")

    let bitwarden = "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n,,login,Figma,,,0,figma.com,f@x.io,pw,\n"
    XCTAssertEqual(try PasswordCSV.credentials(fromCSV: bitwarden).rows, [PasswordCSV.Row(host: "figma.com", username: "f@x.io", password: "pw")])

    XCTAssertThrowsError(try PasswordCSV.credentials(fromCSV: "a,b\n1,2")) { XCTAssertEqual($0 as? PasswordCSV.ParseError, .missingColumns) }
  }

  /// A login's one-time code comes along from each export's column (the Passwords app's and 1Password's `OTPAuth`,
  /// 1Password's `totp`, Bitwarden's `login_totp`), as a link or a setup key; one that isn't a time-based code is left
  /// out and counted, and its login still comes in. Importing saves it beside the login.
  func testOneTimeCodesComeAlongFromEachExport() throws {
    let link = "otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP&issuer=GitHub"
    let seed = try XCTUnwrap(OneTimeCodeSeed.parse(link))
    let exports = [
      "Title,URL,Username,Password,Notes,OTPAuth\ngithub.com,https://github.com/,octocat,pw,,\"\(link)\"\n",
      "Title,Url,Username,Password,OTPAuth,Favorite\nGitHub,https://github.com,octocat,pw,\(link),false\n",
      "title,website,username,password,totp\nGitHub,github.com,octocat,pw,JBSW Y3DP EHPK 3PXP\n",
      "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n,,login,GitHub,,,0,https://github.com,octocat,pw,\(link)\n",
    ]
    for export in exports {
      let parsed = try PasswordCSV.credentials(fromCSV: export)
      XCTAssertEqual(parsed.rows.first?.oneTimeCode?.secret, seed.secret, export)
      XCTAssertEqual(parsed.codesSkipped, 0, export)
    }
    let mixed = """
      Title,URL,Username,Password,Notes,OTPAuth
      a,https://a.example.com,ann,pw,,otpauth://hotp/a?secret=JBSWY3DPEHPK3PXP&counter=3
      b,https://b.example.com,bob,pw,,
      """
    let parsed = try PasswordCSV.credentials(fromCSV: mixed)
    XCTAssertEqual(parsed.rows.map(\.username), ["ann", "bob"], "a counter code doesn't keep its login out")
    XCTAssertTrue(parsed.rows.allSatisfy { $0.oneTimeCode == nil })
    XCTAssertEqual(parsed.codesSkipped, 1)

    let store = InMemoryPasswordStore([(SavedCredential(host: "github.com", username: "octocat"), "old")])
    try store.saveOneTimeCode(seed, host: "github.com", username: "octocat")
    let rows = [PasswordCSV.Row(host: "https://www.example.com/", username: "me", password: "pw", oneTimeCode: seed),
                PasswordCSV.Row(host: "github.com", username: "octocat", password: "new")]
    XCTAssertEqual(store.importLogins(rows, keepingSaved: false), PasswordImportResult(saved: 2, codes: 1))
    XCTAssertEqual(try store.oneTimeCode(host: "www.example.com", username: "me"), seed, "saved beside the login, by its normalized host")
    XCTAssertEqual(try store.oneTimeCode(host: "github.com", username: "octocat"), seed, "a row without a code leaves the login's")
    XCTAssertThrowsError(try PasswordCSV.credentials(fromCSV: "")) { XCTAssertEqual($0 as? PasswordCSV.ParseError, .empty) }
  }

  /// Another browser's logins never replace one saved here (a password changed in Dew since stays), the first copy within
  /// an import wins, and only what was added counts; a file's rows replace what's there, as before.
  func testABrowserImportKeepsLoginsSavedHereAndCountsWhatItAdded() throws {
    let rows = [
      PasswordCSV.Row(host: "https://github.com/login", username: "me", password: "old"),
      PasswordCSV.Row(host: "linear.app", username: "a@b.c", password: "first"),
      PasswordCSV.Row(host: "linear.app", username: "a@b.c", password: "second"),
    ]
    let seed = [(SavedCredential(host: "github.com", username: "me", label: "work"), "changed in Dew")]

    let browser = InMemoryPasswordStore(seed)
    XCTAssertEqual(browser.importLogins(rows, keepingSaved: true), PasswordImportResult(saved: 1, kept: 2))
    XCTAssertEqual(try browser.password(host: "github.com", username: "me"), "changed in Dew")
    XCTAssertEqual(try browser.password(host: "linear.app", username: "a@b.c"), "first")
    XCTAssertEqual(browser.importLogins(rows, keepingSaved: true), PasswordImportResult(saved: 0, kept: 3), "again: nothing new")

    let file = InMemoryPasswordStore(seed)
    XCTAssertEqual(file.importLogins(rows, keepingSaved: false), PasswordImportResult(saved: 3))
    XCTAssertEqual(try file.password(host: "github.com", username: "me"), "old")
    XCTAssertEqual(try file.credentials().first { $0.host == "github.com" }?.label, "work", "a saved login keeps its label")
  }

  func testExportRoundTrips() throws {
    let entries: [(credential: SavedCredential, password: String)] = [
      (SavedCredential(host: "www.github.com", username: "octo", label: "work"), "a\"b,c"),
      (SavedCredential(host: "example.com", username: "me"), " spaced "),
    ]
    let csv = PasswordCSV.export(entries)
    XCTAssertTrue(csv.hasPrefix("name,url,username,password,note\n"))
    XCTAssertEqual(try PasswordCSV.credentials(fromCSV: csv).rows, [
      PasswordCSV.Row(host: "example.com", username: "me", password: " spaced "),
      PasswordCSV.Row(host: "www.github.com", username: "octo", password: "a\"b,c"),
    ])
  }
}

final class PasswordGeneratorTests: XCTestCase {
  struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }

  func testRulesOfTheOldGenerator() {
    var rng = SeededGenerator(state: 42)
    for length in [2, 8, 20, 99] {
      let generator = PasswordGenerator(length: length)
      let password = generator.generate(using: &rng)
      XCTAssertEqual(password.count, min(max(length, 8), 28))
      XCTAssertTrue(password.contains(where: PasswordGenerator.uppercase.contains))
      XCTAssertTrue(password.contains(where: PasswordGenerator.lowercase.contains))
      XCTAssertTrue(password.contains(where: PasswordGenerator.numbers.contains))
      XCTAssertTrue(password.contains(where: PasswordGenerator.special.contains))
    }
    let digits = PasswordGenerator(length: 12, uppercase: false, lowercase: false, numbers: true, special: false)
    XCTAssertTrue(digits.generate(using: &rng).allSatisfy(\.isNumber))
    XCTAssertFalse(digits.allowsToggle(to: false), "the last class stays on")
    XCTAssertTrue(PasswordGenerator().allowsToggle(to: false))
    XCTAssertNotEqual(PasswordGenerator(length: 20).generate(), PasswordGenerator(length: 20).generate())
  }
}

final class SiteMatchingTests: XCTestCase {
  func testHostsAndSites() {
    XCTAssertEqual(SiteMatching.normalizedHost(" HTTPS://GitHub.com:443/login "), "github.com")
    XCTAssertEqual(SiteMatching.normalizedHost("example.com."), "example.com")
    XCTAssertNil(SiteMatching.normalizedHost("not a host"))
    XCTAssertNil(SiteMatching.host(of: URL(string: "chrome://settings")))
    XCTAssertEqual(SiteMatching.site(of: "accounts.google.com"), "google.com")
    XCTAssertEqual(SiteMatching.site(of: "login.example.co.uk"), "example.co.uk")
    XCTAssertEqual(SiteMatching.site(of: "alice.github.io"), "alice.github.io")
    XCTAssertEqual(SiteMatching.site(of: "192.168.1.10"), "192.168.1.10")
    XCTAssertTrue(SiteMatching.sameSite("www.github.com", "github.com"))
    XCTAssertFalse(SiteMatching.sameSite("alice.github.io", "bob.github.io"))
    XCTAssertFalse(SiteMatching.sameSite("github.com", "github.com.evil.io"))
  }

  func testRanking() {
    let all = [SavedCredential(host: "github.com", username: "zed"), SavedCredential(host: "gist.github.com", username: "amy"),
               SavedCredential(host: "github.com", username: "octo"), SavedCredential(host: "gitlab.com", username: "x")]
    XCTAssertEqual(SiteMatching.credentials(all, forPageHost: "github.com").map(\.username), ["octo", "zed", "amy"])
    XCTAssertEqual(SiteMatching.credentials(all, forPageHost: "github.com", typedUsername: "Ze").map(\.username), ["zed", "octo", "amy"])
  }

  func testPasswordSitesUseRegistryRulesAndFallBackToExactHosts() {
    XCTAssertTrue(SiteMatching.samePasswordSite("login.example.co.uk", "example.co.uk"))
    XCTAssertTrue(SiteMatching.samePasswordSite("login.www.ck", "www.ck"), "public suffix exception")
    XCTAssertFalse(SiteMatching.samePasswordSite("alpha.town.ck", "beta.town.ck"), "wildcard public suffix")
    XCTAssertFalse(SiteMatching.samePasswordSite("alpha.example.invalid", "beta.example.invalid"), "unknown suffix")
    XCTAssertTrue(SiteMatching.samePasswordSite("alpha.example.invalid", "alpha.example.invalid."), "exact host")
  }

  func testASCIIHostHandlesPureASCIIAndDecomposedUnicodeIdentically() {
    XCTAssertEqual(PublicSuffixList.asciiHost(""), "")
    XCTAssertEqual(PublicSuffixList.asciiHost("login.github.com"), "login.github.com")
    XCTAssertEqual(PublicSuffixList.asciiHost("Login.GitHub.COM"), "login.github.com")
    XCTAssertEqual(PublicSuffixList.asciiHost("XN--BCHER-KVA.DE"), "xn--bcher-kva.de")
    XCTAssertEqual(PublicSuffixList.asciiHost("A-Z_09.Example.Co.Uk"), "a-z_09.example.co.uk")
    XCTAssertEqual(PublicSuffixList.asciiHost("bücher.de"), "xn--bcher-kva.de")
    XCTAssertEqual(PublicSuffixList.asciiHost("BÜCHER.DE"), "xn--bcher-kva.de")
    XCTAssertEqual(PublicSuffixList.asciiHost("bu\u{0308}cher.de"), "xn--bcher-kva.de", "decomposed NFD normalizes to NFC")
    XCTAssertEqual(PublicSuffixList.asciiHost("BU\u{0308}CHER.DE"), "xn--bcher-kva.de")
    XCTAssertEqual(PublicSuffixList.asciiHost("cafe\u{0301}.example.com"), PublicSuffixList.asciiHost("café.example.com"))
    XCTAssertEqual(PublicSuffixList.asciiHost("www.例え.jp"), "www.xn--r8jz45g.jp")
    XCTAssertEqual(PublicSuffixList.asciiHost("пример.рф"), "xn--e1afmkfd.xn--p1ai")
    XCTAssertEqual(PublicSuffixList.asciiHost("\u{212A}.com"), "k.com", "non-ASCII that NFC-normalizes to ASCII")
  }
}

final class PasswordStoreEditTests: XCTestCase {
  /// Settings › Passwords' Save after editing a login's website or username: the login moves, and a save the Keychain
  /// refuses (a denied access prompt) leaves the original where it was rather than deleting it first.
  func testEditingALoginMovesItAndARefusedSaveKeepsTheOriginal() throws {
    let store = RefusingPasswordStore([(SavedCredential(host: "github.com", username: "octo"), "hunter2")])
    let original = SavedCredential(host: "github.com", username: "octo")
    try store.replace(original, host: "gist.github.com", username: "octo", password: "hunter2", label: "")
    XCTAssertEqual(try store.credentials().map(\.host), ["gist.github.com"])

    // Its one-time code moves with it, and goes when it's deleted.
    let seed = try XCTUnwrap(OneTimeCodeSeed.parse("JBSWY3DPEHPK3PXP"))
    try store.saveOneTimeCode(seed, host: "gist.github.com", username: "octo")
    try store.replace(SavedCredential(host: "gist.github.com", username: "octo"), host: "gist.github.com", username: "octo", password: "hunter2", label: "x")
    XCTAssertEqual(try store.oneTimeCode(host: "gist.github.com", username: "octo"), seed, "a password or label edit keeps it")

    store.refusesSaves = true
    let moved = SavedCredential(host: "gist.github.com", username: "octo")
    XCTAssertThrowsError(try store.replace(moved, host: "github.com", username: "octocat", password: "hunter3", label: ""))
    XCTAssertEqual(try store.password(host: "gist.github.com", username: "octo"), "hunter2", "the login wasn't lost")
    XCTAssertEqual(try store.oneTimeCode(host: "gist.github.com", username: "octo"), seed, "nor its code")

    store.refusesSaves = false
    try store.replace(moved, host: "github.com", username: "octocat", password: "hunter2", label: "")
    XCTAssertEqual(try store.oneTimeCode(host: "github.com", username: "octocat"), seed, "moved with the login")
    XCTAssertNil(try store.oneTimeCode(host: "gist.github.com", username: "octo"))
    try store.delete(host: "github.com", username: "octocat")
    XCTAssertEqual(try store.loginsWithOneTimeCodes(), [])
  }
}

/// The in-memory store, refusing saves on demand (the Keychain refusing an add).
private final class RefusingPasswordStore: PasswordStore, @unchecked Sendable {
  private let inner: InMemoryPasswordStore
  var refusesSaves = false
  init(_ seed: [(SavedCredential, String)]) { inner = InMemoryPasswordStore(seed) }
  func credentials() throws -> [SavedCredential] { try inner.credentials() }
  func password(host: String, username: String) throws -> String? { try inner.password(host: host, username: username) }
  func save(host: String, username: String, password: String, label: String) throws {
    if refusesSaves { throw PasswordStoreError.keychain(-128) }
    try inner.save(host: host, username: username, password: password, label: label)
  }
  func delete(host: String, username: String) throws { try inner.delete(host: host, username: username) }
  func oneTimeCode(host: String, username: String) throws -> OneTimeCodeSeed? { try inner.oneTimeCode(host: host, username: username) }
  func saveOneTimeCode(_ seed: OneTimeCodeSeed?, host: String, username: String) throws {
    try inner.saveOneTimeCode(seed, host: host, username: username)
  }
  func loginsWithOneTimeCodes() throws -> Set<String> { try inner.loginsWithOneTimeCodes() }
}

final class KeychainPasswordStoreQueryTests: XCTestCase {
  /// Query shape only — tests never touch the Keychain.
  func testQueriesAreScopedToDewItems() {
    let query = KeychainPasswordStore.baseQuery(host: "github.com", username: "octo", dataProtection: true, accessGroup: "TEAM.com.dewbrowser.shared")
    XCTAssertEqual(query[kSecClass as String] as? String, kSecClassInternetPassword as String)
    XCTAssertEqual(query[kSecAttrServer as String] as? String, "github.com")
    XCTAssertEqual(query[kSecAttrAccount as String] as? String, "octo")
    XCTAssertEqual(query[kSecAttrProtocol as String] as? String, kSecAttrProtocolHTTPS as String)
    XCTAssertEqual(query[kSecAttrAuthenticationType as String] as? String, kSecAttrAuthenticationTypeHTMLForm as String)
    XCTAssertEqual((query[kSecAttrCreator as String] as? NSNumber)?.uint32Value, 0x4465_7742, "'DewB'")
    XCTAssertEqual(query[kSecUseDataProtectionKeychain as String] as? Bool, true)
    XCTAssertEqual(query[kSecAttrAccessGroup as String] as? String, "TEAM.com.dewbrowser.shared")

    let legacy = KeychainPasswordStore.baseQuery(dataProtection: false, accessGroup: "ignored")
    XCTAssertNil(legacy[kSecUseDataProtectionKeychain as String])
    XCTAssertNil(legacy[kSecAttrAccessGroup as String])
    XCTAssertNil(legacy[kSecAttrServer as String])
    XCTAssertNotNil(legacy[kSecAttrCreator as String], "listing is always scoped to Dew items")

    let attributes = KeychainPasswordStore.newItemAttributes(host: "github.com", username: "octo", password: "pw", label: "", synchronizable: true)
    XCTAssertEqual(attributes[kSecAttrLabel as String] as? String, "github.com (octo)")
    XCTAssertEqual(attributes[kSecAttrDescription as String] as? String, "Web form password")
    XCTAssertEqual(attributes[kSecValueData as String] as? Data, Data("pw".utf8))
    XCTAssertEqual(attributes[kSecAttrSynchronizable as String] as? Bool, true)
    XCTAssertNil(attributes[kSecAttrType as String], "unmarked: https")
    XCTAssertNil(attributes[kSecAttrPath as String], "nothing in the item's unique key")
    let marked = KeychainPasswordStore.newItemAttributes(host: "h", username: "u", password: "p", label: "", synchronizable: false,
                                                         overPlainHTTP: true)
    XCTAssertEqual((marked[kSecAttrType as String] as? NSNumber)?.uint32Value, 0x6874_7470, "'http'")
    XCTAssertNil(marked[kSecAttrPath as String], "the mark isn't in the unique key: marked and unmarked saves are one item")
    XCTAssertNil(KeychainPasswordStore.baseQuery(host: "h", username: "u", dataProtection: true, accessGroup: nil)[kSecAttrType as String],
                 "no query asks for the plain-http mark: every reader finds the login, marked or not")
    XCTAssertEqual(KeychainPasswordStore.newItemAttributes(host: "h", username: "u", password: "p", label: "work", synchronizable: false)[kSecAttrLabel as String] as? String,
                   "h (work)")
  }
}

final class PasswordsPageScriptTests: XCTestCase {
  func testScriptParses() {
    let context = JSContext()!
    var error: String?
    context.exceptionHandler = { _, exception in error = exception?.toString() }
    context.setObject(PasswordsPageScript.source, forKeyedSubscript: "src" as NSString)
    context.evaluateScript("new Function(src)")
    XCTAssertNil(error)
    XCTAssertEqual(PasswordsPageScript.userScript.injectionTime, .documentStart)
    XCTAssertTrue(PasswordsPageScript.userScript.allFrames)
  }

  func testDispatchScriptEncodesPayloadAsJSON() throws {
    let script = PasswordsPageScript.dispatchScript(.fill(origin: "https://github.com", pageOrigin: "https://github.com", token: "abcdefgh12", username: "o\"cto", password: "p'\\w\n</script>"))
    XCTAssertTrue(script.hasPrefix("window.__dewPasswords && window.__dewPasswords.dispatch({"))
    let json = String(script.dropFirst("window.__dewPasswords && window.__dewPasswords.dispatch(".count).dropLast(2))
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    XCTAssertEqual(object["password"] as? String, "p'\\w\n</script>")
    XCTAssertEqual(object["username"] as? String, "o\"cto")
    XCTAssertEqual(object["targetOrigin"] as? String, "https://github.com")
    XCTAssertEqual(object["action"] as? String, "fill")
    XCTAssertEqual(object["pageOrigin"] as? String, "https://github.com")
  }

  func testMessagesAreValidated() {
    let token = "abcdef123456"
    XCTAssertEqual(PasswordsPageMessage.decode(#"{"type":"fields","token":"\#(token)","hasPassword":true}"#), .fields(token: token, hasPassword: true))
    XCTAssertEqual(PasswordsPageMessage.decode(#"{"type":"focus","token":"\#(token)","field":"password","rect":{"x":10,"y":20,"width":200,"height":30},"dpr":2,"empty":true,"typed":"oc"}"#),
                   .focus(token: token, field: .password, rect: CGRect(x: 10, y: 20, width: 200, height: 30), devicePixelRatio: 2, empty: true, typedUsername: "oc", seq: nil))
    XCTAssertEqual(PasswordsPageMessage.decode(#"{"type":"focus","token":"\#(token)","field":"password","rect":{"x":10,"y":20,"width":200,"height":30},"dpr":2,"empty":true,"typed":"oc","seq":7}"#),
                   .focus(token: token, field: .password, rect: CGRect(x: 10, y: 20, width: 200, height: 30), devicePixelRatio: 2, empty: true, typedUsername: "oc", seq: 7))
    XCTAssertEqual(PasswordsPageMessage.decode(#"{"type":"hide","token":"\#(token)","seq":8}"#), .hide(token: token, seq: 8))
    XCTAssertEqual(PasswordsPageMessage.decode(#"{"type":"blur","token":"\#(token)","seq":9}"#), .blur(token: token, seq: 9))
    XCTAssertEqual(PasswordsPageMessage.decode(#"{"type":"submit","token":"\#(token)","username":"u","password":"p"}"#), .submit(token: token, username: "u", password: "p"))
    XCTAssertEqual(PasswordsPageMessage.decode(#"{"type":"submit","token":"\#(token)","username":"u","password":"p","how":"leaving","own":true,"change":true,"form":{"name":"n","id":"i","user":true,"fresh":true}}"#),
                   .submit(token: token, username: "u", password: "p", how: .leaving,
                           source: .init(own: true, changes: true, form: .init(name: "n", id: "i", hasUsername: true, isFresh: true))))
    XCTAssertEqual(PasswordsPageMessage.decode(#"{"type":"after","token":"\#(token)","state":"login","empty":true,"same":true,"form":{"name":"n"}}"#),
                   .after(token: token, .login(.init(name: "n"), isEmpty: true, same: true)))
    XCTAssertEqual(PasswordsPageMessage.decode(#"{"type":"after","token":"\#(token)","state":"none","early":true}"#), .after(token: token, .none(early: true)))
    XCTAssertNil(PasswordsPageMessage.decode(#"{"type":"after","token":"\#(token)","state":"other"}"#))
    XCTAssertEqual(PasswordsPageMessage.decode(#"{"type":"key","token":"\#(token)","key":"down"}"#), .key(token: token, key: .down))
    // Rejected
    XCTAssertNil(PasswordsPageMessage.decode(#"{"type":"fields","token":"SHORT"}"#))
    XCTAssertNil(PasswordsPageMessage.decode(#"{"type":"fields","token":"has spaces here"}"#))
    XCTAssertNil(PasswordsPageMessage.decode(#"{"type":"nope","token":"\#(token)"}"#))
    XCTAssertNil(PasswordsPageMessage.decode(#"{"type":"submit","token":"\#(token)","username":"u","password":""}"#))
    XCTAssertNil(PasswordsPageMessage.decode(#"{"type":"submit","token":"\#(token)","username":"u","password":"\#(String(repeating: "x", count: 1025))"}"#))
    XCTAssertNil(PasswordsPageMessage.decode(#"{"type":"focus","token":"\#(token)","field":"password","rect":{"x":1e9,"y":0,"width":1,"height":1},"dpr":2}"#))
    XCTAssertNil(PasswordsPageMessage.decode(#"{"type":"focus","token":"\#(token)","field":"other","rect":{"x":0,"y":0,"width":1,"height":1},"dpr":2}"#))
    XCTAssertNil(PasswordsPageMessage.decode(#"{"type":"key","token":"\#(token)","key":"tab"}"#))
    XCTAssertNil(PasswordsPageMessage.decode("not json"))
    XCTAssertNil(PasswordsPageMessage.decode(String(repeating: " ", count: 9000)))
  }
}
