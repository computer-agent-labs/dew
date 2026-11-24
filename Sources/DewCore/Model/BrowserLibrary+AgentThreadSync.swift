import CryptoKit
import Foundation

/// What became of a reply or answer another Mac sent to one of this Mac's threads: its delivery, and what
/// to say under it there.
public struct AgentDeliveryResult: Sendable, Equatable {
  public var delivery: AgentThreadEvent.Delivery
  public var note: String?

  public init(_ delivery: AgentThreadEvent.Delivery, note: String? = nil) {
    self.delivery = delivery
    self.note = note
  }
}

/// Agents' threads on every Mac of the account: which threads may go up, the threads taken back for good
/// (`retiredAgentThreads`), Dew Agent's turns as
/// events another Mac can draw, and another Mac's replies this Mac delivers. The Agents workspace, its pages and folders
/// stay on each Mac: only the threads and their events sync.
extension BrowserLibrary {
  // MARK: Which threads sync

  /// The thread may be on the account's records: another Mac's thread shown here, or one of this
  /// Mac's whose source is known and not private: none by design (a hub or outside agent's thread), or a workspace that
  /// syncs and isn't incognito. A source that's missing or not checked (a thread kept before this was, whose workspace
  /// is gone) keeps it here. Never one taken back (`retiredAgentThreads`), nor one whose source is private now.
  public func agentThreadSyncs(_ thread: AgentThread) -> Bool {
    guard retiredAgentThreads[thread.id] == nil else { return false }
    if thread.isRemote { return true }
    guard thread.sourceIsPrivate != true else { return false }
    guard let source = thread.sourceWorkspaceID else {
      // Source-less by design: started in the hub, or an outside agent's. A panel thread always had a source.
      return thread.surface != .panel || thread.sourceIsPrivate == false
    }
    guard let ws = workspace(withID: source) else {
      // Gone since: checked when it was (it went up then), it keeps syncing; never checked, it stays here.
      return thread.sourceIsPrivate == false
    }
    if ws.isPrivate { return false }
    return thread.sourceIsPrivate == false || LiveSyncRecords.isSynced(ws, in: self)
  }

  /// Before a sync: every thread of this Mac's that may sync is marked checked and stamped with this Mac
  /// (`executionMacID`, its name), once; one whose source turned private is marked so for good and taken back
  /// (`retireAgentThread`), as is one an earlier pass let go up. Recorded, so the rows say so.
  public func settleAgentThreadSync(device: String, deviceName: String, now: Date = Date()) {
    for thread in agentThreads where !thread.isRemote && retiredAgentThreads[thread.id] == nil {
      let sourceIsPrivate = thread.sourceWorkspaceID.flatMap(workspace(withID:))?.isPrivate == true
      if sourceIsPrivate {
        // Turned private: it was eligible (it may have gone up), so it's taken back everywhere.
        let mayHaveGoneUp = thread.sourceIsPrivate == false
        updateAgentThread(thread.id) { $0.sourceIsPrivate = true }
        if mayHaveGoneUp { retireAgentThread(thread.id, now: now) }
        continue
      }
      guard agentThreadSyncs(thread) else { continue }
      updateAgentThread(thread.id) {
        $0.sourceIsPrivate = false
        if $0.executionMacID == nil { $0.executionMacID = device }
        if $0.executionMacID == device, $0.executionMacName != deviceName { $0.executionMacName = deviceName }
      }
    }
  }

  /// Takes a thread back for good, on every Mac: deleted, or its source turned private. Its id is kept
  /// (`retiredAgentThreads`, synced as `agentretired`), so no Mac's late write shows or delivers it again; live sync takes
  /// what of it went up back (tombstones). The thread itself stays where the caller leaves it (a private one stays here).
  public func retireAgentThread(_ id: UUID, now: Date = Date()) {
    guard retiredAgentThreads[id] == nil else { return }
    retiredAgentThreads[id] = now
    changeLog.touchSetting(SettingKey.retiredAgentThreads)
  }

  /// Another Mac's retirements, as they come (`LiveSyncApplier`): kept, never sent back as this Mac's change.
  func takeRetiredAgentThreads(_ retired: [UUID: Date]) {
    var changed = false
    for (id, at) in retired where retiredAgentThreads[id] == nil {
      retiredAgentThreads[id] = at
      changed = true
    }
    if changed { changeLog.touchSetting(SettingKey.retiredAgentThreads) }
  }

  // MARK: Dew Agent's turns as events




  // MARK: Another Mac's replies

  /// Replies and answers typed on another Mac for one of this Mac's threads, waiting to be delivered here (`fromMac` another Mac, `sending`), oldest first.
  public func remoteAgentEventsToDeliver(device: String) -> [AgentThreadEvent] {
    agentThreads.filter { !$0.isRemote }.flatMap { thread in
      agentThreadEvents(thread.id).filter { event in
        event.author == .person && (event.kind == .reply || event.kind == .answer) && event.delivery == .sending
          && event.fromMac != nil && event.fromMac != device
      }
    }.sorted(by: AgentThreadEvent.inOrder)
  }

  /// The one place another Mac's reply to an outside agent's thread is handed to the agent. Today: `pull`,
  /// so `dew replies` hands it over; a push route (T3 Code, a run Dew started) takes it here once those land.
  public func deliverRemoteReply(_ event: AgentThreadEvent) {
    updateAgentThreadEvent(event.id) {
      $0.delivery = .pull
      $0.deliveryNote = nil
    }
  }
}
