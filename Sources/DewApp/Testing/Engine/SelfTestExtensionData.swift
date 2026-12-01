#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// `extdata` (no network): an imported extension's own data put into its profiles before it's installed there
/// (`ImportExtensionDataSnapshot`, `ImportExtensionDataSeeder`).
///
/// The data-probe extension writes chrome.storage (local, sync), IndexedDB and localStorage in the shared profile. Its
/// folders are staged from that profile while Chrome has them open (as from a running browser), and it's uninstalled
/// (Chrome deletes its data). The seeder puts the staged copy into the shared profile and into an isolated profile not
/// opened yet (the engine's `profileFolder` opens it), then it's installed again from the same folder (the same id) and
/// mirrored into the isolated profile. What its first run sees is checked in both; seeding again once it's installed
/// changes nothing; localStorage (one database for every origin) isn't carried.
extension SelfTestRunner {
  var dataProbeExtensionURL: URL { probeExtensionURL.deletingLastPathComponent().appendingPathComponent("data-probe") }

  func suiteExtensionData() async {
    let ext = engine.extensions
    let fm = FileManager.default
    let work = fm.temporaryDirectory.appendingPathComponent("dew-extdata-\(UUID().uuidString)", isDirectory: true)
    let folder = work.appendingPathComponent("data-probe", isDirectory: true)
    defer { try? fm.removeItem(at: work) }
    do {
      try fm.createDirectory(at: work, withIntermediateDirectories: true)
      try fm.copyItem(at: dataProbeExtensionURL, to: folder)
    } catch {
      check("extdata-setup", false, "\(error)")
      return
    }

    func openPage(_ id: String, profile: ProfileKind = .shared) async -> HarnessTab? {
      guard let url = URL(string: "chrome-extension://\(id)/page.html") else { return nil }
      let tab = harness.newTab(url: url, profile: profile)
      _ = await waitLoaded(tab.handle)
      let ready = await evalWait(tab.handle, "typeof window.readAll", equals: "\"function\"", timeout: 8)
      return ready == "\"function\"" ? tab : nil
    }
    func readAll(_ tab: HarnessTab) async -> [String: Any] {
      guard let raw = await eval(tab.handle, "window.readAll()"),
            let inner = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)),
            let object = try? JSONSerialization.jsonObject(with: Data(inner.utf8)) as? [String: Any] else { return [:] }
      return object
    }

    guard let id = try? await ext.loadUnpacked(at: folder) else {
      check("extdata-load", false, "loadUnpacked failed")
      return
    }
    await sleepSeconds(1)  // its service worker's onInstalled writes its defaults
    guard let first = await openPage(id) else {
      check("extdata-page", false, "page.html not ready")
      return
    }
    let tag = "seeded-\(Int(Date().timeIntervalSince1970))"
    let wrote = await eval(first.handle, "window.writeAll('\(tag)')")
    let before = await readAll(first)
    check("extdata-written", wrote == "\"ok\"" && (before["local"] as? [String: Any])?["token"] as? String == tag, "\(before)")

    // The engine names the shared profile's folder: where its chrome.storage is.
    guard let shared = await ext.profileFolder(for: .shared),
          fm.fileExists(atPath: shared.appendingPathComponent("Local Extension Settings/\(id)").path) else {
      let shared = await ext.profileFolder(for: .shared)
      check("extdata-profile-folder", false, "shared=\(shared?.path ?? "nil")")
      return
    }
    check("extdata-profile-folder", true, shared.lastPathComponent)

    // Staged while Chrome has its folders open, as from a browser that's running.
    let (staged, report) = ImportExtensionDataSnapshot.stage(ids: [id], profile: shared, into: work.appendingPathComponent("staging/p"),
                                                             engineMajor: DewEngineBootstrap.chromiumMajorVersion)
    progress("extdata staged: \(report.line) stores=\(staged[id]?.stores ?? [])")
    guard let personal = staged[id], personal.stores.count >= 3 else {
      check("extdata-staged", false, report.line)
      return
    }
    check("extdata-staged", true, "\(personal.stores)")
    harness.closeTab(first)

    // Uninstalled: Chrome deletes its data.
    try? await ext.uninstall(id)
    let gone = await waitUntil(10) { personal.stores.allSatisfy { !fm.fileExists(atPath: shared.appendingPathComponent($0).path) } }
    check("extdata-uninstall-deletes", gone, "left=\(personal.stores.filter { fm.fileExists(atPath: shared.appendingPathComponent($0).path) })")

    // Into the shared profile and an isolated one not opened yet, before it's installed in either.
    let isolatedID = UUID().uuidString
    var imported = ImportedExtension(id: id, name: "Dew Data Probe")
    var other = personal
    other.isolatedProfileID = isolatedID
    imported.data = [personal, other]
    let suite = "dew-extdata-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let seeder = ImportExtensionDataSeeder(account: "selftest", defaults: defaults,
                                           profileFolder: { await ext.profileFolder(for: $0) },
                                           installedInShared: { id in ext.installed.contains { $0.id == id } })
    let seeded = await seeder.seed(imported)
    let isolatedFolder = seeder.records.first { $0.profileFolder != shared }?.profileFolder
    check("extdata-seeded", seeded.map(\.seeded.count) == [personal.stores.count, personal.stores.count]
            && isolatedFolder?.lastPathComponent.contains("Isolated-") == true,
          "results=\(seeded) isolated=\(isolatedFolder?.lastPathComponent ?? "nil")")

    guard let again = try? await ext.loadUnpacked(at: folder) else {
      check("extdata-reinstall", false, "loadUnpacked failed")
      return
    }
    check("extdata-same-id", again == id, "\(again) vs \(id)")
    await sleepSeconds(1.5)
    guard let second = await openPage(again) else {
      check("extdata-page-again", false, "page.html not ready")
      return
    }
    let after = await readAll(second)
    progress("extdata after: \(after)")
    let local = after["local"] as? [String: Any] ?? [:]
    let theme = (local["settings"] as? [String: Any])?["theme"] as? String
    let installs = local["installs"] as? [String] ?? []
    check("extdata-storage-local", local["token"] as? String == tag && theme == tag, "token=\(local["token"] ?? "nil") theme=\(theme ?? "nil")")
    check("extdata-first-run-sees-it", installs == ["install", "install"], "installs=\(installs) (its onInstalled ran on the copied data)")
    check("extdata-storage-sync", (after["sync"] as? [String: Any])?["syncToken"] as? String == tag, "\(after["sync"] ?? "nil")")
    check("extdata-indexeddb", after["idb"] as? String == tag, "\(after["idb"] ?? "nil")")
    // One database for every origin, open while the profile is: not carried, so it starts empty.
    check("extdata-localstorage-not-carried", after["ls"] is NSNull || after["ls"] == nil, "\(after["ls"] ?? "nil")")
    harness.closeTab(second)

    // Installed now: seeding again changes nothing (the shared profile has it; the isolated one has data).
    let twice = await seeder.seed(imported)
    check("extdata-never-over-its-data", twice.allSatisfy { $0.seeded.isEmpty && $0.skipped.count == personal.stores.count }, "\(twice)")

    // Mirrored into the isolated profile, its copy there starts with the seeded data too.
    ext.isolatedProfileExtensions = { $0 == isolatedID ? [id] : [] }
    defer { ext.isolatedProfileExtensions = nil }
    let syncs = DewEngineBootstrap.isolatedExtensionSyncState(engine).count
    ext.isolatedProfileExtensionsDidChange()
    let report2 = await waitIsolatedSync(after: syncs, profileID: isolatedID, timeout: 60)
    let mirrored = await waitUntilAsync(20) {
      (await DewEngineBootstrap.isolatedProfileExtensions(self.engine, profileID: isolatedID) ?? []).contains { $0.id == id && $0.isEnabled }
    }
    if mirrored, let third = await openPage(id, profile: .isolated(id: isolatedID)) {
      await sleepSeconds(1)
      let iso = await readAll(third)
      let isoLocal = iso["local"] as? [String: Any] ?? [:]
      check("extdata-isolated", isoLocal["token"] as? String == tag && iso["idb"] as? String == tag
              && (isoLocal["installs"] as? [String]) == ["install", "install"], "\(iso)")
      harness.closeTab(third)
    } else {
      check("extdata-isolated", false, "mirrored=\(mirrored) sync=\(report2 ?? [])")
    }
    ext.isolatedProfileExtensions = nil
    try? await ext.uninstall(id)
    seeder.added(imported)
    defaults.removePersistentDomain(forName: suite)
  }
}
