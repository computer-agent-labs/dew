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

    func install(_ id: String, manifest: String, name: String) async -> (installed: Bool, result: String) {
      calls.append("install \(id) \(manifest)")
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
    installer.willInstall = { events.append("will \($0.id)") }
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
    XCTAssertEqual(events, [
      "will same", "did same",
      "will more",
      "will gone", "not gone storePage=false",
      "will older", "did older",
      "ask more [\"Change all websites\"]", "did more",
    ])
    XCTAssertEqual(installer.items.map(\.state), [.added, .added, .notOnStore, .added])
    XCTAssertEqual(installer.addedCount, 3)
    XCTAssertEqual(installer.notAdded.map(\.id), ["gone"])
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
