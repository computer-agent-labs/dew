import Security
import XCTest
@testable import DewCore

/// A seal turned on before Dew Agent's rename keeps holding under its names now (`DewAgentAutoModeSeal.moveEarlier`):
/// its token under an earlier name, its digest made with that name in camel case as its purpose. The earlier names are
/// known only by their digests, so a made-up name stands in for each here (`standIn`).
@MainActor
final class DewAgentSealMoveTests: XCTestCase {
  private var defaults: UserDefaults!
  private var suite = ""

  override func setUp() {
    super.setUp()
    suite = "DewAgentSealMoveTests-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suite)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suite)
    super.tearDown()
  }

  /// The earlier token name standing in for auto mode's.
  private func earlierAutoModeName() throws -> String {
    let digest = try XCTUnwrap(EarlierNames.seals.first { $0.value == .autoMode }?.key)
    return standIn("earlier-auto-mode", for: digest)
  }

  /// Auto mode turned on by an earlier build: its token under `name`, its digest beside "on" (`stored`, or the real one).
  private func turnedOnEarlier(_ store: any DewTokenStore, name: String, stored: String? = nil) throws {
    let earlier = DewAgentAutoModeSeal(store: store, purpose: DewAgentAutoModeSeal.camelCase(name))
    let digest = try XCTUnwrap(earlier.turnOn())
    defaults.set(true, forKey: DewAgentSettings.Keys.autoMode)
    defaults.set(stored ?? digest, forKey: DewAgentSettings.Keys.autoModeSeal)
  }

  private func settings(with store: any DewTokenStore) -> DewAgentSettings {
    let settings = DewAgentSettings(defaults: defaults)
    settings.installAutoModeSeal(DewAgentAutoModeSeal(store: store))
    return settings
  }

  func testAnEarlierSealHoldsUnderItsNamesNowUnasked() throws {
    let name = try earlierAutoModeName()
    var stores: [String: MemoryDewTokenStore] = [:]
    func store(_ n: String) -> MemoryDewTokenStore { stores[n, default: MemoryDewTokenStore()] }
    let earlier = store(name)
    stores[name] = earlier
    try turnedOnEarlier(earlier, name: name)
    let now = MemoryDewTokenStore()
    stores[DewAgentAutoModeSeal.Name.autoMode.token] = now

    DewAgentAutoModeSeal.moveEarlier(.autoMode, digestAt: DewAgentSettings.Keys.autoModeSeal, in: defaults,
                                     names: { [name, "agents-full-access"] }, store: { store($0) })
    XCTAssertEqual(now.load(), earlier.load(), "the token goes under its name now")
    let moved = settings(with: now)
    XCTAssertTrue(moved.autoMode, "on, as it was")
    XCTAssertFalse(moved.autoModeChangedOutside, "and nobody is asked")
    XCTAssertNotNil(earlier.load(), "the earlier item stays where it is")

    // Once moved, a later launch does nothing again (and turning it off later takes only the token now).
    let digest = defaults.string(forKey: DewAgentSettings.Keys.autoModeSeal)
    DewAgentAutoModeSeal.moveEarlier(.autoMode, digestAt: DewAgentSettings.Keys.autoModeSeal, in: defaults,
                                     names: { [name] }, store: { store($0) })
    XCTAssertEqual(defaults.string(forKey: DewAgentSettings.Keys.autoModeSeal), digest)
  }

  func testATamperedDigestIsLeftOffAndAsks() throws {
    let name = try earlierAutoModeName()
    let earlier = MemoryDewTokenStore(), now = MemoryDewTokenStore()
    try turnedOnEarlier(earlier, name: name, stored: "written outside Dew")
    DewAgentAutoModeSeal.moveEarlier(.autoMode, digestAt: DewAgentSettings.Keys.autoModeSeal, in: defaults, names: { [name] },
                                     store: { $0 == name ? earlier : now })
    XCTAssertNil(now.load(), "nothing moves")
    let settings = settings(with: now)
    XCTAssertFalse(settings.autoMode, "off")
    XCTAssertTrue(settings.autoModeChangedOutside, "and the person is asked")

    // Another seal's earlier token never stands for this one.
    let sitesDigest = try XCTUnwrap(EarlierNames.seals.first { $0.value == .sites }?.key)
    let sites = standIn("earlier-auto-sites", for: sitesDigest)
    try turnedOnEarlier(earlier, name: sites)
    DewAgentAutoModeSeal.moveEarlier(.autoMode, digestAt: DewAgentSettings.Keys.autoModeSeal, in: defaults, names: { [sites] },
                                     store: { $0 == sites ? earlier : now })
    XCTAssertNil(now.load())
  }

  /// Automated and dev runs keep the tokens in key files in the data root.
  func testAKeyFileMovesToo() throws {
    let name = try earlierAutoModeName()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("DewAgentSealMoveTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    func store(_ n: String) -> any DewTokenStore { FileDewTokenStore(url: root.appendingPathComponent("\(n).key")) }
    try turnedOnEarlier(store(name), name: name)
    XCTAssertEqual(FileDewTokenStore.keyNames(in: root), [name])

    DewAgentAutoModeSeal.moveEarlier(.autoMode, digestAt: DewAgentSettings.Keys.autoModeSeal, in: defaults,
                                     names: { FileDewTokenStore.keyNames(in: root) }, store: store)
    let now = store(DewAgentAutoModeSeal.Name.autoMode.token)
    XCTAssertNotNil(now.load())
    XCTAssertTrue(settings(with: now).autoMode)
    XCTAssertEqual(FileDewTokenStore.keyNames(in: root), [DewAgentAutoModeSeal.Name.autoMode.token, name].sorted(), "the earlier file stays")
  }

  /// In the Keychain: only this profile's items are listed (attributes only) and read; another profile's stays as it is.
  func testAnotherProfilesItemIsUntouched() throws {
    let name = try earlierAutoModeName()
    let keychain = FakeKeychain()
    func store(_ profile: String, _ n: String) -> any DewTokenStore {
      KeychainDewTokenStore(profileKey: "\(profile).\(n)", keychain: keychain, ownKeychainOnly: true)
    }
    try turnedOnEarlier(store("ann", name), name: name)
    let bobs = store("bob", name)
    try bobs.save("bob's token")
    XCTAssertEqual(KeychainDewTokenStore.names(after: "ann.", keychain: keychain), [name])

    DewAgentAutoModeSeal.moveEarlier(.autoMode, digestAt: DewAgentSettings.Keys.autoModeSeal, in: defaults,
                                     names: { KeychainDewTokenStore.names(after: "ann.", keychain: keychain) }, store: { store("ann", $0) })
    XCTAssertTrue(settings(with: store("ann", DewAgentAutoModeSeal.Name.autoMode.token)).autoMode)
    XCTAssertEqual(bobs.load(), "bob's token")
    XCTAssertNil(store("bob", DewAgentAutoModeSeal.Name.autoMode.token).load(), "nothing made for another profile")
    XCTAssertEqual(KeychainDewTokenStore.names(after: "bob.", keychain: keychain), [name])
  }

  func testAnEarlierNameInCamelCaseIsItsPurpose() {
    XCTAssertEqual(DewAgentAutoModeSeal.camelCase("dew-agent-auto-sign-ins"), "dewAgentAutoSignIns")
    for name in [DewAgentAutoModeSeal.Name.autoMode, .agentHub, .signIns, .sites] {
      XCTAssertEqual(DewAgentAutoModeSeal.camelCase(name.token), name.purpose, "the names now follow the same rule")
    }
  }
}
