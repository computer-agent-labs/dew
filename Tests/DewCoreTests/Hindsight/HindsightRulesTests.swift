import XCTest
import CryptoKit
@testable import DewCore

/// What Hindsight never keeps, when a page counts as read, its settings and its keys.
final class HindsightRulesTests: XCTestCase {
  private let on = HindsightSettings(isOn: true)

  private func skip(_ url: String, _ settings: HindsightSettings? = nil, isPrivate: Bool = false, agent: Bool = false,
                    dewsOwn: Bool = false) -> HindsightRules.Skip? {
    HindsightRules.skip(url: URL(string: url), settings: settings ?? on, isPrivate: isPrivate, agent: agent, dewsOwn: dewsOwn)
  }

  func testWhatsNeverKept() {
    XCTAssertEqual(skip("https://example.com", HindsightSettings()), .off)
    XCTAssertNil(skip("https://example.com/article"))
    XCTAssertEqual(skip("dew://settings"), .notWeb)
    XCTAssertEqual(skip("chrome://history"), .notWeb)
    XCTAssertEqual(skip("file:///Users/me/notes.txt"), .notWeb)
    XCTAssertEqual(skip("about:blank"), .notWeb)
    XCTAssertEqual(skip("https://example.com", isPrivate: true), .privatePage)
    XCTAssertEqual(skip("https://accounts.example.com/authorize", dewsOwn: true), .privatePage, "a sign-in page Dew opened for itself")
    XCTAssertEqual(skip("https://example.com", agent: true), .agent)
    XCTAssertEqual(HindsightRules.skip(sensitiveField: true, characters: 5000), .sensitive)
    XCTAssertEqual(HindsightRules.skip(sensitiveField: false, characters: 120), .tooShort)
    XCTAssertNil(HindsightRules.skip(sensitiveField: false, characters: 2000))
  }

  func testMailChatBankingAndHealthStayOutUntilAdded() {
    XCTAssertEqual(skip("https://mail.google.com/mail/u/0/#inbox"), .category)
    XCTAssertEqual(skip("https://app.slack.com/client/T1/C2"), .category)
    XCTAssertEqual(skip("https://www.chase.com/personal/checking"), .category)
    XCTAssertEqual(skip("https://mychart.somehospital.org/MyChart/"), .category)
    XCTAssertEqual(skip("https://onlinebanking.mybank.co.uk/accounts"), .category, "a host with bank in a label")
    XCTAssertNil(skip("https://slack.com/blog/productivity"), "slack's own site, not the app")
    XCTAssertNil(skip("https://www.icloud.com/notes"), "only iCloud's mail")
    let withMail = HindsightSettings(isOn: true, alsoKeep: [.mail])
    XCTAssertNil(skip("https://mail.google.com/mail/u/0/#inbox", withMail))
    XCTAssertEqual(skip("https://app.slack.com/client/T1/C2", withMail), .category)
    XCTAssertEqual(HindsightSites.category(of: URL(string: "https://www.icloud.com/mail/")!), .mail)
    XCTAssertEqual(HindsightSites.category(of: URL(string: "https://x.com/messages/123")!), .chat)
    XCTAssertNil(HindsightSites.category(of: URL(string: "https://x.com/someone/status/1")!))
    // Microsoft's newer hosts for Outlook and Teams on the web.
    XCTAssertEqual(HindsightSites.category(of: URL(string: "https://outlook.cloud.microsoft/mail/inbox")!), .mail)
    XCTAssertEqual(HindsightSites.category(of: URL(string: "https://teams.cloud.microsoft/v2/")!), .chat)
  }

  func testTheKeepPeriodIsARuleNotAStamp() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var settings = HindsightSettings(isOn: true)
    XCTAssertEqual(settings.effectiveKeepMonths, HindsightSettings.defaultKeepMonths, "the default while none is chosen")
    XCTAssertEqual(settings.cutoff(now: now, calendar: calendar), calendar.date(byAdding: .month, value: -12, to: now))
    settings.keepMonths = 24
    XCTAssertEqual(settings.cutoff(now: now, calendar: calendar), calendar.date(byAdding: .month, value: -24, to: now))
    settings.keepMonths = 0
    XCTAssertNil(settings.cutoff(now: now, calendar: calendar), "always")
  }

  func testSettingsRoundTripAndAnUnknownKindIsDropped() throws {
    let settings = HindsightSettings(isOn: true, keepMonths: 3, alsoKeep: [.chat, .mail])
    let data = try JSONEncoder().encode(settings)
    XCTAssertEqual(try JSONDecoder().decode(HindsightSettings.self, from: data), settings)
    let later = Data(#"{"isOn":true,"alsoKeep":["mail","calendar"]}"#.utf8)
    let read = try JSONDecoder().decode(HindsightSettings.self, from: later)
    XCTAssertEqual(read.alsoKeep, [.mail])
    XCTAssertNil(read.keepMonths)
  }

  @MainActor
  func testPreferencesAreOffUntilTurnedOn() {
    let defaults = UserDefaults(suiteName: "hindsight-\(UUID().uuidString)")!
    let preferences = HindsightPreferences(defaults: defaults)
    XCTAssertFalse(preferences.settings.isOn)
    preferences.settings.isOn = true
    XCTAssertTrue(HindsightPreferences(defaults: defaults).settings.isOn)
  }

  // MARK: Reading time

  private let tab = UUID()
  private let url = URL(string: "https://example.com/article")!
  private let start = Date(timeIntervalSince1970: 1_000)

  func testAPageIsKeptOnceItHasBeenInFrontTenSeconds() {
    var reading = HindsightReading()
    XCTAssertEqual(reading.setFront(tab, url: url, at: start), [])
    XCTAssertEqual(reading.tick(at: start.addingTimeInterval(9)), [])
    XCTAssertEqual(reading.tick(at: start.addingTimeInterval(10)), [.init(tabID: tab, url: url)])
    XCTAssertEqual(reading.tick(at: start.addingTimeInterval(40)), [], "not again until a minute more")
    XCTAssertEqual(reading.tick(at: start.addingTimeInterval(70)), [.init(tabID: tab, url: url)])
  }

  func testTimeAddsUpAcrossVisitsToThePage() {
    var reading = HindsightReading()
    let other = UUID()
    _ = reading.setFront(tab, url: url, at: start)
    XCTAssertEqual(reading.setFront(other, url: URL(string: "https://b.example")!, at: start.addingTimeInterval(6)), [])
    XCTAssertEqual(reading.setFront(tab, url: url, at: start.addingTimeInterval(8)), [])
    XCTAssertEqual(reading.tick(at: start.addingTimeInterval(12)), [.init(tabID: tab, url: url)], "6 s + 4 s")
  }

  func testLeavingKeepsWhatWasReadSinceTheLastKeep() {
    var reading = HindsightReading()
    _ = reading.setFront(tab, url: url, at: start)
    _ = reading.tick(at: start.addingTimeInterval(10))
    XCTAssertEqual(reading.setFront(nil, url: nil, at: start.addingTimeInterval(15)), [], "5 s more isn't worth it")
    _ = reading.setFront(tab, url: url, at: start.addingTimeInterval(100))
    XCTAssertEqual(reading.setFront(nil, url: nil, at: start.addingTimeInterval(110)), [.init(tabID: tab, url: url)])
  }

  func testANewAddressStartsAgainAndAShortReadIsNothing() {
    var reading = HindsightReading()
    _ = reading.setFront(tab, url: url, at: start)
    let next = URL(string: "https://example.com/next")!
    XCTAssertEqual(reading.navigated(tab, to: next, at: start.addingTimeInterval(4)), [])
    XCTAssertEqual(reading.tick(at: start.addingTimeInterval(13)), [], "9 s at the new address")
    XCTAssertEqual(reading.tick(at: start.addingTimeInterval(14)), [.init(tabID: tab, url: next)])
    reading.closed(tab)
    XCTAssertEqual(reading.tick(at: start.addingTimeInterval(200)), [])
  }

  func testWhatsReadWhilePausedDoesntAddUpTowardAKeepAfterIt() {
    var reading = HindsightReading()
    _ = reading.setFront(tab, url: url, at: start, paused: true)
    XCTAssertEqual(reading.setFront(tab, url: url, at: start.addingTimeInterval(30), paused: true), [], "nothing kept during the pause")
    XCTAssertEqual(reading.setFront(tab, url: url, at: start.addingTimeInterval(32)), [], "the pause is over")
    XCTAssertEqual(reading.setFront(nil, url: nil, at: start.addingTimeInterval(33)), [], "1 s read since isn't 10")
    _ = reading.setFront(tab, url: url, at: start.addingTimeInterval(40))
    XCTAssertEqual(reading.tick(at: start.addingTimeInterval(48)), [], "1 s + 8 s")
    XCTAssertEqual(reading.tick(at: start.addingTimeInterval(49)), [.init(tabID: tab, url: url)], "10 s read outside the pause")
  }

  func testAPostponedKeepIsDueAgain() {
    var reading = HindsightReading()
    _ = reading.setFront(tab, url: url, at: start)
    XCTAssertEqual(reading.tick(at: start.addingTimeInterval(10)).count, 1)
    reading.postpone(tab)
    XCTAssertEqual(reading.tick(at: start.addingTimeInterval(12)).count, 1)
  }

  func testTheTickRunsOnlyWhileDewIsActiveUnlessSwitchedOn() {
    XCTAssertTrue(HindsightTicking.runs(appActive: true, always: false))
    XCTAssertFalse(HindsightTicking.runs(appActive: false, always: false))
    XCTAssertTrue(HindsightTicking.runs(appActive: false, always: true), "DEW_HINDSIGHT_TICK_ALWAYS=1")
    XCTAssertLessThanOrEqual(HindsightTicking.pruneCheckInterval, 3600, "the daily prune is looked at at least hourly in the background")
  }

  /// The tick off while Dew is in the background loses nothing: with Dew inactive no page is in front (each tick then
  /// was `setFront(nil)`), and coming forward checks at once. The keeps are the same, at the same times.
  func testNoTickWhileDewIsInTheBackgroundKeepsTheSame() {
    func run(ticksInBackground: Bool) -> [TimeInterval] {
      var reading = HindsightReading()
      var kept: [TimeInterval] = []
      func note(_ due: [HindsightReading.Due], _ t: TimeInterval) { kept += due.map { _ in t } }
      // In front from 0 s, the tick every 2 s.
      note(reading.setFront(tab, url: url, at: start), 0)
      for t in stride(from: 2.0, through: 70, by: 2) { note(reading.tick(at: start.addingTimeInterval(t)), t) }
      // Dew goes to the background at 75 s (its notification checks: nothing in front).
      note(reading.setFront(nil, url: nil, at: start.addingTimeInterval(75)), 75)
      if ticksInBackground {
        for t in stride(from: 77.0, through: 299, by: 2) { note(reading.setFront(nil, url: nil, at: start.addingTimeInterval(t)), t) }
      }
      // Forward again at 300 s: the check at once, then the tick.
      note(reading.setFront(tab, url: url, at: start.addingTimeInterval(300)), 300)
      for t in stride(from: 302.0, through: 400, by: 2) { note(reading.tick(at: start.addingTimeInterval(t)), t) }
      note(reading.setFront(nil, url: nil, at: start.addingTimeInterval(401)), 401)
      return kept
    }
    let before = run(ticksInBackground: true)
    XCTAssertEqual(run(ticksInBackground: false), before)
    XCTAssertEqual(before, [10, 70, 356, 401], "kept at the read mark, a minute on, a minute on again after coming back, and on leaving")
  }

  // MARK: Words

  func testWordsAndQueries() {
    XCTAssertEqual(HindsightWords.words("Café au LAIT, s'il vous plaît!"), ["cafe", "au", "lait", "s", "il", "vous", "plait"], "split at punctuation, as the index splits")
    XCTAssertEqual(HindsightWords.prefixes(of: "hydration"), ["hyd", "hydr", "hydra", "hydrat"])
    XCTAssertEqual(HindsightWords.prefixes(of: "ink"), [])
    let q = HindsightWords.query("\"weakly held\" lisbon hot")
    XCTAssertEqual(q.phrases, [["weakly", "held"]])
    XCTAssertEqual(q.words, ["lisbon"])
    XCTAssertEqual(q.partial, "hot")
    XCTAssertNil(HindsightWords.query("lisbon hotel ").partial)
    XCTAssertFalse(HindsightWords.words("東京の天気").isEmpty, "Japanese is split into words too")
  }

  // MARK: Keys

  func testTheKeyIsGivenRawAndDiffersPerKey() {
    let keys = HindsightKeys.random()
    XCTAssertTrue(keys.pragma.hasPrefix("PRAGMA key = \"x'"), "the key itself, not a passphrase to derive one from")
    XCTAssertEqual(keys.pragma.count, "PRAGMA key = \"x''\"".count + 64)
    XCTAssertNotEqual(keys.pragma, HindsightKeys.random().pragma)
  }

  func testTheKeyFileIsMadeOnceAndOnlyItsOwnerReadsIt() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("hindsight-\(UUID().uuidString).key")
    defer { try? FileManager.default.removeItem(at: url) }
    let store = FileHindsightKeyStore(url: url)
    XCTAssertNil(try store.load(), "none until one is made")
    let made = try store.create()
    XCTAssertEqual(try store.load().map { $0.withUnsafeBytes { Data($0) } }, made.withUnsafeBytes { Data($0) })
    XCTAssertThrowsError(try store.create()) { XCTAssertEqual($0 as? HindsightKeyFailure, .exists) }
    let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    XCTAssertEqual(mode, 0o600)
    try Data("short".utf8).write(to: url)
    XCTAssertThrowsError(try store.load()) { XCTAssertEqual($0 as? HindsightKeyFailure, .notAKey) }
    store.delete()
    XCTAssertNil(try store.load())
  }

  func testTheKeychainKeyIsMadeOnceAndNeverSyncs() throws {
    let keychain = FakeKeychain()
    keychain.entitled = false
    let store = KeychainHindsightKeyStore(profileKey: "profile-a", keychain: keychain)
    XCTAssertNil(try store.load())
    let made = try store.create()
    XCTAssertEqual(try store.load().map { $0.withUnsafeBytes { Data($0) } }, made.withUnsafeBytes { Data($0) })
    XCTAssertEqual(keychain.items.count, 1)
    XCTAssertEqual(keychain.items[0].attributes[kSecAttrSynchronizable as String] as? Bool, false)
    XCTAssertNil(try KeychainHindsightKeyStore(profileKey: "profile-b", keychain: keychain).load(), "a key per profile")
    XCTAssertThrowsError(try store.create()) { XCTAssertEqual($0 as? HindsightKeyFailure, .exists, "never replaces a key") }
    XCTAssertEqual(keychain.items.count, 1)
    store.delete()
    XCTAssertNil(try store.load())
  }

  func testAKeychainItemThatIsntAKeyIsReportedNotReplaced() throws {
    let keychain = FakeKeychain()
    keychain.entitled = false
    keychain.seed([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: KeychainHindsightKeyStore.service,
                   kSecAttrAccount as String: "profile-a", kSecValueData as String: Data("not a key".utf8)], login: true)
    let store = KeychainHindsightKeyStore(profileKey: "profile-a", keychain: keychain)
    XCTAssertThrowsError(try store.load()) { XCTAssertEqual($0 as? HindsightKeyFailure, .notAKey) }
    XCTAssertEqual(keychain.items.count, 1, "left as it was")
  }

  // MARK: Opening

  private func directory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("hindsight-open-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }

  private let day = Date(timeIntervalSince1970: 1_800_014_400)  // 2027-01-15, noon UTC: the 15th in every time zone Dew runs in

  private func keep(_ store: HindsightStore) async throws {
    try await store.keep(HindsightPage(url: URL(string: "https://bread.example")!, title: "Bread", text: "Sourdough hydration", capturedAt: day))
  }

  func testAMissingKeySetsTheFileAsideAndStartsAnew() async throws {
    let folder = try directory()
    let file = folder.appendingPathComponent(HindsightDatabase.fileName)
    let keys = FileHindsightKeyStore(url: folder.appendingPathComponent("hindsight.key"))
    let first = try HindsightOpening.open(at: file, keyStore: keys, now: day, requireEncryption: HindsightDatabase.isEncrypting)
    try await keep(first)
    let before = try Data(contentsOf: file)
    XCTAssertTrue(HindsightOpening.lockedCopies(in: folder).isEmpty)

    keys.delete()
    let second = try HindsightOpening.open(at: file, keyStore: keys, now: day, requireEncryption: HindsightDatabase.isEncrypting)
    let stats = try await second.stats()
    XCTAssertEqual(stats.versions, 0, "a new file")
    XCTAssertNotNil(try keys.load(), "with a new key")
    let copies = HindsightOpening.lockedCopies(in: folder)
    XCTAssertEqual(copies.map(\.url.lastPathComponent), ["hindsight-locked-2027-01-15.sqlite"])
    XCTAssertEqual(try Data(contentsOf: copies[0].url), before, "set aside untouched")
    XCTAssertGreaterThan(copies[0].bytes, 0)

    keys.delete()
    _ = try HindsightOpening.open(at: file, keyStore: keys, now: day, requireEncryption: HindsightDatabase.isEncrypting)
    XCTAssertEqual(HindsightOpening.lockedCopies(in: folder).map(\.url.lastPathComponent),
                   ["hindsight-locked-2027-01-15-2.sqlite", "hindsight-locked-2027-01-15.sqlite"], "a second copy the same day keeps the first")

    HindsightOpening.deleteLockedCopies(in: folder)
    XCTAssertTrue(HindsightOpening.lockedCopies(in: folder).isEmpty)
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "the file in use stays")
  }

  func testAFileAnotherKeyMadeIsSetAside() async throws {
    try XCTSkipUnless(HindsightDatabase.isEncrypting, "this build's SQLite isn't SQLCipher")
    let folder = try directory()
    let file = folder.appendingPathComponent(HindsightDatabase.fileName)
    let keys = FileHindsightKeyStore(url: folder.appendingPathComponent("hindsight.key"))
    try await keep(try HindsightOpening.open(at: file, keyStore: keys, now: day))
    keys.delete()
    _ = try keys.create()  // another key, as when the file comes from another Mac
    let store = try HindsightOpening.open(at: file, keyStore: keys, now: day)
    let stats = try await store.stats()
    XCTAssertEqual(stats.versions, 0)
    XCTAssertEqual(HindsightOpening.lockedCopies(in: folder).count, 1)
  }

  func testAKeychainThatWontAnswerTouchesNothing() async throws {
    let folder = try directory()
    let file = folder.appendingPathComponent(HindsightDatabase.fileName)
    let keys = FileHindsightKeyStore(url: folder.appendingPathComponent("hindsight.key"))
    try await keep(try HindsightOpening.open(at: file, keyStore: keys, now: day, requireEncryption: HindsightDatabase.isEncrypting))
    let before = try Data(contentsOf: file)
    let locked = UnreachableKeyStore()
    XCTAssertThrowsError(try HindsightOpening.open(at: file, keyStore: locked, now: day, requireEncryption: HindsightDatabase.isEncrypting)) {
      XCTAssertEqual($0 as? HindsightKeyFailure, .keychain(errSecInteractionNotAllowed))
    }
    XCTAssertEqual(try Data(contentsOf: file), before, "the file as it was")
    XCTAssertTrue(HindsightOpening.lockedCopies(in: folder).isEmpty, "nothing set aside")
    XCTAssertFalse(locked.created, "no key made")
    _ = try? HindsightOpening.open(at: file, keyStore: locked, allowingUI: false, now: day, requireEncryption: HindsightDatabase.isEncrypting)
    XCTAssertEqual(locked.asked, [true, false], "Dew's own retry asks the key store not to show a dialog")
  }

  func testDewsOwnRetriesNeverShowTheKeychainsDialog() {
    let keychain = RecordingKeychain()
    let store = KeychainHindsightKeyStore(profileKey: "profile-a", keychain: keychain)
    XCTAssertThrowsError(try store.load(allowingUI: false))
    XCTAssertThrowsError(try store.load())
    XCTAssertEqual(keychain.queries.count, 2)
    XCTAssertEqual(keychain.queries[0][kSecUseAuthenticationUI as String] as? String, kSecUseAuthenticationUIFail as String)
    XCTAssertNil(keychain.queries[1][kSecUseAuthenticationUI as String], "at launch the Keychain may ask")
  }

  func testDewRetriesOnItsOwnOnlyWhenUnlockedAndNeverAfterARefusal() {
    // A refusal or a cancel of the Keychain's dialog: only Try again asks again.
    XCTAssertEqual(HindsightKeyProblem(status: errSecAuthFailed), .refused)
    XCTAssertEqual(HindsightKeyProblem(status: errSecUserCanceled), .refused)
    XCTAssertFalse(HindsightKeyProblem.refused.retriesQuietly(keychainUnlocked: true))
    // Locked or unreachable: again on its own, once the keychain is unlocked (a read before would ask to unlock it).
    XCTAssertEqual(HindsightKeyProblem(status: errSecInteractionNotAllowed), .unreachable)
    XCTAssertFalse(HindsightKeyProblem.unreachable.retriesQuietly(keychainUnlocked: false))
    XCTAssertTrue(HindsightKeyProblem.unreachable.retriesQuietly(keychainUnlocked: true))
    // Canceling the unlock dialog of a locked keychain isn't refusing the key: a later unlock still retries.
    XCTAssertEqual(HindsightKeyProblem(status: errSecUserCanceled, keychainWasLocked: true), .unreachable)
    XCTAssertEqual(HindsightKeyProblem(status: errSecAuthFailed, keychainWasLocked: true), .unreachable)
  }

  func testTheKeychainsLockStateIsReadWithoutAsking() {
    let locked = KeychainHindsightKeyStore(profileKey: "profile-a", keychain: RecordingKeychain(), unlocked: { false })
    XCTAssertFalse(locked.isUnlocked)
    let open = KeychainHindsightKeyStore(profileKey: "profile-a", keychain: RecordingKeychain(), unlocked: { true })
    XCTAssertTrue(open.isUnlocked)
    let entitled = FakeKeychain()
    entitled.entitled = true
    XCTAssertTrue(KeychainHindsightKeyStore(profileKey: "p", keychain: entitled, unlocked: { false }).isUnlocked,
                  "the data-protection Keychain has no lock to ask about")
    XCTAssertTrue(FileHindsightKeyStore(url: URL(fileURLWithPath: "/nonexistent")).isUnlocked)
  }

  func testNothingIsSetAsideUntilTheNewKeyIsMade() async throws {
    let folder = try directory()
    let file = folder.appendingPathComponent(HindsightDatabase.fileName)
    let keys = FileHindsightKeyStore(url: folder.appendingPathComponent("hindsight.key"))
    try await keep(try HindsightOpening.open(at: file, keyStore: keys, now: day, requireEncryption: HindsightDatabase.isEncrypting))
    XCTAssertThrowsError(try HindsightOpening.open(at: file, keyStore: NoNewKeyStore(), now: day, requireEncryption: HindsightDatabase.isEncrypting))
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "the file stays where it is")
    XCTAssertTrue(HindsightOpening.lockedCopies(in: folder).isEmpty)
  }

  func testClearsWaitingForASetAsideFileGoWithIt() async throws {
    let folder = try directory()
    let file = folder.appendingPathComponent(HindsightDatabase.fileName)
    let pending = folder.appendingPathComponent("hindsight-pending.json")
    let keys = FileHindsightKeyStore(url: folder.appendingPathComponent("hindsight.key"))
    try await keep(try HindsightOpening.open(at: file, keyStore: keys, now: day, requireEncryption: HindsightDatabase.isEncrypting))
    let link = HindsightLink()
    link.setWaiting(file: pending)
    await link.forget(.urls(["https://bread.example"]))
    keys.delete()
    let fresh = try HindsightOpening.open(at: file, keyStore: keys, pending: pending, now: day, requireEncryption: HindsightDatabase.isEncrypting)
    XCTAssertFalse(FileManager.default.fileExists(atPath: pending.path), "not applied to the new, empty file")
    let copy = try XCTUnwrap(HindsightOpening.lockedCopies(in: folder).first)
    XCTAssertTrue(FileManager.default.fileExists(atPath: HindsightOpening.pendingFile(of: copy.url).path), "kept beside the copy")
    let stats = try await fresh.stats()
    XCTAssertEqual(stats.versions, 0)
    HindsightOpening.deleteLockedCopies(in: folder)
    XCTAssertFalse(FileManager.default.fileExists(atPath: HindsightOpening.pendingFile(of: copy.url).path), "deleted with the copy")
  }
}

private final class UnreachableKeyStore: HindsightKeyStore, @unchecked Sendable {
  private(set) var created = false
  private(set) var asked: [Bool] = []
  func load(allowingUI: Bool) throws -> SymmetricKey? {
    asked.append(allowingUI)
    throw HindsightKeyFailure.keychain(errSecInteractionNotAllowed)
  }
  func create() throws -> SymmetricKey { created = true; return SymmetricKey(size: .bits256) }
  func delete() {}
  var isUnlocked: Bool { true }
}

/// No key, and none can be made (the Keychain refuses the add).
private final class NoNewKeyStore: HindsightKeyStore, @unchecked Sendable {
  func load(allowingUI: Bool) throws -> SymmetricKey? { nil }
  func create() throws -> SymmetricKey { throw HindsightKeyFailure.keychain(errSecAuthFailed) }
  func delete() {}
  var isUnlocked: Bool { true }
}

/// Records the queries it's given.
private final class RecordingKeychain: KeychainItems, @unchecked Sendable {
  private(set) var queries: [[String: Any]] = []
  var hasDataProtectionKeychain: Bool { false }
  func copyMatching(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) { queries.append(query); return (errSecInteractionNotAllowed, nil) }
  func add(_ attributes: [String: Any]) -> OSStatus { errSecSuccess }
  func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus { errSecSuccess }
  func delete(_ query: [String: Any]) -> OSStatus { errSecSuccess }
}
