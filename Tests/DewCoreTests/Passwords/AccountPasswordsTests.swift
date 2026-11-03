import Security
import XCTest
@testable import DewCore

/// A Keychain in memory with the matching rules `KeychainPasswordStore` relies on: a query matches items whose
/// attributes equal every attribute it names (one it doesn't name matches anything); without
/// `kSecAttrSynchronizableAny` only items that don't sync match; an internet password is unique by server, account,
/// security domain and whether it syncs; a persistent reference names one item.
final class FakeKeychain: KeychainItems, @unchecked Sendable {
  private let lock = NSLock()
  private(set) var items: [(ref: Data, attributes: [String: Any])] = []
  /// Updates of items for these servers fail (as a locked or unwritable item would).
  var failingUpdates: Set<String> = []
  private static let control: Set<String> = [kSecClass, kSecMatchLimit, kSecReturnData, kSecReturnAttributes, kSecReturnPersistentRef,
                                             kSecUseDataProtectionKeychain, kSecAttrAccessGroup, kSecAttrSynchronizable,
                                             kSecValuePersistentRef].map { $0 as String }.reduce(into: []) { $0.insert($1) }

  /// An item as an earlier build wrote it (no account), straight into the Keychain.
  func seed(_ attributes: [String: Any]) { lock.withLock { items.append((Data(UUID().uuidString.utf8), attributes)) } }

  private static func syncs(_ attributes: [String: Any]) -> Bool { attributes[kSecAttrSynchronizable as String] as? Bool ?? false }

  private static func matches(_ item: (ref: Data, attributes: [String: Any]), _ query: [String: Any]) -> Bool {
    if let ref = query[kSecValuePersistentRef as String] as? Data, ref != item.ref { return false }
    let wantsAny = (query[kSecAttrSynchronizable as String] as? String) == (kSecAttrSynchronizableAny as String)
    if !wantsAny, syncs(item.attributes) != (query[kSecAttrSynchronizable as String] as? Bool ?? false) { return false }
    for (key, value) in query where !control.contains(key) {
      guard let have = item.attributes[key] as? NSObject, have.isEqual(value) else { return false }
    }
    return true
  }

  private static func key(_ attributes: [String: Any]) -> String {
    [kSecAttrServer, kSecAttrAccount, kSecAttrSecurityDomain].map { attributes[$0 as String] as? String ?? "" }.joined(separator: "|")
      + "|\(syncs(attributes))"
  }

  func copyMatching(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
    lock.withLock {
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
      var stored = attributes.filter { !Self.control.contains($0.key) || $0.key == kSecAttrSynchronizable as String }
      stored[kSecAttrSynchronizable as String] = Self.syncs(attributes)
      guard !items.contains(where: { Self.key($0.attributes) == Self.key(stored) }) else { return errSecDuplicateItem }
      items.append((Data(UUID().uuidString.utf8), stored))
      return errSecSuccess
    }
  }

  func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus {
    lock.withLock {
      let indices = items.indices.filter { Self.matches(items[$0], query) }
      guard !indices.isEmpty else { return errSecItemNotFound }
      if indices.contains(where: { failingUpdates.contains(items[$0].attributes[kSecAttrServer as String] as? String ?? "") }) {
        return errSecInteractionNotAllowed
      }
      for index in indices {
        let updated = items[index].attributes.merging(attributes) { _, new in new }
        if items.indices.contains(where: { $0 != index && Self.key(items[$0].attributes) == Self.key(updated) }) { return errSecDuplicateItem }
        items[index].attributes = updated
      }
      return errSecSuccess
    }
  }

  func delete(_ query: [String: Any]) -> OSStatus {
    lock.withLock {
      let before = items.count
      items.removeAll { Self.matches($0, query) }
      return items.count < before ? errSecSuccess : errSecItemNotFound
    }
  }
}

/// Saved passwords are each account's own (2026-11-02): tagged with the account, synced with it, and the
/// passwords saved before then go to the account that takes the Mac's data from before accounts.
final class AccountPasswordsTests: XCTestCase {
  private func store(_ keychain: FakeKeychain, account: String?, adopts: Bool = false, sync: Bool = false) -> KeychainPasswordStore {
    KeychainPasswordStore(configuration: .init(synchronizable: { sync }, account: PasswordAccountScope(accountID: account, adoptsUnscopedItems: adopts)),
                          keychain: keychain)
  }

  /// An item as builds before accounts wrote it: the legacy creator code, no security domain (or `domain`).
  private func legacyItem(_ host: String, _ username: String, _ password: String, sync: Bool, domain: String? = nil,
                          creator: UInt32? = KeychainPasswordStore.legacyCreator) -> [String: Any] {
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
    keychain.seed(legacyItem("github.com", "octo", "old", sync: true))
    keychain.seed(legacyItem("mail.com", "me", "older", sync: false))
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
    keychain.seed(legacyItem("github.com", "octo", "old", sync: false))
    let ann = store(keychain, account: "ann", adopts: true)
    XCTAssertEqual(try ann.password(host: "github.com", username: "octo"), "new")
    XCTAssertEqual(keychain.items.count, 2, "the old one isn't deleted")
  }

  // MARK: Dew's creator code ('DewB')

  private func creator(of host: String, in keychain: FakeKeychain) -> UInt32? {
    (keychain.items.first { $0.attributes[kSecAttrServer as String] as? String == host }?.attributes[kSecAttrCreator as String] as? NSNumber)?.uint32Value
  }

  func testLegacyCodedItemsAreReTaggedInPlaceKeepingPasswordSyncAndAccount() throws {
    let keychain = FakeKeychain()
    keychain.seed(legacyItem("github.com", "octo", "pw", sync: true, domain: "dew-account:ann"))
    let ann = store(keychain, account: "ann")
    XCTAssertEqual(try ann.credentials().map(\.host), ["github.com"])
    let item = try XCTUnwrap(keychain.items.first?.attributes)
    XCTAssertEqual((item[kSecAttrCreator as String] as? NSNumber)?.uint32Value, KeychainPasswordStore.creator, "'DewB' now")
    XCTAssertEqual(item[kSecAttrSecurityDomain as String] as? String, "dew-account:ann")
    XCTAssertEqual(item[kSecAttrSynchronizable as String] as? Bool, true)
    XCTAssertEqual(try ann.password(host: "github.com", username: "octo"), "pw")
    XCTAssertEqual(keychain.items.count, 1, "in place: nothing deleted or copied")
  }

  func testOldPasswordsAreAdoptedAndReTaggedInOnePass() throws {
    let keychain = FakeKeychain()
    keychain.seed(legacyItem("github.com", "octo", "old", sync: true))
    XCTAssertEqual(try store(keychain, account: "ann", adopts: true).password(host: "github.com", username: "octo"), "old")
    let item = try XCTUnwrap(keychain.items.first?.attributes)
    XCTAssertEqual((item[kSecAttrCreator as String] as? NSNumber)?.uint32Value, KeychainPasswordStore.creator)
    XCTAssertEqual(item[kSecAttrSecurityDomain as String] as? String, "dew-account:ann")
    XCTAssertEqual(item[kSecAttrSynchronizable as String] as? Bool, true)
  }

  func testAnItemThatFailsToReTagIsStillListedThroughTheFallback() throws {
    let keychain = FakeKeychain()
    keychain.seed(legacyItem("stuck.com", "u", "kept", sync: false, domain: "dew-account:ann"))
    keychain.seed(legacyItem("fine.com", "u", "moved", sync: false, domain: "dew-account:ann"))
    keychain.failingUpdates = ["stuck.com"]
    let ann = store(keychain, account: "ann")
    XCTAssertEqual(Set(try ann.credentials().map(\.host)), ["stuck.com", "fine.com"], "one stuck item doesn't hide the others")
    XCTAssertEqual(creator(of: "stuck.com", in: keychain), KeychainPasswordStore.legacyCreator, "left as it was")
    XCTAssertEqual(creator(of: "fine.com", in: keychain), KeychainPasswordStore.creator)
    XCTAssertEqual(try ann.password(host: "stuck.com", username: "u"), "kept", "read through the legacy-code fallback")
    // Saving it again replaces the legacy copy with Dew's.
    keychain.failingUpdates = []
    try ann.save(host: "stuck.com", username: "u", password: "new", label: "")
    XCTAssertEqual(keychain.items.filter { $0.attributes[kSecAttrServer as String] as? String == "stuck.com" }.count, 1)
    XCTAssertEqual(creator(of: "stuck.com", in: keychain), KeychainPasswordStore.creator)
  }

  func testNewSavesUseDewsCode() throws {
    let keychain = FakeKeychain()
    try store(keychain, account: "ann").save(host: "a.com", username: "u", password: "p", label: "")
    XCTAssertEqual(creator(of: "a.com", in: keychain), 0x4465_7742, "'DewB'")
  }

  func testOtherCreatorsAndOtherAccountsAreNeverTouched() throws {
    let keychain = FakeKeychain()
    // One with no creator code, another app's, and another account's legacy-coded item, for the same login.
    keychain.seed(legacyItem("github.com", "octo", "no creator", sync: true, domain: nil, creator: nil))
    keychain.seed(legacyItem("github.com", "octo", "other app", sync: false, domain: "dew-account:ann", creator: 0x4142_4344))
    keychain.seed(legacyItem("github.com", "octo", "bob's", sync: false, domain: "dew-account:bob"))
    let before = keychain.items.map { NSDictionary(dictionary: $0.attributes) }
    let ann = store(keychain, account: "ann", adopts: true)
    XCTAssertEqual(try ann.credentials(), [])
    XCTAssertNil(try ann.password(host: "github.com", username: "octo"))
    XCTAssertEqual(keychain.items.map { NSDictionary(dictionary: $0.attributes) }, before, "nothing changed")
  }

  func testNoAccountMeansNothingToReadAndNowhereToSave() throws {
    let keychain = FakeKeychain()
    keychain.seed(legacyItem("github.com", "octo", "old", sync: false))
    let nobody = store(keychain, account: nil, adopts: true)
    XCTAssertEqual(try nobody.credentials(), [])
    XCTAssertNil(try nobody.password(host: "github.com", username: "octo"))
    XCTAssertThrowsError(try nobody.save(host: "a.com", username: "u", password: "p", label: "")) {
      XCTAssertEqual($0 as? PasswordStoreError, .noAccount)
    }
    XCTAssertEqual(keychain.items.count, 1)
  }

  func testWithoutAccountsEveryItemIsListedAsBefore() throws {
    let keychain = FakeKeychain()
    keychain.seed(legacyItem("github.com", "octo", "old", sync: false))
    let undivided = KeychainPasswordStore(configuration: .init(), keychain: keychain)
    XCTAssertEqual(try undivided.credentials().map(\.host), ["github.com"])
    XCTAssertNil(KeychainPasswordStore.baseQuery(dataProtection: true, accessGroup: nil)[kSecAttrSecurityDomain as String])
  }

  @MainActor
  func testOldPasswordsShowOnceAnAccountTakesTheFolderInTheSameLaunch() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("pw-claim-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("db".utf8).write(to: root.appendingPathComponent("Dew.sqlite"))
    let folders = AccountDataFolders(root: root)
    var registry = try folders.prepare()
    let data = AccountData(folders: folders, folder: try folders.folderForLaunch(nil, registry: &registry))
    let keychain = FakeKeychain()
    keychain.seed(legacyItem("github.com", "octo", "old", sync: true))
    let controller = PasswordsController(store: KeychainPasswordStore(configuration: .init(account: data.passwordScope), keychain: keychain))
    data.ownerDidChange = { controller.storeDidChange() }   // as the app wires it (AppDelegate.installPasswords)
    XCTAssertEqual(controller.allCredentials().count, 0, "no one's yet")
    // A sign-in (or the one at launch) takes the folder without a relaunch.
    XCTAssertEqual(data.place(accountID: "ann", email: "ann@x.com", token: "dew_ann"), .here)
    XCTAssertEqual(controller.allCredentials().map(\.host), ["github.com"], "the old passwords show at once")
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
}
