import CryptoKit
import LocalAuthentication
import Security
import XCTest
@testable import DewCore

/// Remove from this Mac's Keychain deletes, against the real login keychain (the path of a build without Dew's access
/// group; the test bundle has none): only the removed account's items kept on this Mac go, never another account's,
/// one no account has, or one that syncs. `FakeKeychain` models the matching rules; this checks the real ones. Every
/// item is the test's own (its own service, hosts and account ids) and is deleted at the end, pass or fail.
final class RealKeychainRemovalTests: XCTestCase {
  private let tag = UUID().uuidString.lowercased()
  private var service: String { "com.dewbrowser.tests.sync-key.\(tag)" }
  private var host: String { "keychain-test-\(tag).example" }
  private var otherHost: String { "keychain-test-\(tag)-unscoped.example" }
  private var ann: String { "keychain-test-ann-\(tag)" }
  private var bob: String { "keychain-test-bob-\(tag)" }

  override func setUp() async throws {
    let domains = [ann, bob].map(KeychainPasswordStore.securityDomain(account:))
    addTeardownBlock { [service, host, otherHost] in
      for query: [String: Any] in [
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service],
        [kSecClass as String: kSecClassInternetPassword, kSecAttrServer as String: host],
        [kSecClass as String: kSecClassInternetPassword, kSecAttrServer as String: otherHost],
      ] {
        var all = query
        all[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        while SecItemDelete(all as CFDictionary) == errSecSuccess {}
      }
      // One-time codes are generic passwords under the account's security domain.
      for domain in domains {
        let codes: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: domain,
                                    kSecAttrSynchronizable as String: kSecAttrSynchronizableAny]
        while SecItemDelete(codes as CFDictionary) == errSecSuccess {}
      }
    }
    // The login keychain has to answer without asking anyone (a locked one would): otherwise this test can't run here.
    let probe: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: "probe", kSecValueData as String: Data("probe".utf8),
                                kSecUseAuthenticationContext as String: Self.noPrompts]
    let status = SecItemAdd(probe as CFDictionary, nil)
    guard status == errSecSuccess else { throw XCTSkip("the login keychain isn't reachable here (SecItemAdd \(status))") }
    SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                   kSecAttrAccount as String: "probe"] as CFDictionary)
  }

  /// `account` nil: a store not divided by account (its logins have no account's security domain).
  /// Never asks anyone (a locked keychain fails instead).
  private static var noPrompts: LAContext {
    let context = LAContext()
    context.interactionNotAllowed = true
    return context
  }

  /// Which way a check that needs a syncing item went, in the test log.
  private func note(_ kept: Bool, _ what: String) {
    print("RealKeychainRemovalTests: \(what): " + (kept ? "the login keychain kept a syncing item; it stayed"
                                                        : "the login keychain keeps no syncing items; not checked here"))
  }

  private func store(_ account: String?) -> KeychainPasswordStore {
    KeychainPasswordStore(configuration: .init(useDataProtectionKeychain: false, synchronizable: { true },
                                               account: account.map { PasswordAccountScope(accountID: $0, adoptsUnscopedItems: false) }),
                          keychain: SystemKeychain())
  }

  /// Adds an item that syncs, if the login keychain takes one; true when it was kept as syncing.
  private func addSyncing(_ attributes: [String: Any]) -> Bool {
    var add = attributes
    add[kSecAttrSynchronizable as String] = true
    guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return false }
    var read = attributes.filter { $0.key != kSecValueData as String }
    read[kSecAttrSynchronizable as String] = true
    read[kSecMatchLimit as String] = kSecMatchLimitOne
    return SecItemCopyMatching(read as CFDictionary, nil) == errSecSuccess
  }

  private func exists(_ query: [String: Any]) -> Bool {
    var read = query
    read[kSecMatchLimit as String] = kSecMatchLimitOne
    return SecItemCopyMatching(read as CFDictionary, nil) == errSecSuccess
  }

  func testRemovingAnAccountDeletesOnlyItsLoginsKeptHere() throws {
    let seed = try XCTUnwrap(OneTimeCodeSeed.parse("otpauth://totp/Test:octo?secret=JBSWY3DPEHPK3PXP&issuer=Test"))
    try store(ann).save(host: host, username: "octo", password: "ann's", label: "")
    try store(ann).saveOneTimeCode(seed, host: host, username: "octo")
    try store(bob).save(host: host, username: "octo", password: "bob's", label: "")
    try store(bob).saveOneTimeCode(seed, host: host, username: "octo")
    try store(nil).save(host: otherHost, username: "octo", password: "no account's", label: "")
    var syncing = KeychainPasswordStore.baseQuery(host: host, username: "synced", dataProtection: false, accessGroup: nil,
                                                  securityDomain: KeychainPasswordStore.securityDomain(account: ann))
    syncing[kSecValueData as String] = Data("ann's, syncing".utf8)
    let keptSyncing = addSyncing(syncing)

    XCTAssertEqual(try store(ann).deleteItemsKeptOnlyHere(), 1)
    XCTAssertNil(try store(ann).password(host: host, username: "octo"), "ann's login kept here goes")
    XCTAssertNil(try store(ann).oneTimeCode(host: host, username: "octo"), "with its one-time code")
    XCTAssertEqual(try store(bob).password(host: host, username: "octo"), "bob's", "another account's login stays")
    XCTAssertNotNil(try store(bob).oneTimeCode(host: host, username: "octo"), "and its one-time code")
    XCTAssertEqual(try store(nil).password(host: otherHost, username: "octo"), "no account's", "a login no account has stays")
    if keptSyncing {
      var query = syncing.filter { $0.key != kSecValueData as String }
      query[kSecAttrSynchronizable as String] = true
      XCTAssertTrue(exists(query), "one that syncs stays")
    }
    note(keptSyncing, "passwords")
  }

  /// A kept password in the real login keychain: read back as it was, never synced or a login, and only its account's go.
  func testKeptPasswordsReadBackAndGoWithTheirAccount() throws {
    let anns = KeptPassword(host: host, username: "octo", date: Date(timeIntervalSince1970: 1_800_000_000), kind: .suggested)
    let bobs = KeptPassword(host: host, username: "", date: anns.date, kind: .previous)
    try store(ann).keep("ann's", as: anns)
    try store(ann).keep("ann's other", as: KeptPassword(host: host, username: "", date: anns.date, kind: .previous))
    try store(bob).keep("bob's", as: bobs)
    XCTAssertEqual(try store(ann).password(ofKept: anns.id), "ann's")
    XCTAssertTrue(try store(ann).keptPasswords().contains(anns))
    XCTAssertEqual(try store(ann).credentials().filter { $0.host == host }, [])
    _ = try store(ann).deleteItemsKeptOnlyHere()
    XCTAssertEqual(try store(ann).keptPasswords(), [])
    XCTAssertEqual(try store(bob).keptPasswords(), [bobs], "another account's stays")
    try store(bob).forgetKept(bobs.id)
    XCTAssertNil(try store(bob).password(ofKept: bobs.id))
  }

  func testRemovingAnAccountDeletesOnlyThisMacsCopiesOfItsSyncKey() throws {
    let keys = KeychainSyncKeyStore(keychain: SystemKeychain(), accessGroup: nil, readsSynced: nil, service: service)
    let annAccount = SyncKey.account(userID: ann), bobAccount = SyncKey.account(userID: bob)
    // An account whose name starts with ann's: not hers.
    let lookalike = annAccount + "-other"
    try keys.save(SyncKey.random(account: annAccount), account: annAccount)
    try keys.setAside(SyncKey.random(account: annAccount), account: annAccount)
    try keys.save(SyncKey.random(account: annAccount), account: annAccount)
    try keys.save(SyncKey.random(account: bobAccount), account: bobAccount)
    try keys.setAside(SyncKey.random(account: bobAccount), account: bobAccount)
    try keys.save(SyncKey.random(account: bobAccount), account: bobAccount)
    try keys.save(SyncKey.random(account: lookalike), account: lookalike)
    let syncing: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                  kSecAttrAccount as String: annAccount + ".icloud",
                                  kSecValueData as String: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }]
    let keptSyncing = addSyncing(syncing)

    keys.deleteKeptOnlyHere(account: annAccount)
    func names() -> [String] {
      let list: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                 kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
                                 kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
      var result: CFTypeRef?
      guard SecItemCopyMatching(list as CFDictionary, &result) == errSecSuccess else { return [] }
      return ((result as? [[String: Any]]) ?? []).compactMap { $0[kSecAttrAccount as String] as? String }
    }
    let left = names()
    XCTAssertNil(try keys.load(account: annAccount), "ann's key here goes")
    XCTAssertFalse(left.contains { $0.hasPrefix(annAccount + ".aside.") }, "and the key set aside for her")
    XCTAssertNotNil(try keys.load(account: bobAccount), "another account's key stays")
    XCTAssertTrue(left.contains { $0.hasPrefix(bobAccount + ".aside.") }, "and the key set aside for it")
    XCTAssertNotNil(try keys.load(account: lookalike), "an account whose name starts with hers stays")
    if keptSyncing {
      XCTAssertTrue(left.contains(annAccount + ".icloud"), "one that syncs stays")
    }
    note(keptSyncing, "sync keys")
  }
}
