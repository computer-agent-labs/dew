#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import GRDB
import DewCore

/// Everything a `cmd` E2E test may change in the running app, captured before the test and put back after it, so the
/// suites that follow in the same launch (`scripts/run-e2e.sh all`: cmd → engine → selftest → ui → stress) start from
/// the same state as a fresh per-suite run.
///
/// Restored: open modals / extension popups, the current workspace, tabs and workspaces the test created (imports
/// included), extension activation / pins (and Chrome's enable state that follows them), command settings, saved
/// logins of the in-memory password store, synthetic Lazy Search history, history rows added to the database,
/// left / right panels, toasts. Mismatches after the restore fail the test that leaked them.
@MainActor
struct CommandTrackState {
  private let app: AppState
  private let system: CommandSystem
  private let workspaceID: String?
  private let workspaceIDs: Set<String>
  private let tabIDs: Set<String>
  private let commandSettings: CommandSettings
  private let extensionSettings: ExtensionSettings?
  private let extensionStates: ExtensionProfileStates?
  private let showLeftPanel: Bool
  private let rightPanelShowing: Bool
  private let sideViewType: SideViewType
  private let syntheticHistory: [HistoryEntry]
  private let credentials: Set<SavedCredential>
  private let toastIDs: Set<Toast.ID>
  private let database: (maxItemID: Int64, maxVisitID: Int64)?

  static func capture(app: AppState, system: CommandSystem, shell d: any E2EShellDriving) -> CommandTrackState {
    let workspaces = d.e2eWorkspaces()
    let database = try? app.database.writer.read { db in
      (try Int64.fetchOne(db, sql: "SELECT COALESCE(MAX(id), 0) FROM historyItem") ?? 0,
       try Int64.fetchOne(db, sql: "SELECT COALESCE(MAX(id), 0) FROM historyVisit") ?? 0)
    }
    return CommandTrackState(
      app: app, system: system, workspaceID: d.e2eCurrentWorkspaceID(), workspaceIDs: Set(workspaces.map(\.id)),
      tabIDs: Set(workspaces.flatMap { $0.tabs.map(\.id) }), commandSettings: system.env.settings.settings,
      extensionSettings: system.extensions?.model.settings, extensionStates: system.extensions?.model.profileStates, showLeftPanel: app.layout.showLeftPanel,
      rightPanelShowing: app.rightPanel.showing, sideViewType: app.rightPanel.sideViewType, syntheticHistory: system.env.syntheticHistory,
      credentials: Set((try? system.passwords?.controller.store.credentials()) ?? []), toastIDs: Set(app.toasts.toasts.map(\.id)),
      database: database.map { (maxItemID: $0.0, maxVisitID: $0.1) })
  }

  /// `snapshot`'s per-profile states for the extensions it knew; extensions that appeared since (e.g. the probe, loaded
  /// asynchronously at launch) keep their current states.
  static func restoring(_ snapshot: ExtensionProfileStates, known: [String], onto current: ExtensionProfileStates) -> ExtensionProfileStates {
    var result = snapshot
    for (id, states) in current.byExtension where snapshot.byExtension[id] == nil && !known.contains(id) { result.byExtension[id] = states }
    return result
  }

  /// `snapshot`'s defaults and (earlier builds') lists for the extensions it knew; extensions that appeared since keep
  /// their current lists.
  static func restoring(_ snapshot: ExtensionSettings, onto current: ExtensionSettings) -> ExtensionSettings {
    let known = Set(snapshot.knownIDs)
    func merge(_ now: [String], _ then: [String]) -> [String] { then + now.filter { !known.contains($0) && !then.contains($0) } }
    func merge(_ now: [String: [String]], _ then: [String: [String]]) -> [String: [String]] {
      var result: [String: [String]] = [:]
      for key in Set(now.keys).union(then.keys) {
        let list = merge(now[key] ?? [], then[key] ?? [])
        if !list.isEmpty || then[key] != nil { result[key] = list }
      }
      return result
    }
    var result = current
    result.globalActiveIDs = merge(current.globalActiveIDs, snapshot.globalActiveIDs)
    result.globalPinnedIDs = merge(current.globalPinnedIDs, snapshot.globalPinnedIDs)
    result.workspaceActiveIDs = merge(current.workspaceActiveIDs, snapshot.workspaceActiveIDs)
    result.workspacePinnedIDs = merge(current.workspacePinnedIDs, snapshot.workspacePinnedIDs)
    result.defaultPasswordManager = snapshot.defaultPasswordManager
    result.defaultAdBlocker = snapshot.defaultAdBlocker
    return result
  }

  /// `settings` with only the extensions in `ids` in its lists, as the model keeps them once Chrome's list is current
  /// (`ExtensionsModel.reloadInstalled`).
  static func listed(_ settings: ExtensionSettings, _ ids: Set<String>) -> ExtensionSettings {
    var result = settings
    result.knownIDs.removeAll { !ids.contains($0) }
    result.globalActiveIDs.removeAll { !ids.contains($0) }
    result.globalPinnedIDs.removeAll { !ids.contains($0) }
    for key in result.workspaceActiveIDs.keys { result.workspaceActiveIDs[key]?.removeAll { !ids.contains($0) } }
    for key in result.workspacePinnedIDs.keys { result.workspacePinnedIDs[key]?.removeAll { !ids.contains($0) } }
    // A workspace whose list that empties is the same as one without a list.
    result.workspaceActiveIDs = result.workspaceActiveIDs.filter { !$0.value.isEmpty }
    result.workspacePinnedIDs = result.workspacePinnedIDs.filter { !$0.value.isEmpty }
    return result
  }

  func restore(_ ctx: E2EContext, shell d: any E2EShellDriving) async {
    var restored: [String] = []

    // Modals and popups first: closing a docked extension popup would otherwise reopen the manager later.
    if let extensions = system.extensions, extensions.popup != nil {
      extensions.closePopup()
      restored.append("extension popup")
    }
    if system.env.modals.modal != nil {
      system.env.modals.dismiss()
      restored.append("modal")
    }

    // Workspace, tabs, workspaces.
    if let workspaceID, d.e2eCurrentWorkspaceID() != workspaceID, d.e2eWorkspaces().contains(where: { $0.id == workspaceID }) {
      await d.e2eSelectWorkspace(id: workspaceID)
      restored.append("current workspace")
    }
    let workspaces = d.e2eWorkspaces()
    let newTabs = workspaces.filter { workspaceIDs.contains($0.id) }.flatMap(\.tabs).map(\.id).filter { !tabIDs.contains($0) }
    if !newTabs.isEmpty {
      await d.e2eCloseTabs(ids: newTabs)
      restored.append("\(newTabs.count) tab(s)")
    }
    let newWorkspaces = workspaces.map(\.id).filter { !workspaceIDs.contains($0) }
    for id in newWorkspaces { await d.e2eDeleteWorkspace(id: id) }
    if !newWorkspaces.isEmpty { restored.append("\(newWorkspaces.count) workspace(s)") }

    // Extensions: states / pins per profile and defaults, then Chrome's enable state (Personal's).
    var extensionsRestored = true
    if let extensions = system.extensions, let extensionSettings {
      let model = extensions.model
      let target = Self.restoring(extensionSettings, onto: model.settings)
      let targetStates = extensionStates.map { Self.restoring($0, known: extensionSettings.knownIDs, onto: model.profileStates) }
      if model.settings != target || (targetStates != nil && model.profileStates != targetStates) {
        model.replaceSettings(target, states: targetStates)
        restored.append("extension settings")
      }
      extensionsRestored = targetStates == nil || model.profileStates == targetStates
      await model.syncChromeEnabledState()
      // What Chrome should have enabled is asked again on every look, and Chrome synced to it when it changes: a refresh
      // that brings a change Dew hadn't heard of reloads the model (onChange), and an extension it meets there for the
      // first time can become active (one installed outside Dew is active everywhere). Right after launch, before the
      // engine's first listing (1.5 s in), that is the probe `run-e2e.sh` loads: compared with the list from before the
      // refresh, a test that ended that early failed its cleanup on every bare launch.
      var wanted = model.chromeEnabledIDs()
      let synced = await ctx.poll(timeout: 10, interval: 0.1) {
        await extensions.controller.refresh()
        let now = model.chromeEnabledIDs()
        if now != wanted {
          wanted = now
          await model.syncChromeEnabledState()
        }
        return extensions.controller.installed.allSatisfy { $0.isEnabled == wanted.contains($0.id) }
      }
      // Scopes a test changed late (a leftover task) for an extension the snapshot knew still fail, whatever Chrome now
      // matches. Extensions Chrome no longer lists are left out of both sides once its list is current: the model drops
      // them from its lists then (a saved profile's uninstalled ones, which the snapshot still names), and that is no
      // leak.
      var expected = Self.restoring(extensionSettings, onto: model.settings), actual = model.settings
      if extensions.controller.isInstalledListCurrent {
        let ids = Set(extensions.controller.installed.map(\.id))
        (expected, actual) = (Self.listed(expected, ids), Self.listed(actual, ids))
      }
      extensionsRestored = extensionsRestored && actual == expected
      model.reloadInstalled()
      ctx.expect(synced, "cleanup: Chrome's extension enable state matches the restored states",
                 extensions.controller.installed.map { "\($0.name)=\($0.isEnabled)" }.joined(separator: ", ")
                   + "; wanted: \(wanted.sorted().joined(separator: ", "))")
    }

    // Settings, saved logins, synthetic history.
    if system.env.settings.settings != commandSettings {
      system.env.settings.restore(commandSettings)
      restored.append("command settings")
    }
    if let store = system.passwords?.controller.store, let now = try? store.credentials() {
      let added = now.filter { !credentials.contains($0) }
      for credential in added { try? store.delete(host: credential.host, username: credential.username) }
      if !added.isEmpty { restored.append("\(added.count) saved login(s)") }
    }
    var reindex = false
    if system.env.syntheticHistory.map(\.id) != syntheticHistory.map(\.id) {
      system.env.syntheticHistory = syntheticHistory
      restored.append("synthetic history")
      reindex = true
    }

    // History rows added during the test (page visits).
    if let database {
      let removed = try? await app.database.writer.write { db -> Int in
        try db.execute(sql: "DELETE FROM historyVisit WHERE id > ?", arguments: [database.maxVisitID])
        var count = db.changesCount
        try db.execute(sql: "DELETE FROM historyItem WHERE id > ?", arguments: [database.maxItemID])
        count += db.changesCount
        return count
      }
      if let removed, removed > 0 {
        await app.historyIndex.reload(from: app.history)
        restored.append("history rows")
        reindex = true
      }
    }
    if reindex { await LazySearchSnapshot.prewarm(system.env) }

    // Panels and toasts.
    if app.layout.showLeftPanel != showLeftPanel {
      app.layout.showLeftPanel = showLeftPanel
      restored.append("left panel")
    }
    if app.rightPanel.showing != rightPanelShowing || (rightPanelShowing && app.rightPanel.sideViewType != sideViewType) {
      if rightPanelShowing { app.rightPanel.sideViewType = sideViewType }
      app.rightPanel.showing = rightPanelShowing
      app.refreshDisplayedTabs()
      restored.append("right panel")
    }
    for toast in app.toasts.toasts where !toastIDs.contains(toast.id) { app.toasts.dismiss(id: toast.id) }
    await ctx.sleep(0.3)

    ctx.log("state restored: \(restored.isEmpty ? "nothing changed" : restored.joined(separator: ", "))")
    ctx.expect(d.e2eCurrentWorkspaceID() == workspaceID, "cleanup: back on the workspace the test started in")
    ctx.expect(Set(d.e2eWorkspaces().map(\.id)) == workspaceIDs, "cleanup: no workspace left behind")
    ctx.expect(extensionsRestored, "cleanup: extension scopes / pins restored")
    ctx.expect(app.rightPanel.showing == rightPanelShowing, "cleanup: right panel restored")
    ctx.expect(system.env.modals.modal == nil, "cleanup: no command modal left open")
  }
}
