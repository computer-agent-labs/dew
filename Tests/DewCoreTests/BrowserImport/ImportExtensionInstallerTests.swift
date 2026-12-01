import XCTest
@testable import DewCore

@MainActor
final class ImportExtensionInstallerTests: XCTestCase {
  /// Chrome's check as measured: the install goes through when the current version's lines are all among the
  /// manifest's, else "Manifest file is invalid"; an id the store doesn't have fails to download.
  final class FakeStore: WebStoreInstalling {
    var current: [String: String] = [:]          // id → the store's current manifest
    var unreachable = false
    var installed: [String] = []
    var calls: [String] = []
    /// The engine's account closes as this one installs.
    var accountClosesAt: String?
    /// What the engine answers there.
    var stopsWith = "account closed"
    /// The engine stopped waiting for these, then they landed.
    var landsLate: Set<String> = []

    func install(_ id: String, manifest: String, name: String) async -> (installed: Bool, result: String) {
      calls.append("install \(id) \(manifest)")
      if id == accountClosesAt { return (false, stopsWith) }
      if landsLate.contains(id) { return (false, "error:timed out") }
      guard let current = current[id], !unreachable else { return (false, "error:Download interrupted") }
      let needed = lines(current), offered = lines(manifest)
      guard needed.allSatisfy(offered.contains) else { return (false, "error:Manifest file is invalid") }
      installed.append(id)
      return (true, "ok")
    }

    func currentManifest(_ id: String) async -> WebStoreManifest.Lookup {
      calls.append("fetch \(id)")
      if unreachable { return .unreachable }
      return current[id].map { .manifest($0) } ?? .notOnStore
    }

    func permissionWarnings(forManifest manifest: String) async -> [String]? { lines(manifest) }

    func isInstalled(_ id: String) async -> Bool { installed.contains(id) || landsLate.contains(id) }

    /// A manifest here is its permission lines, comma separated.
    private func lines(_ manifest: String) -> [String] { manifest.split(separator: ",").map(String.init) }
  }

  private func ext(_ id: String, _ manifest: String?, on: Bool = true) -> ImportedExtension {
    ImportedExtension(id: id, name: id.uppercased(), manifest: manifest, isEnabled: on)
  }

  func testInstallsEachInTurnAndAsksOnlyForMoreAfterTheOthers() async {
    let store = FakeStore()
    store.current = ["same": "Read history", "older": "Read history", "more": "Read history,Change all websites"]
    let installer = ImportExtensionInstaller(extensions: [
      ext("same", "Read history"), ext("more", "Read history"), ext("gone", "Read history"), ext("older", "Read history,Tabs"),
    ], store: store)
    var events: [String] = []
    installer.willInstall = { events.append("will \($0.id)"); return true }
    installer.prepare = { events.append("prepare \($0.id) calls=\(store.calls.count)") }
    installer.didInstall = { events.append("did \($0.id)") }
    installer.didNotInstall = { events.append("not \($0.id) storePage=\($1)") }
    installer.askApproval = { ext, lines in
      events.append("ask \(ext.id) \(lines)")
      return true
    }
    installer.openStorePage = { events.append("page \($0)") }
    var finished = false
    installer.onFinished = { finished = true }

    await installer.run()

    XCTAssertTrue(finished)
    XCTAssertEqual(store.installed, ["same", "older", "more"], "the one asking for more goes last, after its OK")
    XCTAssertTrue(installer.unfinished.isEmpty)
    // Each one's own data goes in before its first install call (and only before the first).
    XCTAssertEqual(events, [
      "will same", "prepare same calls=0", "did same",
      "will more", "prepare more calls=1",
      "will gone", "prepare gone calls=3", "not gone storePage=false",
      "will older", "prepare older calls=5", "did older",
      "ask more [\"Change all websites\"]", "did more",
    ])
    XCTAssertEqual(installer.items.map(\.state), [.added, .added, .notOnStore, .added])
    XCTAssertEqual(installer.addedCount, 3)
    XCTAssertEqual(installer.shown.map(\.id), ["same", "more", "older"], "the one not on the store has no row")
    XCTAssertEqual(installer.total, 3, "and isn't counted")
    XCTAssertEqual(installer.handledCount, 3)
    XCTAssertTrue(installer.notAdded.isEmpty, "nor named in the end toast")
    XCTAssertTrue(store.calls.contains("install more Read history,Change all websites"), "installed with the current manifest")
  }

  func testDeclinedStaysOutAndUnreachableOpensTheStorePage() async {
    let store = FakeStore()
    store.current = ["more": "Change all websites"]
    let installer = ImportExtensionInstaller(extensions: [ext("more", "Read history")], store: store)
    var notInstalled: [String] = []
    installer.didNotInstall = { notInstalled.append("\($0.id) \($1)") }
    installer.askApproval = { _, _ in false }
    await installer.run()
    XCTAssertEqual(installer.items.map(\.state), [.declined])
    XCTAssertTrue(installer.notAdded.isEmpty, "a denied prompt is the person's answer: not named as not added")
    XCTAssertEqual(notInstalled, ["more false"])
    XCTAssertTrue(store.installed.isEmpty)

    store.unreachable = true
    let offline = ImportExtensionInstaller(extensions: [ext("more", "Change all websites")], store: store)
    var pages: [String] = []
    offline.openStorePage = { pages.append($0) }
    offline.didNotInstall = { notInstalled.append("\($0.id) \($1)") }
    await offline.run()
    XCTAssertEqual(offline.items.map(\.state), [.storePage])
    XCTAssertEqual(pages, ["more"])
    XCTAssertEqual(notInstalled.last, "more true")
  }

  /// No manifest to go by (the copy's didn't read): the current one's, every line asked about.
  func testWithoutTheCopysManifestEverythingIsAsked() async {
    let store = FakeStore()
    store.current = ["bare": "Read history"]
    let installer = ImportExtensionInstaller(extensions: [ext("bare", nil)], store: store)
    var asked: [[String]] = []
    installer.askApproval = { asked.append($1); return true }
    await installer.run()
    XCTAssertEqual(asked, [["Read history"]])
    XCTAssertEqual(installer.items.map(\.state), [.added])
  }

  /// Offline: the first one finds the store unreachable; the rest go straight to their store pages, never tried.
  func testOnceTheStoreIsUnreachableTheRestAreNotTried() async {
    let store = FakeStore()
    store.unreachable = true
    let installer = ImportExtensionInstaller(extensions: [ext("a", "x"), ext("b", "x"), ext("c", "x", on: false)], store: store)
    var pages: [String] = []
    installer.openStorePage = { pages.append($0) }
    await installer.run()
    XCTAssertEqual(installer.items.map(\.state), [.storePage, .storePage, .storePage])
    XCTAssertEqual(pages, ["a", "b", "c"])
    XCTAssertEqual(installer.notAdded.map(\.id), ["a", "b", "c"], "the end toast names those whose store page opened")
    XCTAssertEqual(store.calls, ["install a x", "fetch a"], "only the first tried")
    XCTAssertTrue(installer.isFinished)
  }

  /// The account closes mid-import: the rest stay out, nothing opens, no toast (`onFinished` isn't called), and it
  /// isn't left "adding".
  func testTheAccountClosingStopsIt() async {
    let store = FakeStore()
    store.current = ["a": "x", "b": "x", "c": "x", "more": "x,y"]
    store.accountClosesAt = "c"
    let installer = ImportExtensionInstaller(extensions: [ext("more", "x"), ext("a", "x"), ext("c", "x"), ext("b", "x")], store: store)
    var pages: [String] = [], notInstalled: [String] = [], asked = false, finished = false
    installer.openStorePage = { pages.append($0) }
    installer.didNotInstall = { ext, _ in notInstalled.append(ext.id) }
    installer.askApproval = { _, _ in asked = true; return true }
    installer.onFinished = { finished = true }
    await installer.run()
    XCTAssertEqual(installer.items.map(\.state), [.stopped, .added, .stopped, .stopped])
    XCTAssertEqual(installer.stopReason, "account closed")
    XCTAssertFalse(installer.resumesLater, "the account's record goes: nothing resumes")
    XCTAssertEqual(installer.unfinished.map(\.id), ["more", "c", "b"], "what a later launch would pick up")
    XCTAssertEqual(notInstalled, ["more", "c", "b"])
    XCTAssertTrue(installer.notAdded.isEmpty, "nothing for a toast: a stopped run never shows one")
    XCTAssertTrue(pages.isEmpty)
    XCTAssertFalse(asked)
    XCTAssertFalse(finished)
    XCTAssertTrue(installer.isFinished)
    XCTAssertFalse(installer.isRunning)
    XCTAssertFalse(store.calls.contains("install b x"))

    // Dew quitting (or the engine going away) stops it the same way, but what's left is installed at the next launch.
    for reason in ["quitting", "engine gone"] {
      let quitting = FakeStore()
      quitting.current = ["a": "x", "b": "x"]
      quitting.accountClosesAt = "a"
      quitting.stopsWith = reason
      let cut = ImportExtensionInstaller(extensions: [ext("a", "x"), ext("b", "x")], store: quitting)
      await cut.run()
      XCTAssertEqual(cut.stopReason, reason)
      XCTAssertTrue(cut.resumesLater, reason)
      XCTAssertEqual(cut.unfinished.map(\.id), ["a", "b"], "\(reason): left for the next launch")
    }
  }

  /// The engine stopped waiting, then it landed: it's in, with no store page.
  func testALateInstallCountsAsAdded() async {
    let store = FakeStore()
    store.current = ["slow": "x"]
    store.landsLate = ["slow"]
    let installer = ImportExtensionInstaller(extensions: [ext("slow", "x", on: false)], store: store)
    var pages: [String] = [], added: [String] = []
    installer.openStorePage = { pages.append($0) }
    installer.didInstall = { added.append($0.id) }
    await installer.run()
    XCTAssertEqual(installer.items.map(\.state), [.added])
    XCTAssertEqual(added, ["slow"])
    XCTAssertTrue(pages.isEmpty)
    XCTAssertFalse(installer.items[0].landsOn)
  }

  /// One already picked as Dew's lands on even when it was off: the row says "Added", not "Added, off".
  func testWhereItLandsComesFromWillInstall() async {
    let store = FakeStore()
    store.current = ["pm": "x"]
    let installer = ImportExtensionInstaller(extensions: [ext("pm", "x", on: false)], store: store)
    installer.willInstall = { _ in true }
    await installer.run()
    XCTAssertTrue(installer.items[0].landsOn)
  }

  func testRunsOnce() async {
    let store = FakeStore()
    store.current = ["a": "x"]
    let installer = ImportExtensionInstaller(extensions: [ext("a", "x")], store: store)
    await installer.run()
    await installer.run()
    XCTAssertEqual(store.installed, ["a"])
    XCTAssertTrue(installer.isFinished)
    XCTAssertEqual(installer.handledCount, 1)
  }
}
