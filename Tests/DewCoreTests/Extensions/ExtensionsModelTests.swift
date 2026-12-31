import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import DewCore

@MainActor
final class ExtensionsModelTests: XCTestCase {
  private var controller: MockExtensionsController!
  private var model: ExtensionsModel!
  private let work = UUID()
  private let home = UUID()
  private let onePassword = "aeblfdkhhhdcdjpifhhbdiojplfjncoa"
  private let ubol = "ddkjiahejlhfcafbddmgiahcphecmpfh"
  private let grammar = "mock.unpacked.example"
  /// Another ad blocker (AdGuard's Web Store id), not one Dew's choosers list.
  private let adGuard = "bgnkhhnnamicmpeenaelnjfhikgbkllg"

  override func setUp() async throws {
    controller = MockExtensionsController()
    model = ExtensionsModel(controller: controller, persistence: InMemoryExtensionSettingsPersistence())
  }

  func testChromeEnabledExtensionsStartActiveEverywhere() {
    XCTAssertEqual(model.scope(of: onePassword, in: work), .global)
    XCTAssertEqual(model.scope(of: ubol, in: work), .global)
    XCTAssertEqual(model.scope(of: grammar, in: work), .disabled, "disabled in Chrome → Disabled section")
    XCTAssertEqual(model.activeExtensions(in: work).map(\.name), ["1Password", "uBlock Origin Lite"])
  }

  /// Every change to what's installed or where it's active moves `revision`, which keeps the action keys worked out
  /// from them (`ExtensionActionShortcutCache`) current: an install or update, Chrome turning one off, a scope, a pin.
  func testEveryInstallOrScopeChangeMovesTheRevision() {
    let rows: [(String, () -> Void)] = [
      ("an install", {
        self.controller.installed.append(ExtensionInfo(id: "new.one", name: "New", version: "1", description: "", isEnabled: true,
                                                       iconPNG: nil, hasPopup: true, optionsURL: nil, homepageURL: nil, isUnpacked: true,
                                                       permissions: []))
        self.model.reloadInstalled()
      }),
      ("an update", {
        self.controller.installed[0].version = "2"
        self.model.reloadInstalled()
      }),
      ("Chrome turning one off", {
        self.controller.installed[0].isEnabled = false
        self.model.reloadInstalled()
      }),
      ("a scope change", { self.model.move(self.onePassword, to: .workspace(self.work), from: self.work) }),
      ("off in a workspace", { self.model.move(self.onePassword, to: .disabled, from: self.work) }),
      ("a pin", { self.model.setPinned(self.ubol, in: self.work, pinned: true) }),
    ]
    for (what, change) in rows {
      let before = model.revision
      change()
      XCTAssertNotEqual(model.revision, before, what)
    }
  }

  func testKnownExtensionsShowTheCatalogNameOthersTheirOwn() {
    // Dew's catalog name ("1Password", not the store's "1Password – Password Manager").
    XCTAssertEqual(controller.installed.first { $0.id == onePassword }?.name, "1Password – Password Manager")
    XCTAssertEqual(model.info(onePassword)?.name, "1Password")
    XCTAssertEqual(model.info(grammar)?.name, controller.installed.first { $0.id == grammar }?.name, "unknown: its own name")
  }

  /// The hidden list: store ids Dew knows as password managers (asked about at install, by a short name, kept from agent
  /// debugging) that the pickers list only once installed. Its own, with none of the pickers' or ad blockers' ids, and no iCloud Passwords.
  func testHiddenPasswordManagersAreKnownByIdAndShortNameButNotPickersOwn() throws {
    let hidden = ExtensionDefaults.hiddenPasswordManagers
    let ids = hidden.map(\.id)
    XCTAssertFalse(hidden.isEmpty)
    XCTAssertEqual(Set(ids).count, ids.count, "each id once")
    XCTAssertEqual(Set(hidden.map(\.name)).count, hidden.count, "each name once")
    for known in hidden {
      XCTAssertTrue(ExtensionDefaults.isWebStoreID(known.id), "\(known.name): a store id")
      XCTAssertTrue(ExtensionDefaults.isKnownPasswordManager(known.id), known.name)
      XCTAssertFalse(ExtensionDefaults.isPasswordManager(known.id), "\(known.name): not one of the pickers'")
      XCTAssertFalse(ExtensionDefaults.isAdBlocker(known.id), known.name)
      XCTAssertEqual(ExtensionDefaults.displayName(id: known.id, installedName: "Store name"), known.name, "its short name")
    }
    XCTAssertTrue(Set(ids).isDisjoint(with: ExtensionDefaults.passwordManagers.map(\.id) + ExtensionDefaults.adBlockers.map(\.id)))
    XCTAssertFalse(ids.contains("pejdijmoenmkgeppbflobdenhhabjlaj"), "iCloud Passwords: not one Dew asks about")
    for known in ExtensionDefaults.passwordManagers { XCTAssertTrue(ExtensionDefaults.isKnownPasswordManager(known.id), known.name) }
    for other in [ubol, adGuard, "kbfnbcaeplbcioakkpcpgfkobkghlhen"] { XCTAssertFalse(ExtensionDefaults.isKnownPasswordManager(other)) }

    // Installed from the store, under its store name: Dew's short one, and agents can't debug a build of it.
    let first = try XCTUnwrap(hidden.first)
    controller.installed.append(ExtensionInfo(id: first.id, name: "\(first.name)® Password Manager & Digital Vault", version: "1",
                                              description: "", isEnabled: true, iconPNG: nil, hasPopup: true, optionsURL: nil,
                                              homepageURL: nil, isUnpacked: true, permissions: []))
    model.reloadInstalled()
    let info = try XCTUnwrap(model.info(first.id))
    XCTAssertEqual(info.name, first.name)
    var plain = info
    plain.name = "Vault"
    XCTAssertTrue(AgentDebugExtensions.isPasswordManager(plain, chosen: ExtensionDefaults.builtIn), "by its id, whatever it's called")
  }

  func testIsolatedProfileGetsGlobalAndWorkspaceScopedExtensions() {
    // A separate-cookies workspace's profile gets what is active there: global ∪ its own workspace scope.
    model.move(grammar, to: .workspace(work), from: work)
    model.move(ubol, to: .workspace(home), from: home)
    XCTAssertEqual(model.isolatedProfileExtensionIDs(for: work), [onePassword, grammar])
    XCTAssertEqual(model.isolatedProfileExtensionIDs(for: home), [onePassword, ubol])
    model.move(onePassword, to: .disabled, from: work)
    XCTAssertEqual(model.isolatedProfileExtensionIDs(for: work), [grammar])
  }

  func testInstallsReachEveryWorkspaceProfileAndUninstallsLeaveThem() async throws {
    // Installed outside a scoped prompt (e.g. from a private page or another profile): active everywhere, so every
    // separate-profile workspace's sync installs it — including one just given a profile of its own.
    let id = try await controller.loadUnpacked(at: URL(fileURLWithPath: "/tmp/NewExt"))
    model.reloadInstalled()
    for workspace in [work, home, UUID()] {
      XCTAssertTrue(model.isolatedProfileExtensionIDs(for: workspace).contains(id))
    }
    // Scope still decides where it is enabled.
    model.move(id, to: .workspace(home), from: home)
    XCTAssertFalse(model.isolatedProfileExtensionIDs(for: work).contains(id))
    XCTAssertTrue(model.isolatedProfileExtensionIDs(for: home).contains(id))
    try await model.uninstall(id)
    for workspace in [work, home] {
      XCTAssertFalse(model.isolatedProfileExtensionIDs(for: workspace).contains(id), "uninstalled: removed from every profile")
    }
  }

  func testSettingsChangesNotifyForIsolatedProfileSync() {
    var calls = 0
    model.onSettingsChange = { calls += 1 }
    model.move(grammar, to: .workspace(work), from: work)
    XCTAssertGreaterThan(calls, 0, "scope change → re-sync of separate-cookies workspaces")
    let afterMove = calls
    model.setPinned(grammar, in: work, pinned: true)
    XCTAssertGreaterThan(calls, afterMove)
  }

  func testPinRuleFollowsScope() {
    model.setPinned(onePassword, in: work, pinned: true)
    XCTAssertTrue(model.isPinned(onePassword, in: home), "globally active → pinned in every workspace")
    model.move(grammar, to: .workspace(work), from: work)
    model.setPinned(grammar, in: work, pinned: true)
    XCTAssertTrue(model.isPinned(grammar, in: work))
    XCTAssertFalse(model.isPinned(grammar, in: home))
    XCTAssertFalse(model.isActive(grammar, in: home))
  }

  func testActiveOrderIsUnpinnedFirstThenAlphabetical() {
    model.setPinned(ubol, in: work, pinned: true)
    XCTAssertEqual(model.activeExtensions(in: work).map(\.id), [onePassword, ubol])
    model.setPinned(onePassword, in: work, pinned: true)
    model.setPinned(ubol, in: work, pinned: false)
    XCTAssertEqual(model.activeExtensions(in: work).map(\.id), [ubol, onePassword])
    XCTAssertEqual(model.pinnedExtensions(in: work).map(\.id), [onePassword])
  }

  func testPinnedOrderIsTheOrderPinnedWhereverEachIsOn() {
    // The top bar's pill shows them so: a later pin goes last and never moves the others, whether it's on everywhere
    // or in this workspace only.
    model.move(grammar, to: .workspace(work), from: work)
    model.setPinned(grammar, in: work, pinned: true)
    model.setPinned(ubol, in: work, pinned: true)
    model.setPinned(onePassword, in: work, pinned: true)
    XCTAssertEqual(model.pinnedExtensions(in: work).map(\.id), [grammar, ubol, onePassword])
    model.setPinned(grammar, in: work, pinned: true)
    XCTAssertEqual(model.pinnedExtensions(in: work).map(\.id), [grammar, ubol, onePassword], "pinned again where it is: nothing moves")
    model.setPinned(grammar, in: work, pinned: false)
    model.setPinned(grammar, in: work, pinned: true)
    XCTAssertEqual(model.pinnedExtensions(in: work).map(\.id), [ubol, onePassword, grammar], "unpinned and pinned again: last")
    model.move(ubol, to: .workspace(work), from: work)
    XCTAssertEqual(model.pinnedExtensions(in: work).map(\.id), [ubol, onePassword, grammar], "moved to the workspace: same place")
    // Kept with the rest of the settings.
    let persistence = InMemoryExtensionSettingsPersistence(model.settings)
    let again = ExtensionsModel(controller: controller, persistence: persistence)
    XCTAssertEqual(again.pinnedExtensions(in: work).map(\.id), [ubol, onePassword, grammar])
  }

  func testPinsFromBeforeTheOrderWasKeptAreStampedInTheirListsOrder() {
    var settings = ExtensionSettings()
    settings.globalActiveIDs = [onePassword, ubol]
    settings.globalPinnedIDs = [ubol, onePassword]
    let launched = ExtensionsModel(controller: controller, persistence: InMemoryExtensionSettingsPersistence(settings))
    XCTAssertEqual(launched.pinnedExtensions(in: work).map(\.id), [ubol, onePassword])
    XCTAssertEqual(launched.settings.pinStamps.count, 2, "stamped at launch: a synced record rewriting the lists moves nothing")
  }

  func testMovesPreservePinsAndDisableUnpins() {
    model.setPinned(onePassword, in: work, pinned: true)
    model.move(onePassword, to: .workspace(work), from: work)
    XCTAssertEqual(model.scope(of: onePassword, in: work), .workspace(work))
    XCTAssertTrue(model.isPinned(onePassword, in: work), "pin survives global → workspace")
    model.move(onePassword, to: .global, from: work)
    XCTAssertTrue(model.isPinned(onePassword, in: home), "and back to global")
    model.move(onePassword, to: .disabled, from: work)
    XCTAssertEqual(model.scope(of: onePassword, in: work), .disabled)
    XCTAssertFalse(model.isPinned(onePassword, in: work))
    model.enableInWorkspace(onePassword, workspace: home)
    XCTAssertEqual(model.scope(of: onePassword, in: home), .workspace(home))
    XCTAssertFalse(model.isPinned(onePassword, in: home))
  }

  func testTitleRowCompactRule() {
    XCTAssertEqual(ExtensionTitleRowLayout.make(rowWidth: 300, pinnedCount: 2), .init(showsMenu: false, inlineCount: 2, overflowCount: 0))
    XCTAssertEqual(ExtensionTitleRowLayout.make(rowWidth: 300, pinnedCount: 5), .init(showsMenu: true, inlineCount: 3, overflowCount: 2))
    // 220 − (3 − 1) × 32 = 156: narrower rows put everything in the ⋮ menu.
    XCTAssertEqual(ExtensionTitleRowLayout.make(rowWidth: 150, pinnedCount: 1), .init(showsMenu: true, inlineCount: 0, overflowCount: 1))
    XCTAssertEqual(ExtensionTitleRowLayout.make(rowWidth: 160, pinnedCount: 1), .init(showsMenu: false, inlineCount: 1, overflowCount: 0))
    XCTAssertEqual(ExtensionTitleRowLayout.make(rowWidth: 100, pinnedCount: 0), .init(showsMenu: false, inlineCount: 0, overflowCount: 0))
  }

  func testTitlePillShowsEveryPinItHasRoomForAndAPuzzleForTheRest() {
    // Every pinned icon sits inline before the persistent trailing puzzle while the row has room; the puzzle is no pin's
    // place. No count of its own caps them: five pinned, five icons.
    let five = ExtensionPillLayout(pinned: ["a", "b", "c", "d", "e"], open: nil, newlyInstalled: nil, hasInstalled: true)
    XCTAssertEqual([five.inline, five.hidden], [["a", "b", "c", "d", "e"], []])
    XCTAssertTrue(five.showPuzzle)
    XCTAssertEqual(five.places, 6, "5 inline pins plus persistent trailing puzzle")
    // Narrowing folds newest pins into hidden one at a time while preserving oldest pin order.
    let four = ExtensionPillLayout(pinned: ["a", "b", "c", "d", "e"], open: nil, newlyInstalled: nil, maxInline: 4, hasInstalled: true)
    XCTAssertEqual([four.inline, four.hidden], [["a", "b", "c", "d"], ["e"]])
    XCTAssertEqual(four.places, 5)
    let narrow = ExtensionPillLayout(pinned: ["a", "b", "c", "d"], open: nil, newlyInstalled: nil, maxInline: 1, hasInstalled: true)
    XCTAssertEqual([narrow.inline, narrow.hidden], [["a"], ["b", "c", "d"]])
    XCTAssertEqual(narrow.places, 2)
    // Unpinned and folded popups anchor to the persistent puzzle (no temporary icon shift); ghost stays for first install.
    XCTAssertNil(ExtensionPillLayout(pinned: ["a", "b", "c", "d"], open: "d", newlyInstalled: nil, hasInstalled: true).temporary)
    let open = ExtensionPillLayout(pinned: ["a"], open: "x", newlyInstalled: "y", hasInstalled: true)
    XCTAssertNil(open.temporary)
    XCTAssertEqual(open.ghost, "y")
    XCTAssertEqual(open.places, 3)
    XCTAssertNil(ExtensionPillLayout(pinned: ["a"], open: "y", newlyInstalled: "y", hasInstalled: true).ghost, "the one open is not a ghost too")
    // 0 installed hides the puzzle completely; installed with 0 pinned keeps the puzzle reachable.
    XCTAssertEqual(ExtensionPillLayout(pinned: [], open: nil, newlyInstalled: nil, hasInstalled: false).places, 0)
    let emptyPins = ExtensionPillLayout(pinned: [], open: nil, newlyInstalled: nil, hasInstalled: true)
    XCTAssertTrue(emptyPins.showPuzzle)
    XCTAssertEqual(emptyPins.places, 1)
  }

  func testApprovedInstallGetsItsScopeAndThePinPrompt() async throws {
    model.expectInstall("new.ext", scope: .workspace(work))
    _ = try await controller.loadUnpacked(at: URL(fileURLWithPath: "/tmp/new.ext"))
    // Mock ids unpacked installs "unpacked.<name>"; simulate the Web Store id instead.
    controller.installed.append(ExtensionInfo(id: "new.ext", name: "New", version: "1", description: "", isEnabled: true, iconPNG: nil,
                                              hasPopup: true, optionsURL: nil, homepageURL: nil, isUnpacked: false, permissions: []))
    model.reloadInstalled()
    XCTAssertEqual(model.scope(of: "new.ext", in: work), .workspace(work))
    XCTAssertEqual(model.newlyInstalledID, "new.ext")
    XCTAssertEqual(model.scope(of: "unpacked.new.ext", in: work), .global, "installed outside the prompt → everywhere")
  }

  /// An import's extensions come in with their scope but quietly (no "New extension!" popover each); one that won't come
  /// (declined, failed) leaves nothing waiting, so a later install of it is an ordinary one.
  func testQuietAndCancelledExpectedInstalls() {
    func info(_ id: String, enabled: Bool = true) -> ExtensionInfo {
      ExtensionInfo(id: id, name: id, version: "1", description: "", isEnabled: enabled, iconPNG: nil, hasPopup: true,
                    optionsURL: nil, homepageURL: nil, isUnpacked: false, permissions: [])
    }
    model.expectInstall("quiet.on", scope: .global, announce: false)
    model.expectInstall("quiet.off", scope: .disabled, announce: false)
    model.expectInstall("dropped", scope: .disabled, announce: false)
    model.cancelExpectedInstall("dropped")
    controller.installed += [info("quiet.on"), info("quiet.off"), info("dropped")]
    model.reloadInstalled()
    XCTAssertNil(model.newlyInstalledID, "no popover for an import's")
    XCTAssertEqual(model.scope(of: "quiet.on", in: work), .global)
    XCTAssertEqual(model.scope(of: "quiet.off", in: work), .disabled, "off in the other browser: off here")
    XCTAssertEqual(model.scope(of: "dropped", in: work), .global, "no longer expected: an ordinary install, on everywhere")

    model.expectInstall("loud", scope: .global, announce: false)
    model.expectInstall("loud", scope: .global)
    controller.installed.append(info("loud"))
    model.reloadInstalled()
    XCTAssertEqual(model.newlyInstalledID, "loud", "expected again with an announcement: it has one")
  }

  func testReinstalledExtensionGetsThePromptsScopeAgain() async throws {
    // An uninstalled extension is forgotten: if it stayed "known", installing it again would ignore "Add to all
    // workspaces", give it no scope, and no workspace — and no other profile — would have it.
    let store = ExtensionInfo(id: "re.ext", name: "Re", version: "1", description: "", isEnabled: true, iconPNG: nil, hasPopup: true,
                              optionsURL: nil, homepageURL: nil, isUnpacked: false, permissions: [])
    model.expectInstall(store.id, scope: .global)
    controller.installed.append(store)
    model.reloadInstalled()
    XCTAssertEqual(model.scope(of: store.id, in: work), .global)
    try await model.uninstall(store.id)
    XCTAssertNil(model.info(store.id))
    XCTAssertFalse(model.settings.knownIDs.contains(store.id), "forgotten once uninstalled")

    model.expectInstall(store.id, scope: .global)
    controller.installed.append(store)
    model.reloadInstalled()
    for workspace in [work, home, UUID()] {
      XCTAssertEqual(model.scope(of: store.id, in: workspace), .global, "installed again: in every workspace")
    }
    XCTAssertTrue(model.isolatedProfileExtensionIDs(forWorkspaces: [UUID()]).contains(store.id), "and every profile")
    XCTAssertEqual(model.newlyInstalledID, store.id)
  }

  func testUninstallAndChromeSync() async throws {
    model.move(ubol, to: .workspace(home), from: home)
    await model.syncChromeEnabledState(for: work)
    XCTAssertFalse(controller.installed.first { $0.id == ubol }!.isEnabled, "home-only extension disabled while in Work")
    XCTAssertTrue(controller.installed.first { $0.id == onePassword }!.isEnabled)
    await model.syncChromeEnabledState(for: home)
    XCTAssertTrue(controller.installed.first { $0.id == ubol }!.isEnabled)
    try await model.uninstall(onePassword)
    XCTAssertNil(model.info(onePassword))
    XCTAssertFalse(model.settings.globalActiveIDs.contains(onePassword))
  }

  /// Switching workspaces when multiple extensions toggle refreshes once at the end of the batch rather than once per
  /// extension; a no-op switch triggers no refresh or revision bump; a failure on the final item still refreshes for
  /// earlier deferred toggles.
  func testWorkspaceSyncCoalescesRefreshesAcrossMultipleExtensions() async {
    let batch = BatchRecordingExtensionsController()
    let model = ExtensionsModel(controller: batch, persistence: InMemoryExtensionSettingsPersistence())
    var onChangeCount = 0
    batch.onChange = { onChangeCount += 1 }
    // ubol is on in Home only; grammar is on in Work only (currently disabled in Chrome).
    model.move(ubol, to: .workspace(home), from: home)
    model.move(grammar, to: .workspace(work), from: work)

    // Switching to Work toggles two extensions: ubol off (refresh: false), then grammar on (refresh: true).
    await model.syncChromeEnabledState(for: work)
    XCTAssertEqual(batch.setEnabledCalls.count, 2)
    XCTAssertEqual(batch.setEnabledCalls.map(\.refresh), [false, true], "only the last toggle triggers a refresh")
    XCTAssertEqual(onChangeCount, 1, "one coalesced onChange for the batch")
    XCTAssertEqual(Set(batch.installed.filter(\.isEnabled).map(\.id)), [onePassword, grammar])

    // Switching to another workspace with the same active set does zero work and keeps revision steady.
    let revisionBeforeNoOp = model.revision
    batch.resetLog()
    onChangeCount = 0
    await model.syncChromeEnabledState(for: work)
    XCTAssertTrue(batch.setEnabledCalls.isEmpty)
    XCTAssertEqual(batch.refreshCount, 0)
    XCTAssertEqual(onChangeCount, 0)
    XCTAssertEqual(model.revision, revisionBeforeNoOp, "no-op sync does not bump revision")

    // If the final call in a multi-extension batch fails after an earlier deferred call succeeded, refresh() runs once.
    // Order in installed: [onePassword, ubol, grammar], so switching to Home runs ubol on (deferred), then grammar off (last).
    batch.resetLog()
    onChangeCount = 0
    batch.failID = grammar
    await model.syncChromeEnabledState(for: home)
    XCTAssertEqual(batch.setEnabledCalls.count, 2)
    XCTAssertEqual(batch.setEnabledCalls.map(\.refresh), [false, true])
    XCTAssertEqual(batch.refreshCount, 1, "fallback refresh runs when the final call throws after an earlier change")
    XCTAssertEqual(onChangeCount, 1, "fallback refresh delivers the coalesced change notification")
    XCTAssertTrue(batch.installed.first { $0.id == ubol }!.isEnabled)
  }

  /// Selective action-state reset keeps unchanged packed extensions' cached badges/icons across workspace switches,
  /// while a no-difference notification from the engine (packed `chrome.runtime.reload()` or `allowExtensionInIncognito:`)
  /// resets all action state even when an unpacked extension is also installed.
  func testActionStateResetHandlesWorkspaceTogglesAndPackedInPlaceReloads() {
    let packed = controller.installed.filter { !$0.isUnpacked }
    let mixed = controller.installed

    // Toggling one packed extension resets only that extension (unchanged global packed extensions keep their cache).
    var toggled = packed
    toggled[1].isEnabled = false
    XCTAssertEqual(ExtensionsModel.actionStateReset(previous: packed, incoming: toggled, isListed: true),
                   .specific([ubol]))

    // With an unpacked extension present alongside a toggle, both the toggled extension and unpacked extension reset,
    // while unchanged packed extensions stay untouched.
    var toggledMixed = mixed
    toggledMixed[1].isEnabled = false
    XCTAssertEqual(ExtensionsModel.actionStateReset(previous: mixed, incoming: toggledMixed, isListed: true),
                   .specific([ubol, grammar]))

    // No ExtensionInfo diff (e.g. allowExtensionInIncognito: or chrome.runtime.reload() on a packed extension): resets
    // all action state, both when only packed extensions exist and when an unpacked extension is also installed.
    XCTAssertEqual(ExtensionsModel.actionStateReset(previous: packed, incoming: packed, isListed: true), .all)
    XCTAssertEqual(ExtensionsModel.actionStateReset(previous: mixed, incoming: mixed, isListed: true), .all)

    // Catalog display-name normalization matches model.installed (display name) against raw controller.installed.
    let namedPrevious = ExtensionsModel.withDisplayNames(packed)
    XCTAssertEqual(ExtensionsModel.actionStateReset(previous: namedPrevious, incoming: packed, isListed: true), .all)

    // Version update and uninstall reset only the affected extension.
    var updated = packed
    updated[0].version = "9.0.0"
    XCTAssertEqual(ExtensionsModel.actionStateReset(previous: packed, incoming: updated, isListed: true),
                   .specific([onePassword]))
    XCTAssertEqual(ExtensionsModel.actionStateReset(previous: packed, incoming: [packed[0]], isListed: true),
                   .specific([ubol]))

    // Before first listing or with no extensions installed: nothing to reset.
    XCTAssertEqual(ExtensionsModel.actionStateReset(previous: [], incoming: [], isListed: false), .none)
    XCTAssertEqual(ExtensionsModel.actionStateReset(previous: [], incoming: [], isListed: true), .none)
  }

  func testAnExtensionWaitingForNewPermissionsStaysOffUntilAccepted() async throws {
    // An update asked for more: Chrome turned it off. Dew keeps its scope (it's still where the user put it) but never
    // tries to turn it on, which would open Chrome's own re-enable dialog.
    controller.simulatePermissionsIncrease(ubol, newPermissions: ["Read and change all your data on all websites"])
    model.reloadInstalled()
    XCTAssertEqual(model.scope(of: ubol, in: work), .global)
    XCTAssertEqual(model.needingPermissionApproval.map(\.id), [ubol])
    XCTAssertEqual(model.info(ubol)?.newPermissions, ["Read and change all your data on all websites"])
    await model.syncChromeEnabledState(for: work)
    XCTAssertFalse(controller.installed.first { $0.id == ubol }!.isEnabled, "not enabled behind the user's back")
    XCTAssertTrue(controller.acceptedPermissions.isEmpty)

    // The prompt showed another version's permissions (an update came in under it): refused, nothing granted.
    do {
      try await model.acceptNewPermissions(ubol, version: "0.0.0-shown-before-the-update", in: work, activate: false)
      XCTFail("a version the user didn't see is never granted")
    } catch {}
    XCTAssertTrue(controller.acceptedPermissions.isEmpty)
    XCTAssertFalse(controller.installed.first { $0.id == ubol }!.isEnabled)

    try await model.acceptNewPermissions(ubol, version: model.info(ubol)!.version, in: work, activate: false)
    XCTAssertEqual(controller.acceptedPermissions, [ubol])
    XCTAssertTrue(controller.installed.first { $0.id == ubol }!.isEnabled)
    XCTAssertTrue(model.needingPermissionApproval.isEmpty)
  }

  func testAcceptedNewPermissionsFollowTheExtensionsScope() async throws {
    // Scoped to Home and accepted while in Work: granted, then off again in Work as before. Accepted from the Disabled
    // section: it's turned on in the workspace, as a click on a Disabled tile does.
    model.move(ubol, to: .workspace(home), from: home)
    await model.syncChromeEnabledState(for: work)
    controller.simulatePermissionsIncrease(ubol, newPermissions: ["Read your browsing history"])
    model.reloadInstalled()
    try await model.acceptNewPermissions(ubol, in: work, activate: false)
    XCTAssertFalse(controller.installed.first { $0.id == ubol }!.isEnabled, "Home only: off while in Work")
    XCTAssertFalse(model.info(ubol)!.needsPermissionApproval)

    controller.simulatePermissionsIncrease(grammar, newPermissions: ["Read your browsing history"])
    model.reloadInstalled()
    XCTAssertEqual(model.scope(of: grammar, in: work), .disabled)
    try await model.acceptNewPermissions(grammar, in: work, activate: true)
    XCTAssertEqual(model.scope(of: grammar, in: work), .workspace(work))
    XCTAssertTrue(controller.installed.first { $0.id == grammar }!.isEnabled)
  }

  /// Setup's ad blocker switch: off then on brings back the blocker that was on (an extension stays the extension).
  func testTheAdBlockerSwitchBringsBackTheSameBlocker() {
    let ublock = ExtensionDefaults.recommendedAdBlockerID
    let rows: [(name: String, on: Bool, current: String, before: String?, set: String, keep: String?)] = [
      ("an extension switched off: kept", false, ublock, nil, ExtensionDefaults.off, ublock),
      ("on again: the same extension", true, ExtensionDefaults.off, ublock, ublock, ublock),
      ("Dew's own switched off: kept", false, ExtensionDefaults.builtIn, nil, ExtensionDefaults.off, ExtensionDefaults.builtIn),
      ("on again: Dew's own", true, ExtensionDefaults.off, ExtensionDefaults.builtIn, ExtensionDefaults.builtIn, ExtensionDefaults.builtIn),
      ("off from the start, then on: Dew's own", true, ExtensionDefaults.off, nil, ExtensionDefaults.builtIn, nil),
      ("off while already off: what was kept stays", false, ExtensionDefaults.off, ublock, ExtensionDefaults.off, ublock),
    ]
    for row in rows {
      let result = ExtensionDefaults.adBlocker(on: row.on, current: row.current, before: row.before)
      XCTAssertEqual(result.set, row.set, row.name)
      XCTAssertEqual(result.keep, row.keep, "\(row.name): kept")
    }

    // Browse in peace starts off, except after an import that brought uBlock Origin Lite turned on and made it the
    // blocker: the person has it already.
    let on = [ImportedExtension(id: ublock, name: "uBlock Origin Lite")]
    let starts: [(name: String, imported: [ImportedExtension], current: String, on: Bool)] = [
      ("brought on, still downloading: Dew's own", on, ExtensionDefaults.builtIn, true),
      ("brought on, landed: the copy", on, ublock, true),
      ("off in the other browser", [ImportedExtension(id: ublock, name: "uBlock Origin Lite", isEnabled: false)],
       ExtensionDefaults.builtIn, false),
      ("not imported", [ImportedExtension(id: onePassword, name: "1Password")], ExtensionDefaults.builtIn, false),
      ("brought on, another blocker picked", on, adGuard, false),
      ("brought on, None picked since", on, ExtensionDefaults.off, false),
    ]
    for row in starts {
      let brought = ExtensionDefaults.bringsAdBlockerOn(row.imported)
      XCTAssertEqual(ExtensionDefaults.setupAdBlockerStartsOn(importBroughtIt: brought, current: row.current), row.on, row.name)
    }
  }

  func testUninstallingTheDefaultsHandsBackToDewsOwn() async throws {
    model.setDefaultPasswordManager(onePassword)
    model.setDefaultAdBlocker(ubol)
    model.setPinned(onePassword, in: nil, pinned: true)
    try await model.uninstall(onePassword)
    try await model.uninstall(ubol)
    XCTAssertNil(model.info(onePassword))
    XCTAssertEqual(model.settings.defaultPasswordManager, ExtensionDefaults.builtIn, "Dew Keychain takes over")
    XCTAssertEqual(model.settings.defaultAdBlocker, ExtensionDefaults.off, "Dew's own blocker removed: ads show, not a reinstall")
    XCTAssertFalse(model.settings.globalPinnedIDs.contains(onePassword))
    XCTAssertFalse(model.settings.knownIDs.contains(onePassword), "forgotten: installed again it's a new install")
  }

  /// A password manager / ad blocker picked before it's installed becomes the default only once it is; until then the
  /// default stays (Dew Keychain keeps filling), and a declined install leaves it so.
  func testAPickNotInstalledYetWaitsForItsInstall() {
    let bitwarden = ExtensionDefaults.passwordManagers[4].id
    XCTAssertFalse(model.pickDefault(bitwarden, kind: .passwordManager))
    XCTAssertEqual(model.settings.defaultPasswordManager, ExtensionDefaults.builtIn, "Dew Keychain until it's installed")
    XCTAssertEqual(model.pendingDefaults[.passwordManager], bitwarden)
    model.cancelExpectedInstall(bitwarden)  // the install prompt answered no
    XCTAssertNil(model.pendingDefaults[.passwordManager])
    XCTAssertEqual(model.settings.defaultPasswordManager, ExtensionDefaults.builtIn)

    // Its install didn't finish before a quit: the pick is kept, and the next launch's install makes it the default.
    let persistence = InMemoryExtensionSettingsPersistence()
    model = ExtensionsModel(controller: controller, persistence: persistence)
    model.pickDefault(bitwarden, kind: .passwordManager)
    model = ExtensionsModel(controller: controller, persistence: persistence)
    XCTAssertEqual(model.pendingDefaults[.passwordManager], bitwarden, "still waiting at the next launch")
    XCTAssertEqual(model.settings.defaultPasswordManager, ExtensionDefaults.builtIn)
    controller.installed.append(ExtensionInfo(id: bitwarden, name: "Bitwarden", version: "1", description: "", isEnabled: true, iconPNG: nil,
                                              hasPopup: true, optionsURL: nil, homepageURL: nil, isUnpacked: false, permissions: []))
    model.reloadInstalled()
    XCTAssertEqual(model.settings.defaultPasswordManager, bitwarden, "installed: it takes over")
    XCTAssertEqual(model.scope(of: bitwarden, in: work), .global)
    XCTAssertNil(model.pendingDefaults[.passwordManager])

    // An installed pick, or Dew's own, is the default at once; a later pick replaces one still waiting.
    XCTAssertTrue(model.pickDefault(ubol, kind: .adBlocker))
    XCTAssertEqual(model.settings.defaultAdBlocker, ubol)
    XCTAssertFalse(model.pickDefault("not.installed.blocker", kind: .adBlocker))
    XCTAssertTrue(model.pickDefault(ExtensionDefaults.off, kind: .adBlocker))
    XCTAssertNil(model.pendingDefaults[.adBlocker])
    XCTAssertEqual(model.settings.defaultAdBlocker, ExtensionDefaults.off)
  }

  func testASilentInstallWhosePickMovedOnLandsOffAndGoes() async throws {
    // Dew's own ad blocker installing, None picked before it lands: it lands off and Dew uninstalls it (before, it came
    // on everywhere: the setting said None and ads were blocked).
    let ubolInfo = try XCTUnwrap(controller.installed.first { $0.id == ubol })
    controller.installed.removeAll { $0.id == ubol }
    model.reloadInstalled()
    model.pickDefault(ExtensionDefaults.builtIn, kind: .adBlocker)
    model.beginSilentInstall(ubol, kind: .adBlocker, forPick: ExtensionDefaults.builtIn)
    model.pickDefault(ExtensionDefaults.off, kind: .adBlocker)
    controller.installed.append(ubolInfo)
    model.reloadInstalled()
    XCTAssertEqual(model.scope(of: ubol, in: work), .disabled, "landed off")
    XCTAssertEqual(model.settings.defaultAdBlocker, ExtensionDefaults.off)
    await model.withdrawnUninstall?.value
    XCTAssertFalse(controller.installed.contains { $0.id == ubol }, "and uninstalled")

    // A password manager picked, then another before it landed: the same.
    let bitwarden = ExtensionDefaults.passwordManagers[4].id
    let bitwardenInfo = ExtensionInfo(id: bitwarden, name: "Bitwarden", version: "1", description: "", isEnabled: true, iconPNG: nil,
                                      hasPopup: true, optionsURL: nil, homepageURL: nil, isUnpacked: false, permissions: [])
    XCTAssertFalse(model.pickDefault(bitwarden, kind: .passwordManager))
    model.beginSilentInstall(bitwarden, kind: .passwordManager, forPick: bitwarden)
    XCTAssertTrue(model.pickDefault(onePassword, kind: .passwordManager))
    controller.installed.append(bitwardenInfo)
    model.reloadInstalled()
    XCTAssertEqual(model.scope(of: bitwarden, in: work), .disabled)
    XCTAssertEqual(model.settings.defaultPasswordManager, onePassword)
    await model.withdrawnUninstall?.value
    XCTAssertFalse(controller.installed.contains { $0.id == bitwarden })

    // Picked away and back before it landed: it's the pick again, and lands on everywhere as the default.
    XCTAssertFalse(model.pickDefault(bitwarden, kind: .passwordManager))
    model.beginSilentInstall(bitwarden, kind: .passwordManager, forPick: bitwarden)
    model.pickDefault(ExtensionDefaults.builtIn, kind: .passwordManager)
    XCTAssertFalse(model.pickDefault(bitwarden, kind: .passwordManager))
    controller.installed.append(bitwardenInfo)
    model.reloadInstalled()
    XCTAssertEqual(model.scope(of: bitwarden, in: work), .global)
    XCTAssertEqual(model.settings.defaultPasswordManager, bitwarden)
    XCTAssertTrue(controller.installed.contains { $0.id == bitwarden })

    // The person's own copy (an import's, or their "Add to Dew") arriving while a withdrawn silent install is out: it's
    // theirs, so it lands where they asked and stays (before, it was switched off and uninstalled).
    try await model.uninstall(bitwarden)
    XCTAssertTrue(model.pickDefault(onePassword, kind: .passwordManager))
    XCTAssertFalse(model.pickDefault(bitwarden, kind: .passwordManager))
    model.beginSilentInstall(bitwarden, kind: .passwordManager, forPick: bitwarden)
    XCTAssertTrue(model.pickDefault(ExtensionDefaults.builtIn, kind: .passwordManager))
    XCTAssertTrue(model.isWithdrawn(bitwarden))
    model.expectInstall(bitwarden, scope: .global, announce: false)  // the import's
    controller.installed.append(bitwardenInfo)
    model.reloadInstalled()
    await model.withdrawnUninstall?.value
    XCTAssertEqual(model.scope(of: bitwarden, in: work), .global, "the import's: on everywhere")
    XCTAssertTrue(controller.installed.contains { $0.id == bitwarden }, "and kept")

    // A silent install that reported a failure and then landed late still follows the pick: None picked meanwhile, it
    // lands off and goes (before, it came on everywhere).
    try await model.uninstall(ubol)
    model.pickDefault(ExtensionDefaults.builtIn, kind: .adBlocker)
    model.beginSilentInstall(ubol, kind: .adBlocker, forPick: ExtensionDefaults.builtIn)
    model.silentInstallDidNotLand(ubol, declined: false)
    model.pickDefault(ExtensionDefaults.off, kind: .adBlocker)
    controller.installed.append(ubolInfo)
    model.reloadInstalled()
    XCTAssertEqual(model.scope(of: ubol, in: work), .disabled)
    await model.withdrawnUninstall?.value
    XCTAssertFalse(controller.installed.contains { $0.id == ubol })

    // Picked away, it landed off, and picked back while Dew uninstalls that copy: the pick waits for its install again,
    // and comes in as the default (before, it was the default at once, and Dew Keychain took over as the uninstall ended).
    try await model.uninstall(bitwarden)
    let gate = WithdrawnGate()
    model.beforeWithdrawnUninstall = { await gate.wait() }
    defer { model.beforeWithdrawnUninstall = nil }
    XCTAssertFalse(model.pickDefault(bitwarden, kind: .passwordManager))
    model.beginSilentInstall(bitwarden, kind: .passwordManager, forPick: bitwarden)
    XCTAssertTrue(model.pickDefault(ExtensionDefaults.builtIn, kind: .passwordManager))
    controller.installed.append(bitwardenInfo)
    model.reloadInstalled()
    XCTAssertEqual(model.scope(of: bitwarden, in: work), .disabled, "landed off")
    let removal = try XCTUnwrap(model.withdrawnRemoval(bitwarden), "on its way out")
    XCTAssertFalse(model.pickDefault(bitwarden, kind: .passwordManager), "picked back: it waits for its install again")
    XCTAssertEqual(model.pendingDefaults[.passwordManager], bitwarden)
    XCTAssertEqual(model.settings.defaultPasswordManager, ExtensionDefaults.builtIn, "Dew Keychain until it's in")
    gate.release()
    await removal.value
    XCTAssertNil(model.withdrawnRemoval(bitwarden))
    XCTAssertFalse(controller.installed.contains { $0.id == bitwarden }, "that copy went")
    XCTAssertEqual(model.pendingDefaults[.passwordManager], bitwarden, "still the pick")
    model.beginSilentInstall(bitwarden, kind: .passwordManager, forPick: bitwarden)  // the app installs it again
    controller.installed.append(bitwardenInfo)
    model.reloadInstalled()
    XCTAssertEqual(model.settings.defaultPasswordManager, bitwarden, "installed again: the default")
    XCTAssertEqual(model.scope(of: bitwarden, in: work), .global)
  }

  /// None uninstalls uBlock Origin Lite, whoever installed it, rather than keeping it off for "on again".
  func testNoneUninstallsUBlockOriginLiteWhoeverInstalledIt() async throws {
    let ubolInfo = try XCTUnwrap(controller.installed.first { $0.id == ubol })
    let rows: [(name: String, pickBefore: String)] = [
      ("the blocker", ubol),
      ("the person's own copy, Dew's own the setting", ExtensionDefaults.builtIn),
    ]
    for row in rows {
      if model.info(ubol) == nil {
        controller.installed.append(ubolInfo)
        model.reloadInstalled()
      }
      XCTAssertTrue(model.pickDefault(row.pickBefore, kind: .adBlocker), row.name)
      XCTAssertTrue(model.pickDefault(ExtensionDefaults.off, kind: .adBlocker), row.name)
      XCTAssertEqual(model.scope(of: ubol, in: work), .disabled, "\(row.name): off at once")
      let removal = try XCTUnwrap(model.adBlockerRemoval, "\(row.name): uninstalling")
      await removal.value
      XCTAssertFalse(controller.installed.contains { $0.id == ubol }, "\(row.name): uninstalled")
      XCTAssertNil(model.adBlockerRemoval)
      XCTAssertEqual(model.settings.defaultAdBlocker, ExtensionDefaults.off, "\(row.name): ads show")
    }
    XCTAssertTrue(model.pickDefault(ExtensionDefaults.off, kind: .adBlocker))
    XCTAssertNil(model.adBlockerRemoval, "nothing to uninstall")

    // An import's copy landing after None (switched off in Setup while the import downloaded): None holds, it lands off
    // and goes (before, it came on everywhere with the setting at None). The person's own Add (announced) stays.
    // An import that starts at None and brings it turned on turns Dew's ad blocker on again: its copy stays (not
    // withdrawn), and Dew's own waits for it. Off there, resumed after a quit, or None picked while it downloads: None.
    let imported = { (on: Bool) in [ImportedExtension(id: self.ubol, name: "uBlock Origin Lite", isEnabled: on)] }
    let landings: [(name: String, announce: Bool, brings: Bool?, fresh: Bool, noneMeanwhile: Bool, stays: Bool,
                    setting: String)] = [
      ("the import's", false, nil, true, false, false, ExtensionDefaults.off),
      ("the person's own Add", true, nil, true, false, true, ExtensionDefaults.off),
      ("an import bringing it on", false, true, true, false, true, ExtensionDefaults.builtIn),
      ("an import bringing it off", false, false, true, false, false, ExtensionDefaults.off),
      ("an import bringing it on, resumed after a quit", false, true, false, false, false, ExtensionDefaults.off),
      ("an import bringing it on, None picked while it downloads", false, true, true, true, false, ExtensionDefaults.off),
    ]
    for landing in landings {
      if model.info(ubol) != nil {
        model.setDefaultAdBlocker(ubol)
        model.pickDefault(ExtensionDefaults.off, kind: .adBlocker)
        await model.adBlockerRemoval?.value
      }
      XCTAssertEqual(model.settings.defaultAdBlocker, ExtensionDefaults.off, "\(landing.name): None to start")
      if let on = landing.brings {
        model.importBrings(imported(on), fresh: landing.fresh)
        XCTAssertEqual(model.adBlockerComesWithImport, on, "\(landing.name): Dew's own waits for it")
      }
      if landing.noneMeanwhile { model.pickDefault(ExtensionDefaults.off, kind: .adBlocker) }
      model.expectInstall(ubol, scope: landing.brings == false ? .disabled : .global, announce: landing.announce)
      controller.installed.append(ubolInfo)
      model.reloadInstalled()
      await model.withdrawnUninstall?.value
      XCTAssertEqual(controller.installed.contains { $0.id == ubol }, landing.stays, landing.name)
      XCTAssertEqual(model.scope(of: ubol, in: work), landing.stays ? .global : .disabled, landing.name)
      XCTAssertEqual(model.settings.defaultAdBlocker, landing.setting, "\(landing.name): the setting")
      XCTAssertFalse(model.adBlockerComesWithImport, "\(landing.name): in, nothing waits")
    }

    // Another blocker picked: an import bringing it on changes nothing. One that doesn't come in stops the wait.
    model.setDefaultAdBlocker(adGuard)
    model.importBrings(imported(true), fresh: true)
    XCTAssertEqual(model.settings.defaultAdBlocker, adGuard, "another blocker stays")
    model.importedAdBlockerDidNotLand()
    XCTAssertFalse(model.adBlockerComesWithImport)
    XCTAssertEqual(model.settings.defaultAdBlocker, adGuard, "and stays when it doesn't come")

    // Turned on from None for the import's copy, which doesn't come: None again (Dew's own isn't installed in its place).
    // A pick since then stays; a setting that wasn't None stays Dew's own.
    let fails: [(name: String, before: String, pickedMeanwhile: Bool, setting: String)] = [
      ("from None", ExtensionDefaults.off, false, ExtensionDefaults.off),
      ("from None, Dew's own picked meanwhile", ExtensionDefaults.off, true, ExtensionDefaults.builtIn),
      ("Dew's own already (Setup)", ExtensionDefaults.builtIn, false, ExtensionDefaults.builtIn),
    ]
    for row in fails {
      model.setDefaultAdBlocker(row.before)
      model.importBrings(imported(true), fresh: true)
      if row.pickedMeanwhile { model.pickDefault(ExtensionDefaults.builtIn, kind: .adBlocker) }
      model.importedAdBlockerDidNotLand()
      XCTAssertEqual(model.settings.defaultAdBlocker, row.setting, row.name)
      XCTAssertFalse(model.adBlockerComesWithImport, row.name)
    }

    // Already in (it landed just before a quit that kept the import's record): nothing waits, the setting stays.
    controller.installed.append(ubolInfo)
    model.reloadInstalled()
    model.setDefaultAdBlocker(ExtensionDefaults.off)
    model.importBrings(imported(true), fresh: true)
    XCTAssertFalse(model.adBlockerComesWithImport, "already in")
    XCTAssertEqual(model.settings.defaultAdBlocker, ExtensionDefaults.off, "already in: the setting stays")
  }

  func testReinstalledAfterAnUninstallItIsANewInstallAgain() async throws {
    // Uninstalled, then chosen again as the default password manager (Settings › Passwords): the install that follows
    // gets the prompt's scope and is reported new (the default's pin). A remembered id made it come back unpinned and
    // switched off.
    let info = try XCTUnwrap(controller.installed.first { $0.id == onePassword })
    try await model.uninstall(onePassword)
    model.expectInstall(onePassword, scope: .global)
    controller.installed.append(info)
    model.reloadInstalled()
    XCTAssertEqual(model.scope(of: onePassword, in: work), .global)
    XCTAssertEqual(model.newlyInstalledID, onePassword)
  }

  func testUninstalledOutsideDewItIsForgottenToo() {
    // Gone from Chrome's list without Dew's Uninstall (dew://extensions, a copied profile without its files): installed
    // again, it's a new install. A default gone that way hands back to Dew's own, as Dew's Uninstall does (before, the
    // removed extension stayed the default: no password manager at all); one picked but not installed yet stays.
    model.setDefaultAdBlocker(ubol)
    let bitwarden = ExtensionDefaults.passwordManagers[4].id
    model.setDefaultPasswordManager(bitwarden)
    var forgotten: [String] = []
    model.onUninstalled = { forgotten.append($0) }
    // A failed listing (nothing listed) forgets nothing.
    let listed = controller.installed
    controller.installed = []
    controller.isInstalledListCurrent = false
    model.reloadInstalled()
    XCTAssertEqual(forgotten, [], "not on a listing that failed")
    controller.installed = listed
    controller.isInstalledListCurrent = true
    controller.installed.removeAll { $0.id == ubol }
    model.reloadInstalled()
    XCTAssertEqual(forgotten, [ubol], "its camera and microphone row goes, as with Dew's Uninstall")
    XCTAssertFalse(model.settings.knownIDs.contains(ubol))
    XCTAssertTrue(model.settings.knownIDs.contains(onePassword))
    XCTAssertEqual(model.settings.defaultAdBlocker, ExtensionDefaults.off, "Dew's own blocker removed: ads show, not a reinstall")
    XCTAssertEqual(model.settings.defaultPasswordManager, bitwarden, "a pick waiting for its install stays")
  }

  /// A default an earlier build saved before its install, which never came, hands back to Dew's own once Chrome's list
  /// is current; an installed but disabled default stays.
  func testASavedDefaultNeverInstalledHandsBackToDewsOwn() {
    var saved = ExtensionSettings()
    saved.defaultPasswordManager = "bitwarden"   // legacy raw value of a password manager that isn't installed
    saved.defaultAdBlocker = "cjpalhdlnbpafiamejdnhcphjbkeiagm"
    controller.isInstalledListCurrent = false
    let stale = ExtensionsModel(controller: controller, persistence: InMemoryExtensionSettingsPersistence(saved))
    XCTAssertEqual(stale.settings.defaultPasswordManager, "bitwarden", "not before Chrome's list is current")
    controller.isInstalledListCurrent = true
    stale.reloadInstalled()
    XCTAssertEqual(stale.settings.defaultPasswordManager, ExtensionDefaults.builtIn, "Dew Keychain again")
    XCTAssertEqual(stale.settings.defaultAdBlocker, ExtensionDefaults.builtIn, "Dew Ad Blocker again")

    saved.defaultPasswordManager = grammar   // installed, disabled in Chrome
    saved.defaultAdBlocker = ExtensionDefaults.off
    let kept = ExtensionsModel(controller: controller, persistence: InMemoryExtensionSettingsPersistence(saved))
    XCTAssertEqual(kept.settings.defaultPasswordManager, grammar, "installed but disabled stays")
    XCTAssertEqual(kept.settings.defaultAdBlocker, ExtensionDefaults.off, "None stays")
  }

  func testARefusedUninstallChangesNothing() async {
    struct Refused: Error {}
    model.setDefaultPasswordManager(onePassword)
    model.setPinned(onePassword, in: nil, pinned: true)
    controller.uninstallError = Refused()
    do {
      try await model.uninstall(onePassword)
      XCTFail("Chrome refused: it throws")
    } catch {}
    XCTAssertNotNil(model.info(onePassword))
    XCTAssertEqual(model.scope(of: onePassword, in: work), .global, "still active")
    XCTAssertTrue(model.isPinned(onePassword, in: work), "still pinned")
    XCTAssertEqual(model.settings.defaultPasswordManager, onePassword, "still the default")
  }

  func testDefaultPasswordManagerAndAdBlockerAreActiveEverywhere() async {
    // The default password manager scoped to one workspace (installed as the default through "Only add to
    // <workspace>") stays on in Chrome in every other workspace too.
    model.setDefaultPasswordManager(onePassword)
    model.setDefaultAdBlocker(ubol)
    model.setPinned(onePassword, in: nil, pinned: true)
    model.move(onePassword, to: .workspace(home), from: home)
    model.move(ubol, to: .disabled, from: work)
    model.move(grammar, to: .workspace(home), from: home)
    XCTAssertTrue(model.isPinned(onePassword, in: home))
    await model.syncChromeEnabledState(for: work)
    XCTAssertFalse(controller.installed.first { $0.id == onePassword }!.isEnabled)
    XCTAssertEqual(Set(model.activateDefaultsEverywhere()), [onePassword, ubol])
    for workspace in [work, home, UUID()] {
      XCTAssertEqual(model.scope(of: onePassword, in: workspace), .global)
      XCTAssertEqual(model.scope(of: ubol, in: workspace), .global)
    }
    XCTAssertTrue(model.isPinned(onePassword, in: work), "pin kept")
    XCTAssertEqual(model.scope(of: grammar, in: work), .disabled, "other extensions keep their scope")
    await model.syncChromeEnabledState(for: work)
    XCTAssertTrue(controller.installed.first { $0.id == onePassword }!.isEnabled)
    XCTAssertEqual(model.activateDefaultsEverywhere(), [], "nothing left to move")
    // Built-in defaults / defaults not installed: nothing to do.
    model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
    model.setDefaultAdBlocker("not.installed")
    model.move(onePassword, to: .workspace(home), from: home)
    XCTAssertEqual(model.activateDefaultsEverywhere(), [])
    XCTAssertEqual(model.scope(of: onePassword, in: work), .disabled)
  }

  func testSettingsPersistAndDecodeLegacyGaps() throws {
    let persistence = InMemoryExtensionSettingsPersistence()
    let first = ExtensionsModel(controller: controller, persistence: persistence)
    first.setPinned(onePassword, in: work, pinned: true)
    let second = ExtensionsModel(controller: controller, persistence: persistence)
    XCTAssertTrue(second.isPinned(onePassword, in: work))
    let decoded = try JSONDecoder().decode(ExtensionSettings.self, from: Data(#"{"globalActiveIDs":["x"]}"#.utf8))
    XCTAssertEqual(decoded.globalActiveIDs, ["x"])
    XCTAssertEqual(decoded.defaultAdBlocker, ExtensionDefaults.builtIn)
    // Earlier builds stored the built-in choice under its name then: it reads as Dew's.
    let old = standIn("earlierBuiltIn", for: EarlierNames.builtInExtensionChoice)
    let earlier = try JSONDecoder().decode(ExtensionSettings.self, from: Data(#"{"defaultPasswordManager":"\#(old)","defaultAdBlocker":"\#(old)"}"#.utf8))
    XCTAssertEqual(earlier.defaultPasswordManager, ExtensionDefaults.builtIn)
    XCTAssertEqual(earlier.defaultAdBlocker, ExtensionDefaults.builtIn)
  }

  /// Pins were gone after every restart. The model starts at launch before the engine has listed Chrome's
  /// extensions (an empty list) and pruned every pin and scope against it. The top bar draws the list the engine gave
  /// last time (`shown`) until it lists them again, so the puzzle and the pins are there from the first frame.
  func testPinsSurviveARelaunchBeforeTheEngineListsExtensions() {
    let persistence = InMemoryExtensionSettingsPersistence()
    let memory = InMemoryExtensionsBarMemoryStore()
    let first = ExtensionsModel(controller: controller, persistence: persistence, barMemory: memory)
    first.setPinned(onePassword, in: work, pinned: true)
    first.move(grammar, to: .workspace(work), from: work)
    first.setPinned(grammar, in: work, pinned: true)

    let installed = controller.installed
    controller.installed = []
    controller.isInstalledListCurrent = false
    let relaunched = ExtensionsModel(controller: controller, persistence: persistence, barMemory: memory)
    XCTAssertFalse(relaunched.isInstalledListCurrent, "not listed yet: views say nothing about what's installed")
    XCTAssertTrue(relaunched.isPinned(onePassword, in: work), "not listed yet: nothing pruned")
    XCTAssertTrue(relaunched.isPinned(grammar, in: work))
    let pinsBefore = relaunched.shownPinnedExtensions(in: work).map(\.id)
    XCTAssertEqual(pinsBefore, [onePassword, grammar], "not listed yet: the bar draws last launch's pins")
    XCTAssertEqual(relaunched.shown.map(\.id), installed.map(\.id), "and has the puzzle")
    XCTAssertNil(relaunched.info(onePassword), "a remembered extension is only drawn, never acted on")

    controller.installed = installed
    controller.isInstalledListCurrent = true
    relaunched.reloadInstalled()
    XCTAssertTrue(relaunched.isInstalledListCurrent, "listed")
    XCTAssertEqual(relaunched.shownPinnedExtensions(in: work).map(\.id), pinsBefore, "listed unchanged: nothing moves")
    XCTAssertTrue(relaunched.remembered.isEmpty, "the engine's list is the bar's from now on")
    XCTAssertTrue(relaunched.isPinned(onePassword, in: work), "listed: pins kept")
    XCTAssertEqual(relaunched.scope(of: grammar, in: work), .workspace(work))
    XCTAssertTrue(relaunched.isPinned(grammar, in: work))

    controller.installed = installed.filter { $0.id != grammar }
    relaunched.reloadInstalled()
    XCTAssertFalse(relaunched.settings.workspacePinnedIDs.values.contains { $0.contains(grammar) }, "uninstalled: leaves the lists")
    XCTAssertTrue(relaunched.isPinned(onePassword, in: work))
    XCTAssertEqual(memory.saved?.extensions.map(\.id), controller.installed.map(\.id), "kept for the next launch")

    // Removed while Dew wasn't running: drawn from the first frame, gone once the engine's list comes without it.
    controller.installed = []
    controller.isInstalledListCurrent = false
    let third = ExtensionsModel(controller: controller, persistence: persistence, barMemory: memory)
    XCTAssertEqual(third.shownPinnedExtensions(in: work).map(\.id), [onePassword])
    controller.installed = installed.filter { $0.id != grammar && $0.id != onePassword }
    controller.isInstalledListCurrent = true
    third.reloadInstalled()
    XCTAssertEqual(third.shownPinnedExtensions(in: work).map(\.id), [])

    // A later listing that fails draws nothing remembered: the bar has the engine's lists from its first on.
    controller.installed = []
    controller.isInstalledListCurrent = false
    third.reloadInstalled()
    XCTAssertTrue(third.shown.isEmpty)

    // Nothing kept (a first launch, or a profile with no extensions): nothing drawn until the engine lists them.
    let fresh = ExtensionsModel(controller: controller, persistence: InMemoryExtensionSettingsPersistence(),
                                barMemory: InMemoryExtensionsBarMemoryStore())
    XCTAssertTrue(fresh.shown.isEmpty)
  }

  /// The kept list's icons are 36 px copies (the engine gives each extension's largest manifest icon, 128 px for most):
  /// the bar decodes small pictures before the first frame. An unchanged icon isn't copied again, a changed one replaces
  /// its copy, one gone takes its copy with it, and an entry without a copy reads the engine's icon. No list kept is
  /// nothing kept, whatever icons the engine saved: the bar waits for the engine's list.
  func testKeptListIconsAreSmallCopies() throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent("bar-memory-\(UUID().uuidString)")
    defer { try? files.removeItem(at: directory) }
    func png(red: CGFloat) -> Data {
      let context = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      context.setFillColor(red: red, green: 0.4, blue: 0.6, alpha: 1)
      context.fillEllipse(in: CGRect(x: 0, y: 0, width: 128, height: 128))
      let out = NSMutableData()
      let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
      CGImageDestinationAddImage(destination, context.makeImage()!, nil)
      XCTAssertTrue(CGImageDestinationFinalize(destination))
      return out as Data
    }
    func side(_ data: Data?) -> Int? {
      guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
      return properties[kCGImagePropertyPixelWidth] as? Int
    }
    let (first, second) = (png(red: 1), png(red: 0))
    let a = ExtensionsBarMemory.Entry(id: "a", name: "A", isEnabled: true, needsPermissionApproval: false)
    let b = ExtensionsBarMemory.Entry(id: "b", name: "B", isEnabled: true, needsPermissionApproval: false)
    ExtensionsBarMemory(extensions: [a, b]).save(in: directory, icons: ["a": first, "b": second])
    let loaded = try XCTUnwrap(ExtensionsBarMemory.load(from: directory))
    XCTAssertEqual(side(loaded.icons["a"]), ExtensionsBarMemory.smallIconPixels)
    XCTAssertEqual(side(loaded.icons["b"]), ExtensionsBarMemory.smallIconPixels)

    let small = ExtensionsBarMemory.smallIconDirectory(in: directory)
    let copy = small.appendingPathComponent(try XCTUnwrap(loaded.memory.extensions.first?.icon))
    try Data("kept".utf8).write(to: copy)
    ExtensionsBarMemory(extensions: [a, b]).save(in: directory, icons: ["a": first, "b": second])
    XCTAssertEqual(try Data(contentsOf: copy), Data("kept".utf8), "unchanged: not copied again")

    ExtensionsBarMemory(extensions: [a]).save(in: directory, icons: ["a": second])
    let left = try files.contentsOfDirectory(atPath: small.path)
    XCTAssertEqual(left.count, 1, "b gone, and a's old copy replaced: \(left)")
    XCTAssertEqual(ExtensionsBarMemory.load(from: directory)?.icons["a"].flatMap(side), ExtensionsBarMemory.smallIconPixels)

    let uncopied = directory.appendingPathComponent("uncopied")
    try files.createDirectory(at: ExtensionsBarMemory.iconDirectory(in: uncopied), withIntermediateDirectories: true)
    try first.write(to: ExtensionsBarMemory.iconDirectory(in: uncopied).appendingPathComponent("a.png"))
    XCTAssertNil(ExtensionsBarMemory.load(from: uncopied), "no list kept: nothing drawn from the engine's saved icons")
    ExtensionsBarMemory(extensions: [a]).save(in: uncopied)
    XCTAssertEqual(ExtensionsBarMemory.load(from: uncopied)?.icons["a"], first, "an entry without a copy: the engine's icon")
  }

  func testOverlappingChromeSyncsEndOnTheLastWorkspace() async {
    // Two quick workspace switches each start a sync. Run together, the second worked from the list before the first's
    // changes (nothing to do), and the first, finishing last, left Chrome matching the workspace before.
    let slow = SlowExtensionsController()
    let model = ExtensionsModel(controller: slow, persistence: InMemoryExtensionSettingsPersistence())
    model.move(grammar, to: .workspace(work), from: work)
    model.move(ubol, to: .workspace(home), from: home)
    let first = Task { await model.syncChromeEnabledState(for: work) }
    try? await Task.sleep(nanoseconds: 20_000_000)  // the first is in its first setEnabled
    await model.syncChromeEnabledState(for: home)
    await first.value
    let enabled = Set(slow.installed.filter(\.isEnabled).map(\.id))
    XCTAssertEqual(enabled, [onePassword, ubol], "Chrome matches the workspace switched to last")
    XCTAssertEqual(Set(model.installed.filter(\.isEnabled).map(\.id)), [onePassword, ubol])
  }

  /// A switch tells an extension is going before Chrome hears it (its pages are freed first), and its pages in the
  /// workspace left wait until Chrome matches that workspace again, also when the switch back comes while the extension
  /// is still being turned off. One off in the page's own workspace is never waited for, nor one Chrome can't turn on.
  func testPagesWaitForAnExtensionAWorkspaceSwitchTurnedOff() async {
    let slow = SlowExtensionsController()
    let model = ExtensionsModel(controller: slow, persistence: InMemoryExtensionSettingsPersistence())
    model.move(ubol, to: .workspace(home), from: home)
    var log: [String] = []
    model.onTurningOff = { [home, work] id in
      log.append("off \(id == self.ubol), still on in Chrome \(slow.installed.first { $0.id == id }!.isEnabled)")
      XCTAssertTrue(model.waitsForChrome(id, in: home), "going: its page doesn't load")
      XCTAssertFalse(model.waitsForChrome(id, in: work), "off in Work itself: nothing to wait for")
    }
    model.onChromeSynced = { log.append("synced, waits \(model.waitsForChrome(self.ubol, in: self.home))") }
    XCTAssertFalse(model.waitsForChrome(ubol, in: home), "on: its page loads")

    let away = Task { await model.syncChromeEnabledState(for: work) }
    for _ in 0..<1000 where log.isEmpty { await Task.yield() }  // in the call turning it off
    await model.syncChromeEnabledState(for: home)
    await away.value
    XCTAssertEqual(log, ["off true, still on in Chrome true", "synced, waits true", "synced, waits false"])

    await model.syncChromeEnabledState(for: work)
    XCTAssertTrue(model.waitsForChrome(ubol, in: home), "until the switch back")
    XCTAssertFalse(model.waitsForChrome(onePassword, in: home), "on everywhere: never turned off")
    slow.refusesEnabling = true
    await model.syncChromeEnabledState(for: home)
    XCTAssertFalse(model.waitsForChrome(ubol, in: home), "Chrome couldn't turn it on: its page loads, and says so")
  }

  /// A Chrome call that never returns holds the next sync only for the timeout, not until a relaunch.
  func testAStuckChromeSyncLetsTheNextRunAfterTheTimeout() async {
    let slow = SlowExtensionsController()
    slow.firstCallDelay = 30_000_000_000
    let model = ExtensionsModel(controller: slow, persistence: InMemoryExtensionSettingsPersistence())
    model.chromeSyncTimeout = .milliseconds(200)
    model.move(grammar, to: .workspace(work), from: work)
    model.move(ubol, to: .workspace(home), from: home)
    let stuck = Task { await model.syncChromeEnabledState(for: work) }
    defer { stuck.cancel() }
    try? await Task.sleep(nanoseconds: 20_000_000)  // the first is in its stuck setEnabled
    let start = ContinuousClock.now
    await model.syncChromeEnabledState(for: home)
    XCTAssertLessThan(ContinuousClock.now - start, .seconds(2), "the next sync ran after the timeout")
    XCTAssertEqual(Set(slow.installed.filter(\.isEnabled).map(\.id)), [onePassword, ubol], "Chrome matches home meanwhile")
  }

  /// A slow Chrome call that returns after the next sync took over: the slow sync stops there, so it doesn't carry on
  /// with the old workspace's plan and leave Chrome matching that workspace.
  func testASlowChromeSyncStopsOnceTheNextTookOver() async {
    let slow = SlowExtensionsController()
    slow.firstCallDelay = 400_000_000
    let model = ExtensionsModel(controller: slow, persistence: InMemoryExtensionSettingsPersistence())
    model.chromeSyncTimeout = .milliseconds(200)
    model.move(grammar, to: .workspace(work), from: work)
    model.move(ubol, to: .workspace(home), from: home)
    let other = UUID()  // neither's own extension: its plan agrees with the slow call's, so only what follows it counts
    // Work's plan: uBlock off (the slow call), then Grammar Helper on.
    let first = Task { await model.syncChromeEnabledState(for: work) }
    try? await Task.sleep(nanoseconds: 20_000_000)
    await model.syncChromeEnabledState(for: other)
    await first.value  // the slow call returned
    XCTAssertEqual(Set(slow.installed.filter(\.isEnabled).map(\.id)), [onePassword], "Chrome matches the workspace switched to last")
    XCTAssertEqual(Set(model.installed.filter(\.isEnabled).map(\.id)), [onePassword], "and so does Dew's list")
  }

  /// chrome.action.openPopup() needs no click: it never replaces what the person has up (Chrome: only in the window in
  /// front, with no popup showing).
  func testRequestedPopupOnlyWhereNothingIsInTheWay() {
    func allows(_ id: String? = nil, appActive: Bool = true, pageInFront: Bool = true, popupShowing: Bool = false,
                popupOpening: Bool = false, somethingAsked: Bool = false) -> Bool {
      model.allowsRequestedPopup(id ?? onePassword, in: work, appActive: appActive, pageInFront: pageInFront,
                                 popupShowing: popupShowing, popupOpening: popupOpening, somethingAsked: somethingAsked)
    }
    XCTAssertTrue(allows())
    XCTAssertFalse(allows(appActive: false), "Dew behind another app")
    XCTAssertFalse(allows(pageInFront: false), "another page in front")
    XCTAssertFalse(allows(popupShowing: true), "another extension's popup (or its own) is open")
    XCTAssertFalse(allows(popupOpening: true), "a click's popup is being opened")
    XCTAssertFalse(allows(somethingAsked: true), "a modal or a page's question is up")
    XCTAssertFalse(allows(grammar), "not active in the workspace")
  }

  // MARK: Let agents debug (`AgentDebugExtensions`)

  private func unpacked(_ id: String, name: String, description: String = "A tool I'm building.", unpacked: Bool = true) -> ExtensionInfo {
    ExtensionInfo(id: id, name: name, version: "1.0", description: description, isEnabled: true, iconPNG: nil, hasPopup: false,
                  optionsURL: nil, homepageURL: nil, isUnpacked: unpacked, permissions: [])
  }

  func testOnlyAnUnpackedExtensionThatIsntAPasswordManagerCanBeOpenedToAgents() {
    let bitwarden = "nngceckbapebfimnlniiiahkandclblb"
    controller.installed += [
      unpacked("mine", name: "Tab Tidy"),
      unpacked("store", name: "Tab Tidy (store)", unpacked: false),
      unpacked(bitwarden, name: "My build"),
      unpacked("bw-dev", name: "Bitwarden (dev)"),
      unpacked("vault", name: "Vaulty", description: "Fills your Password into sign-in forms."),
      unpacked("pass-dev", name: "Proton Pass"),
      unpacked("chosen", name: "Family Keys"),
    ]
    model.reloadInstalled()
    model.setDefaultPasswordManager("chosen")
    XCTAssertEqual(model.agentDebugEligible, ["mine", grammar], "unpacked, not a manager by id, name, description or choice")
    for id in ["mine", "store", bitwarden, "bw-dev", "vault", "pass-dev", "chosen", onePassword] { model.setLetsAgentsDebug(id, true) }
    XCTAssertEqual(model.settings.agentDebugIDs, ["mine"], "only an eligible one goes on")
    XCTAssertEqual(model.agentDebugOpened, ["mine"])
    model.setLetsAgentsDebug("mine", false)
    XCTAssertEqual(model.agentDebugOpened, [])
  }

  func testLetAgentsDebugTurnsItselfOff() async throws {
    controller.installed.append(unpacked("mine", name: "Tab Tidy"))
    model.reloadInstalled()
    model.setLetsAgentsDebug("mine", true)
    XCTAssertTrue(model.letsAgentsDebug("mine"))

    // A list that isn't current yet (launch) changes nothing.
    controller.isInstalledListCurrent = false
    let all = controller.installed
    controller.installed = []
    model.reloadInstalled()
    XCTAssertEqual(model.settings.agentDebugIDs, ["mine"], "kept until the engine has listed")
    controller.installed = all
    controller.isInstalledListCurrent = true

    // Seen again as a store (packed) install under the same id: closed at once, and forgotten at the next listing.
    let i = try XCTUnwrap(controller.installed.firstIndex { $0.id == "mine" })
    controller.installed[i].isUnpacked = false
    model.reloadInstalled()
    XCTAssertFalse(model.letsAgentsDebug("mine"))
    XCTAssertEqual(model.settings.agentDebugIDs, [], "forgotten")
    controller.installed[i].isUnpacked = true
    model.reloadInstalled()
    XCTAssertFalse(model.letsAgentsDebug("mine"), "back as unpacked: off until the person turns it on")

    // Uninstalled: forgotten, so loading it again starts off.
    model.setLetsAgentsDebug("mine", true)
    try await model.uninstall("mine")
    model.reloadInstalled()
    XCTAssertEqual(model.settings.agentDebugIDs, [])
  }

  func testLetAgentsDebugIsKeptOnThisMac() throws {
    var settings = ExtensionSettings()
    settings.agentDebugIDs = ["mine"]
    let decoded = try JSONDecoder().decode(ExtensionSettings.self, from: JSONEncoder().encode(settings))
    XCTAssertEqual(decoded.agentDebugIDs, ["mine"])
    XCTAssertEqual(try JSONDecoder().decode(ExtensionSettings.self, from: Data("{}".utf8)).agentDebugIDs, [], "older files: none")
  }
}

/// The mock controller with a `setEnabled` that takes a while, as Chrome's does (management page round trips).
@MainActor
private final class SlowExtensionsController: ExtensionsController {
  let mock = MockExtensionsController()
  var installed: [ExtensionInfo] { mock.installed }
  var onChange: (@MainActor () -> Void)? {
    get { mock.onChange }
    set { mock.onChange = newValue }
  }
  var onInstallRequest: (@MainActor (any ExtensionInstallRequest) -> Void)? {
    get { mock.onInstallRequest }
    set { mock.onInstallRequest = newValue }
  }
  var webStoreURL: URL { mock.webStoreURL }
  func refresh() async {}
  /// The first `setEnabled`'s delay (a stuck Chrome call); the rest take 60 ms.
  var firstCallDelay: UInt64 = 60_000_000
  var refusesEnabling = false
  private var calls = 0
  func setEnabled(_ id: String, enabled: Bool) async throws {
    calls += 1
    try? await Task.sleep(nanoseconds: calls == 1 ? firstCallDelay : 60_000_000)
    if enabled, refusesEnabling { throw CancellationError() }
    try await mock.setEnabled(id, enabled: enabled)
  }
  func acceptNewPermissions(_ id: String, version: String?) async throws { try await mock.acceptNewPermissions(id, version: version) }
  func uninstall(_ id: String) async throws { try await mock.uninstall(id) }
  func loadUnpacked(at url: URL) async throws -> String { try await mock.loadUnpacked(at: url) }
  func actionState(_ id: String, for tab: any BrowserHandle) -> ExtensionActionState? { mock.actionState(id, for: tab) }
  func openAction(_ id: String, for tab: any BrowserHandle, presentation: ExtensionPopupPresentation) async throws -> (any BrowserHandle)? {
    try await mock.openAction(id, for: tab, presentation: presentation)
  }
}

/// Records `setEnabled(_:enabled:refresh:)` and `refresh()` calls to verify batch coalescing.
@MainActor
private final class BatchRecordingExtensionsController: ExtensionsController {
  struct Call: Equatable {
    var id: String
    var enabled: Bool
    var refresh: Bool
  }
  struct SyntheticFailure: Error {}
  let mock = MockExtensionsController()
  var installed: [ExtensionInfo] { mock.installed }
  var onChange: (@MainActor () -> Void)? {
    get { mock.onChange }
    set { mock.onChange = newValue }
  }
  var onInstallRequest: (@MainActor (any ExtensionInstallRequest) -> Void)? {
    get { mock.onInstallRequest }
    set { mock.onInstallRequest = newValue }
  }
  var webStoreURL: URL { mock.webStoreURL }
  var failID: String?
  private(set) var setEnabledCalls: [Call] = []
  private(set) var refreshCount = 0

  func resetLog() {
    setEnabledCalls = []
    refreshCount = 0
  }

  func refresh() async {
    refreshCount += 1
    await mock.refresh()
  }

  func setEnabled(_ id: String, enabled: Bool) async throws {
    try await setEnabled(id, enabled: enabled, refresh: true)
  }

  func setEnabled(_ id: String, enabled: Bool, refresh: Bool) async throws {
    setEnabledCalls.append(Call(id: id, enabled: enabled, refresh: refresh))
    if id == failID { throw SyntheticFailure() }
    try await mock.setEnabled(id, enabled: enabled, refresh: refresh)
  }

  func acceptNewPermissions(_ id: String, version: String?) async throws { try await mock.acceptNewPermissions(id, version: version) }
  func uninstall(_ id: String) async throws { try await mock.uninstall(id) }
  func loadUnpacked(at url: URL) async throws -> String { try await mock.loadUnpacked(at: url) }
  func actionState(_ id: String, for tab: any BrowserHandle) -> ExtensionActionState? { mock.actionState(id, for: tab) }
  func openAction(_ id: String, for tab: any BrowserHandle, presentation: ExtensionPopupPresentation) async throws -> (any BrowserHandle)? {
    try await mock.openAction(id, for: tab, presentation: presentation)
  }
}

/// Holds a withdrawn install's uninstall (`ExtensionsModel.beforeWithdrawnUninstall`) until released.
@MainActor
private final class WithdrawnGate {
  private var waiter: CheckedContinuation<Void, Never>?
  private var isOpen = false

  func wait() async {
    guard !isOpen else { return }
    await withCheckedContinuation { waiter = $0 }
  }

  func release() {
    isOpen = true
    waiter?.resume()
    waiter = nil
  }
}
