import AppKit
import DewCore

/// Sync: the app's side of `SyncService` and live sync (in DewCore) — what only the app can do around the other
/// Macs' changes: unload pages before they go, then refresh the shown pages, site settings and the
/// history index.
extension AppState {
  /// Builds sync for this profile and follows the account (called by `installBackend` before the account starts).
  func installCloudSync(backend: DewBackend, modals: ModalCenter, shortcuts: ShortcutStore, userDataDirectory: URL) {
    let sync = SyncService(backend: backend, defaults: defaults, modals: modals)
    backend.sync = sync
    installLiveSync(backend: backend, sync: sync, shortcuts: shortcuts)
    sync.start()
    // At launch the account's routing ran before sync existed (`installBackend`): a synced library on a new Mac turns
    // Workspaces & Pages on now, from the cached profile, not at the next check-in.
    syncLibraryOnNewMac(backend.account)
  }

  /// Live sync: the session store hands it each batch's changes, it unloads pages
  /// before the other Mac's changes take them away, and tidies up after.
  private func installLiveSync(backend: DewBackend, sync: SyncService, shortcuts: ShortcutStore) {
    let sources = LiveSyncSources(library: library, preferences: preferences, dewAgent: backend.dewAgentSettings, shortcuts: shortcuts,
                                  tips: tips)
    let live = LiveSyncService(backend: backend, sources: sources, session: session, history: history)
    live.sync = sync
    live.cookies = LiveCookies(store: EngineCookieStore(engine: engine))
    live.willRemoveTabs = { [weak self] tabs in
      guard let self else { return }
      // Closed on the other Mac: not marked done here, so their pop-ups are closed as a closed page's are.
      for tab in tabs { self.effects.closePopup(ofClosed: tab); self.effects.unload(tab) }
      self.undoStack.removeAll { _ in true }
    }
    live.didChangeWorkspaceProfiles = { [weak self] ids in
      guard let self else { return }
      for id in ids {
        if let workspace = self.library.workspace(withID: id) {
          // As for a local profile edit: the active window leaves an applet from its old set. Other windows are
          // checked by BrowserWindows, and an applet whose scope still matches stays open.
          if workspace === self.library.currentWorkspace, let applet = self.library.activeApplet,
             applet.appletScope != workspace.appletScope { self.actions.leaveApplet() }
          self.services.windows.workspaceProfileDidChange(workspace)
        }
      }
    }
    live.didApply = { [weak self] summary in self?.finishLiveSync(summary) }
    // Another Mac's Clear history: suggestions forget what they saw too (c1).
    live.onHistoryCleared = { [weak self] in self?.services.suggestions.clearLog() }
    // The account has another Mac: suggestions about other Macs may be offered (c2).
    live.onAnotherMac = { [weak self] in self?.services.suggestions.noteAnotherMac() }
    // A join where this Mac and the account both have a session asks how to join.
    live.asksJoin = { [weak sync] question in sync?.showJoinQuestion(question) }
    // Agents' threads on the account's other Macs: a chat row each in the hub, with no folder,
    // and gone with their pages when taken away there.
    live.openAgentThread = { [weak self] thread in self?.actions.openAgentThread(thread) }
    live.deleteAgentThread = { [weak self] id in self?.actions.deleteAgentThread(id, retire: false) }
    // One of this Mac's own threads archived or brought back on another Mac: as here (its run stopped, its pages
    // unloaded), at the time it was there.
    live.archiveAgentThread = { [weak self] id, at in
      guard let self else { return }
      if let at {
        actions.archiveAgentThreads([id], announce: false)
        library.updateAgentThread(id) { $0.archivedAt = at }
      } else {
        actions.unarchiveAgentThreads([id])
      }
    }
    live.onRemoteDewAgentQuestion = { [weak self] thread, event in
      await self?.askDewFromAnotherMac(thread, event) ?? AgentDeliveryResult(.refused, note: "Dew closed before Dew Agent was asked")
    }
    live.onRemoteAnswer = { [weak self] _, event in
      AppExtras.appChat?.answerFromAnotherMac(event) ?? AgentDeliveryResult(.refused)
    }
    liveSync = live
    sync.live = live
    connectExtensionsToLiveSync()
  }

  /// The account's extensions and defaults sync once both exist (`LiveSyncService.attachExtensions`: the extensions are
  /// made after live sync at a launch, before it after an account switch).
  func connectExtensionsToLiveSync() {
    guard let live = liveSync, let extensions else { return }
    live.attachExtensions(extensions.model)
    live.onExtensionsJoined = { [weak extensions] in extensions?.accountExtensionsJoined() }
  }

  /// After the other Mac's changes: every window shows what's there now.
  private func finishLiveSync(_ summary: LiveSyncApplySummary) {
    actions.ensureSharedWithMe()
    // Quick may have come from the other Mac with a locked page (an earlier build): it lets go, and the other
    // Mac is told (recorded).
    actions.ensureQuick().settleQuick()
    // Agents isn't synced: put back as Dew has it, whatever came in.
    actions.ensureAgents()
    library.republish(summary.republish)
    _ = actions.ensureWorkspaceExists()
    for profile in summary.deletedProfiles { effects.deleteProfileData(profile.engineProfile) }
    actions.unloadUnshownApplets()
    // A Mac on a build from before the Locked section may have locked a subpage where it is: it goes above the hairline.
    // (Folders are left as they come: theirs and their pages' changes can be in separate batches.)
    if !summary.isEmpty { actions.repairLockedSections() }
    if summary.sitesChanged {
      runtime.sitePreferenceDidChange(host: nil)
      enginePreferences.applyDefaultContentSettings()
    }
    for window in allWindows { window.refreshDisplayedTabs(immediately: true) }
    if summary.historyChanged { Task { await historyIndex.reload(from: history) } }
  }
}

extension AppState {
  /// A reply typed on another Mac to one of this Mac's Dew Agent threads: refused in a build without Dew Agent.
  func askDewFromAnotherMac(_ thread: AgentThread, _ event: AgentThreadEvent) async -> AgentDeliveryResult {
    AgentDeliveryResult(.refused, note: "Dew Agent isn't available on \(backend?.config.deviceName ?? "that Mac")")
  }

  /// An answer typed on another Mac to a question an agent here asks (`dew ask-human`, by its id): given to it if it's
  /// still open, else refused (it was answered here first, or taken back).
  func answerFromAnotherMac(_ event: AgentThreadEvent) -> AgentDeliveryResult {
    guard let id = event.requestID, AgentPresence.shared.openQuestions.contains(where: { $0.id == id }) else {
      return AgentDeliveryResult(.refused, note: "Already answered, or no longer asked")
    }
    let words = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
    AgentPresence.shared.resolve(id, words.hasPrefix("Can't") ? .cant(nil) : .done(nil))
    return AgentDeliveryResult(.delivered)
  }
}
