import Security
import XCTest
@testable import DewCore

/// A Keychain in memory with the matching rules `KeychainPasswordStore` relies on: a query matches items whose
/// attributes equal every attribute it names (one it doesn't name matches anything); without
/// `kSecAttrSynchronizableAny` only items that don't sync match; an internet password is unique by server, account,
/// security domain and whether it syncs; a persistent reference names one item.
///
/// Two keychains: the data-protection one (a query with `kSecUseDataProtectionKeychain`) and the login one. Without a
/// keychain entitlement (`entitled` false, as shipped Dew), the data-protection keychain answers a read with
/// `errSecItemNotFound` and an add, update or delete with `errSecMissingEntitlement`, as a real Mac does.
final class FakeKeychain: KeychainItems, @unchecked Sendable {
  private let lock = NSLock()
  private(set) var items: [(ref: Data, attributes: [String: Any], login: Bool)] = []
  /// Updates of items for these servers fail (as a locked or unwritable item would).
  var failingUpdates: Set<String> = []
  /// Login-keychain items for these accounts are another app's (another copy of Dew, at another path): readable, but a
  /// delete answers `errSecInvalidOwnerEdit`, as a real Mac does.
  var foreignAccounts: Set<String> = []
  /// What's added reads back as something else.
  var damagesAdded = false
  /// How many calls asked the data-protection keychain.
  private(set) var dataProtectionCalls = 0
  /// Whether the build has a keychain entitlement (so the data-protection keychain works).
  var entitled = true
  /// What the store is told up front, when a test wants it wrong; else `entitled`.
  var reportedEntitlement: Bool?
  var hasDataProtectionKeychain: Bool { lock.withLock { reportedEntitlement ?? entitled } }
  private static let control: Set<String> = [kSecClass, kSecMatchLimit, kSecReturnData, kSecReturnAttributes, kSecReturnPersistentRef,
                                             kSecUseDataProtectionKeychain, kSecAttrAccessGroup, kSecAttrSynchronizable,
                                             kSecValuePersistentRef, kSecUseAuthenticationUI].map { $0 as String }.reduce(into: []) { $0.insert($1) }

  /// An item as an earlier build wrote it (no account), straight into the Keychain (`login`: the login keychain).
  func seed(_ attributes: [String: Any], login: Bool = false) {
    lock.withLock { items.append((Data(UUID().uuidString.utf8), attributes, login)) }
  }

  private static func syncs(_ attributes: [String: Any]) -> Bool { attributes[kSecAttrSynchronizable as String] as? Bool ?? false }
  private static func dataProtection(_ query: [String: Any]) -> Bool { query[kSecUseDataProtectionKeychain as String] as? Bool ?? false }
  /// A data-protection query in a build that can't reach that keychain.
  private func unreachable(_ query: [String: Any]) -> Bool {
    if Self.dataProtection(query) { dataProtectionCalls += 1 }
    return !entitled && Self.dataProtection(query)
  }

  private static func matches(_ item: (ref: Data, attributes: [String: Any], login: Bool), _ query: [String: Any]) -> Bool {
    if item.login == dataProtection(query) { return false }
    if let ref = query[kSecValuePersistentRef as String] as? Data, ref != item.ref { return false }
    let wantsAny = (query[kSecAttrSynchronizable as String] as? String) == (kSecAttrSynchronizableAny as String)
    if !wantsAny, syncs(item.attributes) != (query[kSecAttrSynchronizable as String] as? Bool ?? false) { return false }
    for (key, value) in query where !control.contains(key) {
      guard let have = item.attributes[key] as? NSObject, have.isEqual(value) else { return false }
    }
    return true
  }

  private static func key(_ attributes: [String: Any], login: Bool) -> String {
    [kSecAttrServer, kSecAttrService, kSecAttrAccount, kSecAttrSecurityDomain].map { attributes[$0 as String] as? String ?? "" }.joined(separator: "|")
      + "|\(syncs(attributes))|\(login)"
  }

  func copyMatching(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
    lock.withLock {
      if unreachable(query) { return (errSecItemNotFound, nil) }
      let found = items.filter { Self.matches($0, query) }
      guard !found.isEmpty else { return (errSecItemNotFound, nil) }
      if query[kSecReturnData as String] as? Bool == true { return (errSecSuccess, found[0].attributes[kSecValueData as String] as CFTypeRef?) }
      let rows = found.map { item -> [String: Any] in
        var row = item.attributes
        row.removeValue(forKey: kSecValueData as String)
        if query[kSecReturnPersistentRef as String] as? Bool == true { row[kSecValuePersistentRef as String] = item.ref }
        return row
      }
      return (errSecSuccess, rows as CFTypeRef)
    }
  }

  func add(_ attributes: [String: Any]) -> OSStatus {
    lock.withLock {
      if unreachable(attributes) { return errSecMissingEntitlement }
      let login = !Self.dataProtection(attributes)
      var stored = attributes.filter { !Self.control.contains($0.key) || $0.key == kSecAttrSynchronizable as String }
      stored[kSecAttrSynchronizable as String] = Self.syncs(attributes)
      if damagesAdded { stored[kSecValueData as String] = Data("damaged".utf8) }
      guard !items.contains(where: { Self.key($0.attributes, login: $0.login) == Self.key(stored, login: login) }) else { return errSecDuplicateItem }
      items.append((Data(UUID().uuidString.utf8), stored, login))
      return errSecSuccess
    }
  }

  func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus {
    lock.withLock {
      if unreachable(query) { return errSecMissingEntitlement }
      let indices = items.indices.filter { Self.matches(items[$0], query) }
      guard !indices.isEmpty else { return errSecItemNotFound }
      if indices.contains(where: { failingUpdates.contains(items[$0].attributes[kSecAttrServer as String] as? String ?? "") }) {
        return errSecInteractionNotAllowed
      }
      for index in indices {
        let updated = items[index].attributes.merging(attributes) { _, new in new }
        let key = Self.key(updated, login: items[index].login)
        if items.indices.contains(where: { $0 != index && Self.key(items[$0].attributes, login: items[$0].login) == key }) { return errSecDuplicateItem }
        items[index].attributes = updated
      }
      return errSecSuccess
    }
  }

  func delete(_ query: [String: Any]) -> OSStatus {
    lock.withLock {
      if unreachable(query) { return errSecMissingEntitlement }
      if items.contains(where: { $0.login && Self.matches($0, query) && foreignAccounts.contains($0.attributes[kSecAttrAccount as String] as? String ?? "") }) {
        return errSecInvalidOwnerEdit
      }
      let before = items.count
      items.removeAll { Self.matches($0, query) }
      return items.count < before ? errSecSuccess : errSecItemNotFound
    }
  }
}

/// Saved passwords are each account's own: tagged with the account, synced with it, and the
/// passwords saved before accounts go to the account that takes the Mac's data from before accounts.
final class AccountPasswordsTests: XCTestCase {
  private func store(_ keychain: FakeKeychain, account: String?, adopts: Bool = false, sync: Bool = false, folder: String? = nil) -> KeychainPasswordStore {
    KeychainPasswordStore(configuration: .init(synchronizable: { sync }, account: PasswordAccountScope(accountID: account, adoptsUnscopedItems: adopts,
                                                                                                         folderName: folder)),
                          keychain: keychain)
  }

  /// An item as builds before accounts wrote it: Dew's creator code, no security domain (or `domain`).
  private func earlierItem(_ host: String, _ username: String, _ password: String, sync: Bool, domain: String? = nil,
                           creator: UInt32? = KeychainPasswordStore.creator) -> [String: Any] {
    var item = KeychainPasswordStore.baseQuery(host: host, username: username, dataProtection: true, accessGroup: nil, securityDomain: domain)
    if let creator { item[kSecAttrCreator as String] = NSNumber(value: creator) } else { item.removeValue(forKey: kSecAttrCreator as String) }
    item.merge(KeychainPasswordStore.newItemAttributes(host: host, username: username, password: password, label: "", synchronizable: sync)) { _, new in new }
    item.removeValue(forKey: kSecUseDataProtectionKeychain as String)
    item[kSecAttrSynchronizable as String] = sync
    return item
  }

  func testTwoAccountsEachSeeOnlyTheirOwnEvenForTheSameSiteAndUsername() throws {
    let keychain = FakeKeychain()
    let ann = store(keychain, account: "ann"), bob = store(keychain, account: "bob")
    try ann.save(host: "github.com", username: "octo", password: "ann's", label: "")
    try bob.save(host: "github.com", username: "octo", password: "bob's", label: "")
    try bob.save(host: "bob.com", username: "b", password: "x", label: "")
    XCTAssertEqual(try ann.credentials().map(\.host), ["github.com"])
    XCTAssertEqual(try ann.password(host: "github.com", username: "octo"), "ann's")
    XCTAssertEqual(try bob.password(host: "github.com", username: "octo"), "bob's")
    XCTAssertNil(try ann.password(host: "bob.com", username: "b"), "never autofilled for another account")
    try ann.delete(host: "github.com", username: "octo")
    XCTAssertEqual(try bob.password(host: "github.com", username: "octo"), "bob's", "deleting is the account's own too")
    XCTAssertEqual(Set(keychain.items.compactMap { $0.attributes[kSecAttrSecurityDomain as String] as? String }), ["dew-account:bob"])
  }

  /// A login saved over plain http keeps that mark in its item and reads it back; the latest save decides, an edit that
  /// keeps the host keeps it, and an item without it (every earlier one) is https.
  func testThePlainHTTPMarkIsKeptOnTheItemAndTheLatestSaveDecides() throws {
    let keychain = FakeKeychain()
    let ann = store(keychain, account: "ann")
    try ann.save(host: "router.lan", username: "admin", password: "pw", label: "", overPlainHTTP: true)
    XCTAssertEqual(try ann.credentials().map(\.overPlainHTTP), [true])
    XCTAssertEqual((keychain.items.first?.attributes[kSecAttrType as String] as? NSNumber)?.uint32Value, KeychainPasswordStore.plainHTTPType)
    try ann.replace(try ann.credentials().first, host: "router.lan", username: "admin", password: "pw2", label: "home")
    XCTAssertEqual(try ann.credentials().map(\.overPlainHTTP), [true], "edited in Passwords: kept")
    try ann.save(host: "router.lan", username: "admin", password: "pw3", label: "home")
    XCTAssertEqual(try ann.credentials().map(\.overPlainHTTP), [false], "saved again over https")
    XCTAssertEqual(keychain.items.count, 1)
  }

  /// A login's one-time code is a generic password beside it: the account's own (its security domain as the service),
  /// synced under the same flag, never another account's, replaced rather than doubled, and gone with its login.
  func testOneTimeCodesLiveBesideTheirLoginsInEachAccount() throws {
    let keychain = FakeKeychain()
    let ann = store(keychain, account: "ann", sync: true), bob = store(keychain, account: "bob")
    let seed = try XCTUnwrap(OneTimeCodeSeed.parse("otpauth://totp/GitHub:octo?secret=JBSWY3DPEHPK3PXP&issuer=GitHub"))
    try ann.save(host: "github.com", username: "octo", password: "pw", label: "")
    try ann.saveOneTimeCode(seed, host: "github.com", username: "octo")
    try ann.saveOneTimeCode(seed, host: "github.com", username: "octo")
    let codes = keychain.items.filter { $0.attributes[kSecAttrType as String] != nil }
    XCTAssertEqual(codes.count, 1, "saved again: replaced")
    let item = try XCTUnwrap(codes.first?.attributes)
    XCTAssertEqual(item[kSecAttrService as String] as? String, "dew-account:ann")
    XCTAssertEqual(item[kSecAttrAccount as String] as? String, "github.com/octo")
    XCTAssertEqual((item[kSecAttrCreator as String] as? NSNumber)?.uint32Value, KeychainPasswordStore.creator)
    XCTAssertEqual((item[kSecAttrType as String] as? NSNumber)?.uint32Value, 0x4477_4F54, "'DwOT'")
    XCTAssertEqual(item[kSecAttrSynchronizable as String] as? Bool, true, "the login's iCloud flag")
    XCTAssertFalse((item[kSecAttrLabel as String] as? String ?? "").contains("JBSW"), "no secret in its attributes")

    XCTAssertEqual(try ann.oneTimeCode(host: "github.com", username: "octo"), seed)
    XCTAssertEqual(try ann.loginsWithOneTimeCodes(), [SavedCredential(host: "github.com", username: "octo").id])
    XCTAssertNil(try bob.oneTimeCode(host: "github.com", username: "octo"), "another account's code is never read")
    XCTAssertEqual(try bob.loginsWithOneTimeCodes(), [])
    XCTAssertEqual(try ann.credentials().count, 1, "a code isn't a login")
    try bob.delete(host: "github.com", username: "octo")
    XCTAssertEqual(try ann.oneTimeCode(host: "github.com", username: "octo"), seed, "another account's delete leaves it")
    try ann.saveOneTimeCode(nil, host: "github.com", username: "octo")
    XCTAssertNil(try ann.oneTimeCode(host: "github.com", username: "octo"))
    try ann.saveOneTimeCode(seed, host: "github.com", username: "octo")
    try ann.delete(host: "github.com", username: "octo")
    XCTAssertTrue(keychain.items.isEmpty, "the login took its code with it")
    XCTAssertThrowsError(try store(keychain, account: nil).saveOneTimeCode(seed, host: "github.com", username: "octo")) {
      XCTAssertEqual($0 as? PasswordStoreError, .noAccount)
    }
  }

  /// A kept password (one Dew suggested, or the one it replaced) is on this Mac alone, each account's own, never listed
  /// as a login, moved with This Mac's data to the account that takes it, and gone when the account is removed.
  func testKeptPasswordsStayOnThisMacInTheirAccount() throws {
    for entitled in [true, false] {
      let keychain = FakeKeychain()
      keychain.entitled = entitled
      let here = store(keychain, account: nil, sync: true, folder: "folder"), bob = store(keychain, account: "bob", sync: true)
      let kept = KeptPassword(host: "example.com", username: "ada", date: Date(timeIntervalSince1970: 1_800_000_000), kind: .suggested)
      try here.keep("strong", as: kept)
      XCTAssertEqual(try here.keptPasswords(), [kept])
      XCTAssertEqual(try here.password(ofKept: kept.id), "strong")
      XCTAssertEqual(try here.credentials(), [], "never a login")
      XCTAssertEqual(try bob.keptPasswords(), [])
      XCTAssertNil(try bob.password(ofKept: kept.id))
      let item = try XCTUnwrap(keychain.items.first?.attributes)
      XCTAssertEqual(item[kSecAttrSynchronizable as String] as? Bool, false, "though this account's logins sync")
      XCTAssertFalse(item.contains { $0.key != kSecValueData as String && "\($0.value)".contains("strong") }, "no secret in its attributes")

      let earlier = KeptPassword(host: "example.org", username: "ada", date: kept.date, kind: .previous)
      let undivided = KeychainPasswordStore(keychain: keychain)
      try undivided.keep("older", as: earlier)

      let ann = store(keychain, account: "ann", adopts: true, folder: "folder")
      _ = try ann.credentials()
      XCTAssertEqual(try ann.keptPasswords().sorted { $0.host < $1.host }, [kept, earlier],
                     "the account that takes This Mac's data, and what was kept before accounts")
      XCTAssertEqual(try ann.password(ofKept: earlier.id), "older")
      XCTAssertEqual(try undivided.keptPasswords(), [])
      XCTAssertEqual(try here.keptPasswords(), [])
      try bob.keep("bob's", as: KeptPassword(host: "example.com", username: "", date: kept.date, kind: .previous))
      _ = try ann.deleteItemsKeptOnlyHere()
      XCTAssertEqual(try ann.keptPasswords(), [])
      XCTAssertEqual(try bob.keptPasswords().count, 1)
      try bob.forgetKept(bob.keptPasswords()[0].id)
      XCTAssertTrue(keychain.items.isEmpty)
    }
    XCTAssertThrowsError(try store(FakeKeychain(), account: nil).keep("x", as: KeptPassword(host: "a.com", username: "", date: Date(), kind: .suggested)))
  }

  /// Its caller gives the page nothing then, so a copy left behind would be of a password no site has.
  func testAKeptPasswordThatReadsBackWrongLeavesNoCopy() throws {
    let keychain = FakeKeychain()
    keychain.damagesAdded = true
    let ann = store(keychain, account: "ann")
    XCTAssertThrowsError(try ann.keep("strong", as: KeptPassword(host: "example.com", username: "", date: Date(), kind: .suggested)))
    XCTAssertTrue(keychain.items.isEmpty)
  }

  func testRemovingAnAccountFromThisMacDeletesOnlyItsLoginsKeptHere() throws {
    for entitled in [true, false] {
      let keychain = FakeKeychain()
      keychain.entitled = entitled
      let seed = try XCTUnwrap(OneTimeCodeSeed.parse("otpauth://totp/GitHub:octo?secret=JBSWY3DPEHPK3PXP&issuer=GitHub"))
      let annHere = store(keychain, account: "ann"), annSynced = store(keychain, account: "ann", sync: true)
      try annHere.save(host: "github.com", username: "octo", password: "here", label: "")
      try annHere.saveOneTimeCode(seed, host: "github.com", username: "octo")
      try annSynced.save(host: "gitlab.com", username: "octo", password: "synced", label: "")
      try store(keychain, account: "bob").save(host: "github.com", username: "octo", password: "bob's", label: "")

      XCTAssertEqual(try store(keychain, account: "ann").deleteItemsKeptOnlyHere(), entitled ? 1 : 2, "entitled: \(entitled)")
      let ann = store(keychain, account: "ann")
      XCTAssertNil(try ann.password(host: "github.com", username: "octo"), "the login only this Mac kept goes")
      XCTAssertNil(try ann.oneTimeCode(host: "github.com", username: "octo"), "with its one-time code")
      // In the login keychain nothing syncs, so everything of the account's goes; iCloud Keychain's copies stay.
      XCTAssertEqual(try ann.password(host: "gitlab.com", username: "octo"), entitled ? "synced" : nil)
      XCTAssertEqual(try store(keychain, account: "bob").password(host: "github.com", username: "octo"), "bob's", "another account's stays")
      XCTAssertEqual(try store(keychain, account: nil).deleteItemsKeptOnlyHere(), 0, "no account: nothing")
      // This Mac's own data removed: every login saved on it goes (none syncs), no one else's.
      try store(keychain, account: nil, sync: true, folder: "mac").save(host: "github.com", username: "octo", password: "mac's", label: "")
      XCTAssertEqual(try store(keychain, account: nil, sync: true, folder: "mac").deleteItemsKeptOnlyHere(), 1, "entitled: \(entitled)")
      XCTAssertNil(try store(keychain, account: nil, folder: "mac").password(host: "github.com", username: "octo"))
      XCTAssertEqual(try store(keychain, account: "bob").password(host: "github.com", username: "octo"), "bob's")
    }
  }

  func testTheAccountsItemsStillSyncThroughICloud() throws {
    let keychain = FakeKeychain()
    try store(keychain, account: "ann", sync: true).save(host: "github.com", username: "octo", password: "pw", label: "")
    let item = try XCTUnwrap(keychain.items.first?.attributes)
    XCTAssertEqual(item[kSecAttrSynchronizable as String] as? Bool, true)
    XCTAssertEqual(item[kSecAttrSecurityDomain as String] as? String, "dew-account:ann", "the account travels with the item")
    // On another Mac (the same keychain synced), the same account finds it.
    XCTAssertEqual(try store(keychain, account: "ann").password(host: "github.com", username: "octo"), "pw")
  }

  func testPasswordsFromBeforeAccountsGoToTheAccountThatTakesTheMacsData() throws {
    let keychain = FakeKeychain()
    keychain.seed(earlierItem("github.com", "octo", "old", sync: true))
    keychain.seed(earlierItem("mail.com", "me", "older", sync: false))
    // Another account's, synced from another Mac: never taken.
    try store(keychain, account: "yan").save(host: "yan.com", username: "y", password: "yan's", label: "")

    // Another account (not the one that took the Mac's data) sees none of them.
    XCTAssertEqual(try store(keychain, account: "bob").credentials(), [])
    let ann = store(keychain, account: "ann", adopts: true)
    XCTAssertEqual(Set(try ann.credentials().map(\.host)), ["github.com", "mail.com"])
    XCTAssertEqual(try ann.password(host: "github.com", username: "octo"), "old")
    XCTAssertEqual(try ann.password(host: "mail.com", username: "me"), "older")
    let synced = keychain.items.first { $0.attributes[kSecAttrServer as String] as? String == "github.com" }?.attributes
    XCTAssertEqual(synced?[kSecAttrSynchronizable as String] as? Bool, true, "iCloud Keychain syncing kept")
    XCTAssertEqual(try store(keychain, account: "yan").password(host: "yan.com", username: "y"), "yan's", "another account's left alone")
    XCTAssertEqual(keychain.items.count, 3, "moved, nothing deleted or copied")
  }

  func testAnOldPasswordForALoginTheAccountAlreadyHasStaysAsItWas() throws {
    let keychain = FakeKeychain()
    try store(keychain, account: "ann").save(host: "github.com", username: "octo", password: "new", label: "")
    keychain.seed(earlierItem("github.com", "octo", "old", sync: false))
    let ann = store(keychain, account: "ann", adopts: true)
    XCTAssertEqual(try ann.password(host: "github.com", username: "octo"), "new")
    XCTAssertEqual(keychain.items.count, 2, "the old one isn't deleted")

    // The Mac's data from before accounts, used signed out: for a login both have, the one saved since is newer (and
    // the old one, synced, could otherwise sit beside it).
    let older = FakeKeychain()
    older.seed(earlierItem("github.com", "octo", "old", sync: true))
    let seed = try XCTUnwrap(OneTimeCodeSeed.parse("otpauth://totp/GitHub:octo?secret=JBSWY3DPEHPK3PXP&issuer=GitHub"))
    try store(older, account: nil, folder: "mac").save(host: "github.com", username: "octo", password: "since", label: "")
    try store(older, account: nil, folder: "mac").saveOneTimeCode(seed, host: "github.com", username: "octo")
    let annTookIt = store(older, account: "ann", adopts: true, folder: "mac")
    XCTAssertEqual(try annTookIt.password(host: "github.com", username: "octo"), "since")
    XCTAssertEqual(try annTookIt.oneTimeCode(host: "github.com", username: "octo"), seed, "with its code")
    XCTAssertEqual(try store(older, account: "ann", adopts: true, folder: "mac").password(host: "github.com", username: "octo"), "since",
                   "and at the next launch's pass")
    XCTAssertEqual(older.items.filter { $0.attributes[kSecAttrSecurityDomain as String] as? String == "dew-account:ann" }.count, 1)
  }

  // MARK: Dew's creator code ('DewB')

  private func creator(of host: String, in keychain: FakeKeychain) -> UInt32? {
    (keychain.items.first { $0.attributes[kSecAttrServer as String] as? String == host }?.attributes[kSecAttrCreator as String] as? NSNumber)?.uint32Value
  }

  func testOldPasswordsAreAdoptedInPlaceInOnePass() throws {
    let keychain = FakeKeychain()
    keychain.seed(earlierItem("github.com", "octo", "old", sync: true))
    XCTAssertEqual(try store(keychain, account: "ann", adopts: true).password(host: "github.com", username: "octo"), "old")
    let item = try XCTUnwrap(keychain.items.first?.attributes)
    XCTAssertEqual((item[kSecAttrCreator as String] as? NSNumber)?.uint32Value, KeychainPasswordStore.creator)
    XCTAssertEqual(item[kSecAttrSecurityDomain as String] as? String, "dew-account:ann")
    XCTAssertEqual(item[kSecAttrSynchronizable as String] as? Bool, true)
    XCTAssertEqual(keychain.items.count, 1, "in place: nothing deleted or copied")
  }

  func testNewSavesUseDewsCode() throws {
    let keychain = FakeKeychain()
    try store(keychain, account: "ann").save(host: "a.com", username: "u", password: "p", label: "")
    XCTAssertEqual(creator(of: "a.com", in: keychain), 0x4465_7742, "'DewB'")
  }

  func testOtherCreatorsAndOtherAccountsAreNeverTouched() throws {
    let keychain = FakeKeychain()
    // One with no creator code, another app's, and another account's item, for the same login.
    keychain.seed(earlierItem("github.com", "octo", "no creator", sync: true, domain: nil, creator: nil))
    keychain.seed(earlierItem("github.com", "octo", "other app", sync: false, domain: "dew-account:ann", creator: 0x4142_4344))
    keychain.seed(earlierItem("github.com", "octo", "bob's", sync: false, domain: "dew-account:bob"))
    let before = keychain.items.map { NSDictionary(dictionary: $0.attributes) }
    let ann = store(keychain, account: "ann", adopts: true)
    XCTAssertEqual(try ann.credentials(), [])
    XCTAssertNil(try ann.password(host: "github.com", username: "octo"))
    XCTAssertEqual(keychain.items.map { NSDictionary(dictionary: $0.attributes) }, before, "nothing changed")
  }

  func testNoAccountMeansNothingToReadAndNowhereToSave() throws {
    let keychain = FakeKeychain()
    keychain.seed(earlierItem("github.com", "octo", "old", sync: false))
    let nobody = store(keychain, account: nil, adopts: true)
    XCTAssertEqual(try nobody.credentials(), [])
    XCTAssertNil(try nobody.password(host: "github.com", username: "octo"))
    XCTAssertThrowsError(try nobody.save(host: "a.com", username: "u", password: "p", label: "")) {
      XCTAssertEqual($0 as? PasswordStoreError, .noAccount)
    }
    XCTAssertEqual(keychain.items.count, 1)
    XCTAssertFalse(nobody.canSave)
    XCTAssertTrue(store(keychain, account: "acct-a").canSave)
    XCTAssertTrue(KeychainPasswordStore(keychain: keychain).canSave, "not divided by account: saves land")
  }

  func testWithoutAccountsEveryItemIsListedAsBefore() throws {
    let keychain = FakeKeychain()
    keychain.seed(earlierItem("github.com", "octo", "old", sync: false))
    let undivided = KeychainPasswordStore(configuration: .init(), keychain: keychain)
    XCTAssertEqual(try undivided.credentials().map(\.host), ["github.com"])
    XCTAssertNil(KeychainPasswordStore.baseQuery(dataProtection: true, accessGroup: nil)[kSecAttrSecurityDomain as String])
  }

  // MARK: Builds without a keychain entitlement (every shipped build): the login keychain

  /// The Keychain as a build without a keychain entitlement sees it.
  private func unentitled(_ keychain: FakeKeychain) -> FakeKeychain {
    keychain.entitled = false
    return keychain
  }

  private func dataProtectionItems(_ keychain: FakeKeychain) -> Int { keychain.items.filter { !$0.login }.count }

  func testALaunchFindsTheLoginsAnEarlierLaunchSavedWithoutSavingAnything() throws {
    let keychain = unentitled(FakeKeychain())
    try store(keychain, account: "ann").save(host: "github.com", username: "octo", password: "pw", label: "")
    XCTAssertEqual(keychain.items.map(\.login), [true], "saved to the login keychain")
    // The next launch: a new store, and nothing saved in it.
    let relaunched = store(keychain, account: "ann")
    XCTAssertEqual(try relaunched.credentials().map(\.host), ["github.com"])
    XCTAssertEqual(try relaunched.password(host: "github.com", username: "octo"), "pw")
  }

  func testPasswordsFromBeforeAccountsInTheLoginKeychainGoToTheAccountThatTakesTheMacsData() throws {
    // As a build before accounts saved it: the login keychain, no security domain.
    let keychain = unentitled(FakeKeychain())
    keychain.seed(earlierItem("127.0.0.1", "octo", "old", sync: false), login: true)
    XCTAssertEqual(try store(keychain, account: "bob").credentials(), [], "not another account's")
    let ann = store(keychain, account: "ann", adopts: true)
    XCTAssertEqual(try ann.credentials().map(\.host), ["127.0.0.1"])
    XCTAssertEqual(try ann.password(host: "127.0.0.1", username: "octo"), "old")
    let item = try XCTUnwrap(keychain.items.first)
    XCTAssertTrue(item.login)
    XCTAssertEqual((item.attributes[kSecAttrCreator as String] as? NSNumber)?.uint32Value, KeychainPasswordStore.creator, "'DewB' now")
    XCTAssertEqual(item.attributes[kSecAttrSecurityDomain as String] as? String, "dew-account:ann")
    XCTAssertEqual(keychain.items.count, 1, "in place: nothing deleted or copied")
    // And in the next launch, without adopting any more.
    XCTAssertEqual(try store(keychain, account: "ann").password(host: "127.0.0.1", username: "octo"), "old")
  }

  func testWithoutAccountsALaunchListsTheLoginKeychainsItems() throws {
    let keychain = unentitled(FakeKeychain())
    keychain.seed(earlierItem("github.com", "octo", "old", sync: false), login: true)
    let undivided = KeychainPasswordStore(configuration: .init(), keychain: keychain)
    XCTAssertEqual(try undivided.credentials().map(\.host), ["github.com"])
    XCTAssertEqual(try undivided.password(host: "github.com", username: "octo"), "old")
  }

  func testAWriteRefusedForTheEntitlementMovesToTheLoginKeychainAndMigratesThere() throws {
    // Told it has the entitlement when it hasn't: the data-protection keychain finds nothing, and the first write tells.
    let keychain = unentitled(FakeKeychain())
    keychain.reportedEntitlement = true
    keychain.seed(earlierItem("github.com", "octo", "old", sync: false), login: true)
    let ann = store(keychain, account: "ann", adopts: true)
    XCTAssertEqual(try ann.credentials(), [])
    try ann.save(host: "new.com", username: "u", password: "p", label: "")
    XCTAssertEqual(Set(try ann.credentials().map(\.host)), ["github.com", "new.com"], "the old ones adopted from the login keychain")
    XCTAssertEqual(try ann.password(host: "github.com", username: "octo"), "old")
    XCTAssertEqual(dataProtectionItems(keychain), 0)
    let old = try XCTUnwrap(keychain.items.first { $0.attributes[kSecAttrServer as String] as? String == "github.com" }?.attributes)
    XCTAssertEqual(old[kSecAttrSecurityDomain as String] as? String, "dew-account:ann")
    XCTAssertEqual((old[kSecAttrCreator as String] as? NSNumber)?.uint32Value, KeychainPasswordStore.creator)
  }

  @MainActor
  func testOldPasswordsShowOnceAnAccountTakesTheFolderInTheSameLaunch() throws {
    try oldPasswordsShowOnceAnAccountTakesTheFolder(keychain: FakeKeychain(), login: false)
  }

  /// 0.0.41 → 0.0.42 on a tester's Mac: the old login in the login keychain, then a sign-in that takes the folder.
  @MainActor
  func testOldLoginKeychainPasswordsShowOnceAnAccountTakesTheFolderInTheSameLaunch() throws {
    try oldPasswordsShowOnceAnAccountTakesTheFolder(keychain: unentitled(FakeKeychain()), login: true)
  }

  @MainActor
  private func oldPasswordsShowOnceAnAccountTakesTheFolder(keychain: FakeKeychain, login: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("pw-claim-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("db".utf8).write(to: root.appendingPathComponent("Dew.sqlite"))
    let folders = AccountDataFolders(root: root)
    var registry = try folders.prepare()
    let data = AccountData(folders: folders, folder: try folders.folderForLaunch(nil, registry: &registry))
    keychain.seed(earlierItem("github.com", "octo", "old", sync: !login), login: login)
    let controller = PasswordsController(store: KeychainPasswordStore(configuration: .init(account: data.passwordScope), keychain: keychain))
    data.ownerDidChange = { controller.storeDidChange() }   // as the app wires it (AppDelegate.installPasswords)
    XCTAssertEqual(controller.allCredentials().count, 0, "no one's yet")
    // A sign-in takes the folder without a relaunch.
    XCTAssertEqual(data.place(accountID: "ann", email: "ann@x.com", token: "dew_ann"), .here)
    XCTAssertEqual(controller.allCredentials().map(\.host), ["github.com"], "the old passwords show at once")
    let item = try XCTUnwrap(keychain.items.first)
    XCTAssertEqual(item.login, login, "where it was")
    XCTAssertEqual(item.attributes[kSecAttrSecurityDomain as String] as? String, "dew-account:ann")
    XCTAssertEqual((item.attributes[kSecAttrCreator as String] as? NSNumber)?.uint32Value, KeychainPasswordStore.creator)
  }

  @MainActor
  func testTheScopeFollowsTheFolderBeingClaimed() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("pw-scope-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("db".utf8).write(to: root.appendingPathComponent("Dew.sqlite"))
    let folders = AccountDataFolders(root: root)
    var registry = try folders.prepare()
    let data = AccountData(folders: folders, folder: try folders.folderForLaunch(nil, registry: &registry))
    XCTAssertNil(data.passwordScope.accountID)
    XCTAssertTrue(data.passwordScope.adoptsUnscopedItems, "the Mac's data from before accounts")
    XCTAssertEqual(data.place(accountID: "ann", email: "ann@x.com", token: "dew_ann"), .here)
    XCTAssertEqual(data.passwordScope.accountID, "ann")
  }

  /// Signed out on This Mac's own data, a password file imports: its logins and codes are that folder's own, on this
  /// Mac only, never another account's or another folder's. The account that takes the folder takes them, as it takes
  /// the folder's pages.
  @MainActor
  func testSignedOutPasswordsAreThisMacsOwnUntilAnAccountTakesItsData() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("pw-mac-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let folders = AccountDataFolders(root: root)
    var registry = try folders.prepare()
    let data = AccountData(folders: folders, folder: try folders.folderForLaunch(nil, registry: &registry))
    let keychain = FakeKeychain()
    try store(keychain, account: "bob", sync: true).save(host: "bob.com", username: "b", password: "bob's", label: "")
    let mac = KeychainPasswordStore(configuration: .init(synchronizable: { true }, account: data.passwordScope), keychain: keychain)
    let seed = try XCTUnwrap(OneTimeCodeSeed.parse("otpauth://totp/GitHub:octo?secret=JBSWY3DPEHPK3PXP&issuer=GitHub"))

    XCTAssertTrue(mac.canSave)
    XCTAssertEqual(mac.importLogins([PasswordCSV.Row(host: "github.com", username: "octo", password: "pw", oneTimeCode: seed)], keepingSaved: false),
                   PasswordImportResult(saved: 1, codes: 1))
    XCTAssertEqual(try mac.credentials().map(\.host), ["github.com"], "not bob's")
    XCTAssertEqual(try mac.oneTimeCode(host: "github.com", username: "octo"), seed)
    let saved = keychain.items.filter { ($0.attributes[kSecAttrSecurityDomain as String] ?? $0.attributes[kSecAttrService as String]) as? String
      == "dew-mac:\(data.folderName)" }
    XCTAssertEqual(saved.count, 2, "the login and its code, the folder's own")
    XCTAssertTrue(saved.allSatisfy { $0.attributes[kSecAttrSynchronizable as String] as? Bool != true }, "on this Mac only")
    XCTAssertNil(try store(keychain, account: "bob").password(host: "github.com", username: "octo"), "never another account's")
    XCTAssertEqual(try store(keychain, account: nil, folder: "another").credentials(), [], "nor another folder's")

    // A new account signs in on it: the folder, and so its logins and codes, are its own (synced or not, as they were).
    XCTAssertEqual(data.place(accountID: "ann", email: "ann@x.com", token: "dew_ann"), .here)
    XCTAssertEqual(try mac.credentials().map(\.host), ["github.com"])
    XCTAssertEqual(try mac.password(host: "github.com", username: "octo"), "pw")
    XCTAssertEqual(try mac.oneTimeCode(host: "github.com", username: "octo"), seed)
    XCTAssertEqual(try store(keychain, account: "ann").password(host: "github.com", username: "octo"), "pw", "the account's on its next launch")
    XCTAssertEqual(try store(keychain, account: "bob").credentials().map(\.host), ["bob.com"], "bob's left alone")
    XCTAssertEqual(keychain.items.count, 3, "moved in place, nothing copied")

    // An account on a folder of its own leaves This Mac's alone; one that already has a login keeps its copy.
    let other = store(keychain, account: nil, folder: "other")
    try other.save(host: "bob.com", username: "b", password: "this Mac's", label: "")
    try other.save(host: "mail.com", username: "m", password: "this Mac's", label: "")
    XCTAssertEqual(try store(keychain, account: "cyd", folder: "cyds").credentials(), [], "not its folder")
    XCTAssertEqual(try other.credentials().count, 2)
    let bobTookIt = store(keychain, account: "bob", folder: "other")
    XCTAssertEqual(try bobTookIt.password(host: "mail.com", username: "m"), "this Mac's")
    XCTAssertEqual(try bobTookIt.password(host: "bob.com", username: "b"), "bob's", "its own copy wins, synced or not")
    XCTAssertEqual(keychain.items.filter { $0.attributes[kSecAttrSecurityDomain as String] as? String == "dew-account:bob"
      && $0.attributes[kSecAttrServer as String] as? String == "bob.com" }.count, 1, "never side by side")
  }
}
