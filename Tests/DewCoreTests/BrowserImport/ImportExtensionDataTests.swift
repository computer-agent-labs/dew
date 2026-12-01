import CryptoKit
import XCTest
@testable import DewCore

/// An imported extension's own data: copied out of the other browser's profile (only the imported ones', read-only),
/// put into its Dew profile before its install, and taken out again when it won't come.
@MainActor
final class ImportExtensionDataTests: XCTestCase {
  private var root: URL!
  private let a = String(repeating: "a", count: 32)
  private let b = String(repeating: "b", count: 32)

  override func setUp() async throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("ImportExtensionDataTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: root)
  }

  private func write(_ text: String, _ path: String, in folder: URL) throws {
    let url = folder.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  /// A Chrome profile ("User Data/Default") where `id` has every kind of data, LevelDB's lock and logs included; the ids
  /// in `sqlite` also have an IndexedDB store on Chromium's SQLite backend.
  private func makeProfile(ids: [String], lastVersion: String? = "150.0.7000.1", sqlite: Set<String> = []) throws -> URL {
    let profile = root.appendingPathComponent("Chrome/Default", isDirectory: true)
    for id in ids {
      for store in ["Local Extension Settings/\(id)", "Sync Extension Settings/\(id)", "IndexedDB/chrome-extension_\(id)_0.indexeddb.leveldb"] {
        try write("manifest \(id)", "\(store)/MANIFEST-000001", in: profile)
        try write("table \(id)", "\(store)/000003.ldb", in: profile)
        try write("MANIFEST-000001\n", "\(store)/CURRENT", in: profile)
        try write("", "\(store)/LOCK", in: profile)
        try write("log", "\(store)/LOG", in: profile)
      }
      try write("blob \(id)", "IndexedDB/chrome-extension_\(id)_0.indexeddb.blob/1/00/1", in: profile)
      if sqlite.contains(id) { try write("sqlite \(id)", "IndexedDB/chrome-extension_\(id)_0/ABC", in: profile) }
    }
    try write("all origins", "Local Storage/leveldb/000005.ldb", in: profile)
    if let lastVersion { try write(lastVersion, "Last Version", in: profile.deletingLastPathComponent()) }
    return profile
  }

  private func hashes(_ folder: URL) -> [String: String] {
    var result: [String: String] = [:]
    for (path, _) in ImportExtensionDataSnapshot.listing(folder) {
      let data = (try? Data(contentsOf: folder.appendingPathComponent(path))) ?? Data()
      result[path] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    return result
  }

  /// Only the imported extensions' own folders come over, without LevelDB's lock and logs, and the source is untouched.
  /// Left behind: another extension's folders, the shared localStorage database, and all the IndexedDB of an extension
  /// with a store on SQLite (with both on disk, the LevelDB one may be the stale one): its chrome.storage still comes.
  func testStagesOnlyTheImportedExtensionsFoldersAndLeavesTheSourceAsItWas() throws {
    let c = String(repeating: "c", count: 32)
    let profile = try makeProfile(ids: [a, b, c], sqlite: [c])
    let before = hashes(profile.deletingLastPathComponent())
    let staging = root.appendingPathComponent("staging", isDirectory: true)

    let (data, report) = ImportExtensionDataSnapshot.stage(ids: [a, c], profile: profile, into: staging, engineMajor: 158)

    XCTAssertEqual(Set(data.keys), [a, c])
    XCTAssertEqual(data[c]?.stores, ["Local Extension Settings/\(c)", "Sync Extension Settings/\(c)"], "no IndexedDB beside a SQLite store")
    let one = try XCTUnwrap(data[a])
    XCTAssertEqual(one.stores, ImportExtensionDataSnapshot.storePaths(a))
    XCTAssertNil(one.isolatedProfileID, "its profile is set when the import is applied")
    let staged = Set(ImportExtensionDataSnapshot.listing(staging).keys)
    XCTAssertTrue(staged.contains("\(a)/Local Extension Settings/\(a)/000003.ldb"))
    XCTAssertTrue(staged.contains("\(a)/Sync Extension Settings/\(a)/CURRENT"))
    XCTAssertTrue(staged.contains("\(a)/IndexedDB/chrome-extension_\(a)_0.indexeddb.leveldb/MANIFEST-000001"))
    XCTAssertTrue(staged.contains("\(a)/IndexedDB/chrome-extension_\(a)_0.indexeddb.blob/1/00/1"))
    XCTAssertFalse(staged.contains { $0.hasSuffix("/LOCK") || $0.hasSuffix("/LOG") }, "\(staged)")
    XCTAssertFalse(staged.contains { $0.contains(b) }, "another extension's data never comes")
    XCTAssertFalse(staged.contains { $0.contains("Local Storage") || $0.contains("_0/ABC") }, "\(staged)")
    XCTAssertFalse(staged.contains { $0.hasPrefix("\(c)/IndexedDB") }, "\(staged)")
    XCTAssertEqual(report.staged, 2)
    XCTAssertEqual(report.sqliteIndexedDB, 1)
    XCTAssertGreaterThan(report.bytes, 0)
    XCTAssertEqual(hashes(profile.deletingLastPathComponent()), before, "the other browser's files are as they were")
  }

  /// IndexedDB from a newer Chromium than Dew's engine is left out (Chromium would drop a store with a newer schema);
  /// chrome.storage comes either way. An unknown version copies it.
  func testIndexedDBOnlyFromAChromiumNotNewerThanDews() throws {
    let rows: [(lastVersion: String?, engine: Int?, copiesIndexedDB: Bool)] = [
      ("150.0.7000.1", 158, true), ("158.0.8127.18", 158, true), ("160.0.8200.2", 158, false), (nil, 158, true), ("160.0.1.1", nil, true),
    ]
    for row in rows {
      try? FileManager.default.removeItem(at: root)
      let profile = try makeProfile(ids: [a], lastVersion: row.lastVersion)
      let (data, report) = ImportExtensionDataSnapshot.stage(ids: [a], profile: profile, into: root.appendingPathComponent("s"),
                                                             engineMajor: row.engine)
      let stores = data[a]?.stores ?? []
      XCTAssertEqual(stores.contains { $0.hasPrefix("IndexedDB/") }, row.copiesIndexedDB, "\(row)")
      XCTAssertTrue(stores.contains("Local Extension Settings/\(a)"), "\(row)")
      XCTAssertEqual(report.newerIndexedDB, row.copiesIndexedDB ? 0 : 1, "\(row)")
    }
  }

  /// The browser writing while a folder is copied (a file came or went): it's copied again, and the copy has the change.
  func testAFolderThatChangesWhileCopiedIsCopiedAgain() throws {
    let profile = try makeProfile(ids: [a])
    var writes = 0
    let (data, report) = ImportExtensionDataSnapshot.stage(ids: [a], profile: profile, into: root.appendingPathComponent("s"), engineMajor: 158) { source in
      guard source.lastPathComponent == self.a, source.path.contains("Local Extension Settings"), writes == 0 else { return }
      writes += 1
      try? self.write("compacted", "000004.ldb", in: source)
    }
    XCTAssertEqual(report.retries, 1)
    let folder = try XCTUnwrap(data[a]?.folder)
    XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Local Extension Settings/\(a)/000004.ldb").path))
  }

  /// Seeding puts each store in the profile, never over data the profile already has (a non-empty folder), also when the
  /// folder fills while its copy is made (the extension installed meanwhile and wrote).
  func testSeedNeverOverwritesWhatTheProfileHas() throws {
    let profile = try makeProfile(ids: [a])
    let (data, _) = ImportExtensionDataSnapshot.stage(ids: [a], profile: profile, into: root.appendingPathComponent("s"), engineMajor: 158)
    let one = try XCTUnwrap(data[a])
    let dew = root.appendingPathComponent("Dew/Profile", isDirectory: true)
    try write("dew's own", "Local Extension Settings/\(a)/000009.ldb", in: dew)
    try FileManager.default.createDirectory(at: dew.appendingPathComponent("Sync Extension Settings/\(a)"), withIntermediateDirectories: true)

    let result = ImportExtensionDataSeeding.seed(one, into: dew)

    XCTAssertEqual(result.skipped, ["Local Extension Settings/\(a)"])
    XCTAssertEqual(Set(result.seeded), Set(one.stores).subtracting(result.skipped), "an empty folder is filled")
    XCTAssertTrue(result.failed.isEmpty)
    let kept = try FileManager.default.contentsOfDirectory(atPath: dew.appendingPathComponent("Local Extension Settings/\(a)").path)
    XCTAssertEqual(kept, ["000009.ldb"])
    XCTAssertTrue(FileManager.default.fileExists(atPath: dew.appendingPathComponent("Sync Extension Settings/\(a)/000003.ldb").path))
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: dew.appendingPathComponent("IndexedDB").path).filter { $0.contains(".dew-") }
    XCTAssertTrue(leftovers.isEmpty, "no temporary folder left: \(leftovers)")

    let raced = root.appendingPathComponent("Dew/Raced", isDirectory: true)
    let settings = raced.appendingPathComponent("Local Extension Settings/\(a)", isDirectory: true)
    try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
    let race = ImportExtensionDataSeeding.seed(one, into: raced) { target in
      if target.path == settings.path { try? self.write("its first write", "000001.log", in: target) }
    }
    XCTAssertEqual(race.skipped, ["Local Extension Settings/\(a)"], "filled while copied: the extension's own")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: settings.path), ["000001.log"])
    let racedLeftovers = try FileManager.default.contentsOfDirectory(atPath: settings.deletingLastPathComponent().path).filter { $0.contains(".dew-") }
    XCTAssertTrue(racedLeftovers.isEmpty, "\(racedLeftovers)")
  }

  /// The data comes only when the import reads Extensions from a Chromium browser with Passwords and logins ticked too.
  /// Otherwise nothing is staged, so the extensions carry no data and nothing is seeded.
  func testStagedOnlyWithExtensionsAndPasswordsAndLoginsFromAChromiumBrowser() async throws {
    let all: Set<ImportDataType> = [.extensions, .passwords, .cookies, .bookmarks]
    let rows: [(reading: Set<ImportDataType>, ticked: Set<ImportDataType>, browser: ImportBrowser, stages: Bool)] = [
      (all, all, .chrome, true), ([.extensions, .cookies], all, .brave, true), // passwords ticked, none counted: still stages
      (all.subtracting([.passwords, .cookies]), all.subtracting([.passwords, .cookies]), .chrome, false),
      ([.extensions, .passwords], all.subtracting([.cookies]), .chrome, false),
      (all.subtracting([.extensions]), all.subtracting([.extensions]), .chrome, false), (all, all, .safari, false),
    ]
    for row in rows {
      XCTAssertEqual(BrowserImporter.ExtensionDataStaging.wanted(reading: row.reading, ticked: row.ticked, browser: row.browser),
                     row.stages, "\(row)")
    }
    let shared = root.appendingPathComponent("Chromium/acct", isDirectory: true)
    let seeder = seeder(freshDefaults(), profiles: [.shared: shared])
    let results = await seeder.seed(ImportedExtension(id: a, name: "A"))
    XCTAssertTrue(results.isEmpty)
    XCTAssertTrue(seeder.records.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: shared.path), "nothing put in the profile")
  }

  // MARK: The seeder around the installs

  private func seeder(_ defaults: UserDefaults, profiles: [ProfileKind: URL], installed: @escaping () -> Set<String> = { [] }) -> ImportExtensionDataSeeder {
    ImportExtensionDataSeeder(account: "acct", defaults: defaults, profileFolder: { profiles[$0] }, installedInShared: { installed().contains($0) })
  }

  private func freshDefaults() -> UserDefaults {
    let name = "ImportExtensionDataTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    addTeardownBlock { defaults.removePersistentDomain(forName: name) }
    return defaults
  }

  /// One extension imported from two source profiles: each profile's data into its own Dew profile, before the
  /// install. Added: staging goes, the seeded data stays as its own. Not on the store, or declined: staging goes and
  /// the seeded data comes out. Its store page opened instead: the seeded data stays for an Add there. Cut off (a quit,
  /// the account closing): staging and seeded data stay for the run the next launch resumes.
  func testSeedsEachProfileThenCleansUpByOutcome() async throws {
    let source = try makeProfile(ids: [a, b])
    let staging = root.appendingPathComponent("Imported extension data/run", isDirectory: true)
    func imported(_ id: String) throws -> ImportedExtension {
      var ext = ImportedExtension(id: id, name: id)
      let personal = ImportExtensionDataSnapshot.stage(ids: [id], profile: source, into: staging.appendingPathComponent("p1"), engineMajor: 158).data[id]!
      var work = ImportExtensionDataSnapshot.stage(ids: [id], profile: source, into: staging.appendingPathComponent("p2"), engineMajor: 158).data[id]!
      work.isolatedProfileID = "work"
      ext.data = [personal, work]
      return ext
    }
    let shared = root.appendingPathComponent("Chromium/acct", isDirectory: true)
    let isolated = root.appendingPathComponent("Chromium/acct.Isolated-1", isDirectory: true)
    let defaults = freshDefaults()
    let seeder = seeder(defaults, profiles: [.shared: shared, .isolated(id: "work"): isolated])
    let fm = FileManager.default
    func has(_ profile: URL, _ id: String) -> Bool { fm.fileExists(atPath: profile.appendingPathComponent("Local Extension Settings/\(id)/000003.ldb").path) }

    let added = try imported(a)
    let results = await seeder.seed(added)
    XCTAssertEqual(results.map(\.seeded.count), [4, 4])
    XCTAssertTrue(has(shared, a) && has(isolated, a))
    XCTAssertEqual(seeder.records.map(\.id), [a, a])
    seeder.added(added)
    XCTAssertTrue(has(shared, a) && has(isolated, a), "its data now")
    XCTAssertTrue(seeder.records.isEmpty)
    XCTAssertFalse(added.data.contains { fm.fileExists(atPath: $0.folder.path) }, "staging goes")

    let gone = try imported(b)
    await seeder.seed(gone)
    seeder.notAdded(gone, state: .notOnStore)
    XCTAssertFalse(has(shared, b) || has(isolated, b), "not coming: what was seeded comes out")
    XCTAssertTrue(seeder.records.isEmpty)
    XCTAssertFalse(gone.data.contains { fm.fileExists(atPath: $0.folder.path) })
    XCTAssertTrue(has(shared, a), "another extension's data is left alone")

    let page = try imported(b)
    await seeder.seed(page)
    seeder.notAdded(page, state: .storePage)
    XCTAssertTrue(has(shared, b), "its store page opened: an Add there finds it")
    XCTAssertEqual(seeder.records.count, 2, "until the launch sweep")
    XCTAssertFalse(page.data.contains { fm.fileExists(atPath: $0.folder.path) })
    seeder.notAdded(page, state: .declined)
    XCTAssertFalse(has(shared, b) || has(isolated, b), "declined: out")

    // Cut off by a quit or the account closing: its staging and what was seeded stay for the resumed run.
    let cut = try imported(b)
    await seeder.seed(cut)
    seeder.notAdded(cut, state: .stopped)
    XCTAssertTrue(cut.data.allSatisfy { fm.fileExists(atPath: $0.folder.path) }, "staging kept")
    XCTAssertTrue(has(shared, b) && has(isolated, b))
    XCTAssertEqual(seeder.records.count, 2)
    let resumed = await seeder.seed(cut)
    XCTAssertTrue(resumed.allSatisfy { $0.seeded.isEmpty }, "the resumed run finds it there and adds nothing over it")
  }

  /// Already installed in the shared profile: nothing goes there (its own data stays as it is).
  func testNothingSeededIntoTheSharedProfileWhenItsAlreadyInstalled() async throws {
    let source = try makeProfile(ids: [a])
    var ext = ImportedExtension(id: a, name: "A")
    ext.data = [ImportExtensionDataSnapshot.stage(ids: [a], profile: source, into: root.appendingPathComponent("s"), engineMajor: 158).data[a]!]
    let shared = root.appendingPathComponent("Chromium/acct", isDirectory: true)
    let seeder = seeder(freshDefaults(), profiles: [.shared: shared], installed: { [self] in [a] })
    let results = await seeder.seed(ext)
    XCTAssertEqual(results.first?.skipped.count, 4)
    XCTAssertFalse(FileManager.default.fileExists(atPath: shared.appendingPathComponent("Local Extension Settings").path))
  }

  /// At launch: seeded data of an extension still not installed after 7 days comes out; an installed one's stays (its
  /// record goes); a recent one waits. Staging no pending install needs goes once a day old; needed or fresh stays.
  func testLaunchSweep() throws {
    let defaults = freshDefaults()
    let profile = root.appendingPathComponent("Chromium/acct", isDirectory: true)
    let now = Date()
    let old = now.addingTimeInterval(-8 * 86_400), recent = now.addingTimeInterval(-2 * 86_400)
    let c = String(repeating: "c", count: 32)
    var records: [ImportExtensionDataSeeder.Record] = []
    for (id, date) in [(a, old), (b, old), (c, recent)] {
      try write("x", "Local Extension Settings/\(id)/1.ldb", in: profile)
      records.append(.init(account: "acct", id: id, profileFolder: profile, stores: ["Local Extension Settings/\(id)"], date: date))
    }
    records.append(.init(account: "other", id: a, profileFolder: profile, stores: ["Local Extension Settings/\(a)"], date: old))
    defaults.set(try JSONEncoder().encode(records), forKey: ImportExtensionDataSeeder.recordKey)
    let stagingRoot = root.appendingPathComponent("Imported extension data", isDirectory: true)
    for run in ["needed", "stale", "fresh"] { try write("x", "\(run)/p/\(a)/f", in: stagingRoot) }
    let dayOld = now.addingTimeInterval(-2 * 86_400)
    for run in ["needed", "stale"] {
      try FileManager.default.setAttributes([.modificationDate: dayOld], ofItemAtPath: stagingRoot.appendingPathComponent(run).path)
    }

    let seeder = seeder(defaults, profiles: [:], installed: { [self] in [b] })
    seeder.sweep(stagingRoot: stagingRoot, keep: [stagingRoot.appendingPathComponent("needed/p/\(a)")], now: now)

    let fm = FileManager.default
    XCTAssertFalse(fm.fileExists(atPath: profile.appendingPathComponent("Local Extension Settings/\(a)").path), "never came: out")
    XCTAssertTrue(fm.fileExists(atPath: profile.appendingPathComponent("Local Extension Settings/\(b)").path), "installed: its own")
    XCTAssertTrue(fm.fileExists(atPath: profile.appendingPathComponent("Local Extension Settings/\(c)").path), "recent: waits")
    XCTAssertEqual(seeder.records.map { "\($0.account) \($0.id)" }.sorted(), ["acct \(c)", "other \(a)"])
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: stagingRoot.path).sorted(), ["fresh", "needed"])
  }
}
