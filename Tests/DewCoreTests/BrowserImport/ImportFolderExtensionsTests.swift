import XCTest
@testable import DewCore

@MainActor
final class ImportFolderExtensionsTests: XCTestCase {
  final class FakeLoader: FolderExtensionLoading {
    var loaded: [String] = []          // folder paths
    var removed: [String] = []
    var missing: Set<String> = []      // folder paths gone
    var refuse: [String: String] = [:] // folder path → Chrome's reason
    var ids: [String: String] = [:]    // folder path → the id Chrome gives (default: the extension's own)
    var removeFails = false
    var expected: [String: String] = [:]
    var preinstalled: Set<String> = []

    func installedIDs() -> Set<String> { preinstalled }

    func load(_ folder: URL) async -> Result<String, FolderExtensionLoadError> {
      if let reason = refuse[folder.path] { return .failure(FolderExtensionLoadError(reason)) }
      loaded.append(folder.path)
      return .success(ids[folder.path] ?? expected[folder.path] ?? "")
    }

    func remove(_ id: String) async -> Bool {
      removed.append(id)
      return !removeFails
    }

    func folderExists(_ folder: URL) -> Bool { !missing.contains(folder.path) }
  }

  private func ext(_ id: String, on: Bool = true, manifest: String? = nil) -> ImportedExtension {
    ImportedExtension(id: id, name: id.uppercased(), manifest: manifest, isEnabled: on, folder: URL(fileURLWithPath: "/dev/\(id)"))
  }

  private func offer(_ list: [ImportedExtension], _ loader: FakeLoader) -> ImportFolderExtensions {
    for e in list { loader.expected["/dev/\(e.id)"] = e.id }
    return ImportFolderExtensions(extensions: list, loader: loader)
  }

  func testOnlyFoldersAreOfferedUntickedWithTheirLines() {
    let store = ImportedExtension(id: "store", name: "Store", manifest: "{}")
    let manifest = #"{"permissions": ["nativeMessaging"], "host_permissions": ["<all_urls>"]}"#
    let offer = ImportFolderExtensions(extensions: [store, ext("tool", manifest: manifest)], loader: FakeLoader())
    XCTAssertEqual(offer.items.map(\.id), ["tool"])
    XCTAssertEqual(offer.items.first?.state, .offered)
    XCTAssertFalse(offer.items.first?.state.isTicked ?? true)
    XCTAssertEqual(offer.items.first?.lines, [ExtensionPermissionMessages.allSites, "Communicate with cooperating native applications"])
    XCTAssertEqual(offer.items.first?.folderName, "tool")
  }

  func testATickLoadsTheFolderWhereItShouldLandAndUntickingTakesItOut() async {
    let loader = FakeLoader()
    let offer = offer([ext("tool"), ext("off", on: false)], loader)
    var events: [String] = []
    offer.willLoad = { events.append("will \($0.id)"); return $0.isEnabled }
    offer.didLoad = { events.append("did \($0.id) as \($1)") }
    offer.didNotLoad = { events.append("not \($0.id)") }

    await offer.toggle("tool")
    XCTAssertEqual(offer.items[0].state, .added)
    XCTAssertTrue(offer.items[0].landsOn)
    XCTAssertEqual(loader.loaded, ["/dev/tool"])
    await offer.toggle("off")
    XCTAssertEqual(offer.items[1].state, .added)
    XCTAssertFalse(offer.items[1].landsOn, "off in the other browser: comes over off")
    XCTAssertEqual(offer.addedCount, 2)

    await offer.toggle("tool")
    XCTAssertEqual(offer.items[0].state, .offered)
    XCTAssertEqual(loader.removed, ["tool"])
    XCTAssertEqual(events, ["will tool", "did tool as tool", "will off", "did off as off", "not tool"])
  }

  func testAFolderGoneOrRefusedSaysWhyAndAddTriesAgain() async {
    let loader = FakeLoader()
    loader.missing = ["/dev/gone"]
    loader.refuse = ["/dev/bad": "Manifest file is missing or unreadable.", "/dev/engine": "extension management unavailable"]
    let offer = offer([ext("gone"), ext("bad"), ext("engine")], loader)
    var notLoaded: [String] = []
    offer.didNotLoad = { notLoaded.append($0.id) }
    await offer.toggle("gone")
    await offer.toggle("bad")
    await offer.toggle("engine")
    XCTAssertEqual(offer.items.map(\.state), [.failed("Its folder isn't there any more"), .failed("Manifest file is missing or unreadable"),
                                              .failed("Couldn't load it")])
    XCTAssertEqual(loader.loaded, [], "a folder that's gone isn't loaded")
    XCTAssertEqual(notLoaded, ["bad", "engine"])
    loader.missing = []
    await offer.toggle("gone")
    XCTAssertEqual(offer.items[0].state, .added, "Add again: the folder is back")
    XCTAssertEqual(loader.removed, [], "nothing taken out")
  }

  /// Chrome gave another id (the folder's path read differently): it's added under that id, and taken out under it.
  func testAnotherIDIsTheOneTakenOut() async {
    let loader = FakeLoader()
    let offer = offer([ext("tool")], loader)
    loader.ids["/dev/tool"] = "other"
    var events: [String] = []
    offer.didLoad = { events.append("did \($0.id) as \($1)") }
    offer.didNotLoad = { events.append("not \($0.id)") }
    await offer.toggle("tool")
    XCTAssertEqual(offer.items[0].state, .added)
    XCTAssertEqual(events, ["not tool", "did tool as other"])
    await offer.toggle("tool")
    XCTAssertEqual(loader.removed, ["other"])
  }

  /// The id that came back was already in Dew (the person's own copy): shown added, and unticking leaves it.
  func testACopyAlreadyInDewIsNeverTakenOut() async {
    let loader = FakeLoader()
    loader.preinstalled = ["tool"]
    let offer = offer([ext("tool")], loader)
    var events: [String] = []
    offer.didLoad = { events.append("did \($0.id) as \($1)") }
    offer.didNotLoad = { events.append("not \($0.id)") }
    await offer.toggle("tool")
    XCTAssertEqual(offer.items[0].state, .added)
    XCTAssertEqual(events, ["not tool"], "where it lands stays as it was")
    XCTAssertFalse(offer.canTurnOff("tool"))
    await offer.toggle("tool")
    XCTAssertEqual(offer.items[0].state, .added, "still in Dew")
    XCTAssertEqual(loader.removed, [], "the person's own copy stays")
  }

  /// The page opened again later: what's in Dew shows added, and only what Dew added from here can be turned off; one taken
  /// out elsewhere is offered again.
  func testReopenedStartsFromDewsListAndFollowsIt() async {
    let loader = FakeLoader()
    let list = [ext("mine"), ext("theirs"), ext("new")]
    for e in list { loader.expected["/dev/\(e.id)"] = e.id }
    let offer = ImportFolderExtensions(extensions: list, loader: loader, installed: ["mine", "theirs"],
                                       owned: ["mine": "mine", "gone": "gone"])
    XCTAssertEqual(offer.items.map(\.state), [.added, .added, .offered])
    XCTAssertEqual(offer.ownedIDs, ["mine"])
    XCTAssertTrue(offer.canTurnOff("mine"))
    XCTAssertFalse(offer.canTurnOff("theirs"))
    var changes = 0
    offer.didChange = { changes += 1 }
    await offer.toggle("mine")
    XCTAssertEqual(loader.removed, ["mine"])
    XCTAssertEqual(changes, 1)
    offer.reconcile(installed: ["new"])
    XCTAssertEqual(offer.items.map(\.state), [.offered, .offered, .added], "taken out elsewhere / added elsewhere")
    XCTAssertFalse(offer.canTurnOff("new"))
    XCTAssertEqual(changes, 1, "nothing of Dew's dropped: nothing to save")
  }

  /// Uninstalled elsewhere while the page knows it: no longer Dew's, saved at once (`didChange`).
  func testOneUninstalledElsewhereIsNoLongerDews() {
    let offer = ImportFolderExtensions(extensions: [ext("tool")], loader: FakeLoader(), installed: ["tool"], owned: ["tool": "tool"])
    var changes = 0
    offer.didChange = { changes += 1 }
    offer.reconcile(installed: [])
    XCTAssertEqual(offer.owned, [:])
    XCTAssertEqual(changes, 1)
    offer.reconcile(installed: ["tool"])
    XCTAssertEqual(offer.items[0].state, .added, "loaded again by hand: added")
    XCTAssertFalse(offer.canTurnOff("tool"), "but not Dew's to take out")
  }

  /// Installed under another id (Chrome read the folder's path differently): it shows added after a relaunch, and that id
  /// is the one taken out.
  func testAnotherInstalledIDSurvivesARelaunch() async {
    let loader = FakeLoader()
    let offer = ImportFolderExtensions(extensions: [ext("tool")], loader: loader, installed: ["other"], owned: ["tool": "other"])
    XCTAssertEqual(offer.items[0].state, .added)
    XCTAssertEqual(offer.installedID(of: "tool"), "other")
    await offer.toggle("tool")
    XCTAssertEqual(loader.removed, ["other"])
  }

  func testSetProfilesRetargetsWhereTheyLand() {
    let personal = UUID(), work = UUID(), school = UUID()
    let offer = ImportFolderExtensions(extensions: [ext("tool"), ext("off", on: false)], loader: FakeLoader())
    XCTAssertEqual(offer.items.map(\.ext.profiles), [[], []], "every profile until one is picked")
    // `afterWorkDeleted`: where Add lands them once Work is deleted (`landing(among:)`, what the page says too): the
    // profiles left, or every profile when none is; off there stays off.
    let cases: [(String, Set<UUID>, on: [Set<UUID>], afterWorkDeleted: (Set<UUID>, on: [Set<UUID>]))] = [
      ("one", [work], on: [[work], []], afterWorkDeleted: ([], on: [[], []])),
      ("several", [work, school], on: [[work, school], []], afterWorkDeleted: ([school], on: [[school], []])),
      ("all profiles again", [], on: [[], []], afterWorkDeleted: ([], on: [[], []])),
    ]
    for (label, profiles, on, afterWorkDeleted) in cases {
      offer.setProfiles(profiles, for: ["tool", "off"])
      XCTAssertEqual(offer.items.map(\.ext.profiles), [profiles, profiles], label)
      XCTAssertEqual(offer.items.map(\.ext.onProfiles), on, "\(label): off there, off here")
      let landed = offer.items.map { $0.ext.landing(among: [personal, school]) }
      XCTAssertEqual(landed.map(\.profiles), [afterWorkDeleted.0, afterWorkDeleted.0], "\(label), Work deleted")
      XCTAssertEqual(landed.map(\.onProfiles), afterWorkDeleted.on, "\(label), Work deleted: off there, off here")
      XCTAssertEqual(landed.map(\.isEnabled), [true, false], "\(label), Work deleted: on or off as it came")
    }
  }

  func testATakeOutChromeRefusedKeepsItAdded() async {
    let loader = FakeLoader()
    let offer = offer([ext("tool")], loader)
    await offer.toggle("tool")
    loader.removeFails = true
    await offer.toggle("tool")
    XCTAssertEqual(offer.items[0].state, .added)
  }
}
