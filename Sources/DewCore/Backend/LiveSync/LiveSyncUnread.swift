import Foundation
import GRDB
import os

/// Parks unreadable database rows in `LiveSyncState.unapplied` so live sync never sends deletes or defaulted fields
/// for rows that simply could not be read.
@MainActor
public enum LiveSyncUnread {
  /// Marks every record affected by `unread` as unapplied in `state`:
  /// - Missing rows (`unread.rows` and missing members of `unread.collections`), plus any children whose parent was lost
  ///   (cascading workspace -> folder/page/rule, folder -> divider, profile -> profile favorite, bookmark -> child,
  ///   agentThread -> agentEvent), wait in `unapplied`. Absent rows get `shown = nil`; synthesized defaults (like
  ///   `Personal`, `site/default`, `tweakSettings`, or an adopted stand-in profile) get `shown = local` so defaults
  ///   never overwrite the account while explicit edits made before reconnect still sync.
  /// - Present rows with partly unread fields (`unread.partly`) or references to lost ids get targeted `shown` (from
  ///   existing `shown` or `expectedFields`, replacing only the damaged/broken fields with `local`) so healthy offline
  ///   edits still sync while damaged fields stay protected. If a partly-unread row has no `local` record (e.g. a
  ///   favorite whose url failed to parse), it is treated as lost (`shown = nil`).
  /// - Pending local deletes stand; pending local creates stay in `unapplied` without fabricating a fake `base`.
  /// Returns every key whose ledger state changed.
  @discardableResult
  public static func hold(_ unread: UnreadRows, local: [LiveRecordKey: LiveFields], library: BrowserLibrary,
                          state: inout LiveSyncState) -> Set<String> {
    guard !unread.isEmpty else { return [] }

    // Hydrate retired agent threads from live sync's `agentretired` rows when the local setting couldn't be read.
    if unread.retiredAgentThreadsUnread {
      takeRetired(from: state, into: library)
    }

    func localFields(for wireKey: LiveRecordKey, canonical: LiveRecordKey) -> LiveFields? {
      local[wireKey] ?? local[canonical]
    }

    // Collect every live tracked key using `expectedFields` (merges `base`, `pending`, and `held` so pending-only
    // references and offline creates are included too).
    var tracked: [String: LiveFields] = [:]
    for k in Set(state.base.keys).union(state.pending.keys) {
      if let fields = LiveSyncEngine.expectedFields(k, state) {
        tracked[k] = fields
      }
    }

    var lost = Set<String>()
    var lostIDs: [String: Set<String>] = [:]
    for key in unread.rows {
      lostIDs[key.collection, default: []].insert(key.id)
    }
    // Include unreadable private/damaged-`isPrivate` workspace ids in `lostIDs` (without parking the workspace itself)
    // so synced rules and workspace-scoped tweaks referencing them are parked instead of deleted.
    if !unread.privateWorkspaces.isEmpty {
      lostIDs[LiveSyncRecords.workspace, default: []].formUnion(unread.privateWorkspaces)
    }

    // Direct hits: explicitly unreadable rows, or any tracked record in an unreadable-id collection missing locally.
    for k in tracked.keys {
      guard let wireKey = LiveRecordKey(string: k) else { continue }
      let canonical = LiveSyncNames.current(wireKey)
      if unread.rows.contains(canonical) || unread.rows.contains(wireKey) {
        lost.insert(k)
        lostIDs[canonical.collection, default: []].insert(canonical.id)
      } else if unread.collections.contains(canonical.collection) && localFields(for: wireKey, canonical: canonical) == nil {
        lost.insert(k)
        lostIDs[canonical.collection, default: []].insert(canonical.id)
      }
    }

    // Cascade containment: a lost container (workspace, folder, profile, bookmark, agent thread) holds all its children.
    var grew = true
    while grew {
      grew = false
      for (k, fields) in tracked where !lost.contains(k) {
        guard let wireKey = LiveRecordKey(string: k) else { continue }
        let canonical = LiveSyncNames.current(wireKey)
        if isChild(canonical.collection, fields: fields, of: lostIDs) {
          lost.insert(k)
          lostIDs[canonical.collection, default: []].insert(canonical.id)
          grew = true
        }
      }
    }

    var changed = Set<String>()
    for k in lost {
      if state.pending[k]?.delete != nil { continue }
      guard state.base[k] != nil || state.pending[k]?.create == true else { continue }
      guard let wireKey = LiveRecordKey(string: k) else { continue }
      let canonical = LiveSyncNames.current(wireKey)
      let presentLocal = localFields(for: wireKey, canonical: canonical)
      let wasUnapplied = state.unapplied.contains(k)
      let inserted = state.unapplied.insert(k).inserted
      let prevShown = state.shown[k]
      // Missing rows keep `shown = nil` (so `diff` never sends deletes and `unappliedPlan` restores pending fields).
      // Present records (synthesized defaults like Personal / site/default / adopted stand-in profile, or healthy
      // children kept in memory) preserve an existing `shown` across repeated `hold` calls so sync-off edits survive;
      // on first park, healthy children start from `expectedFields` while synthesized defaults start from `local`.
      if let presentLocal {
        if !(wasUnapplied && prevShown != nil) {
          let isSynthesizedDefault = (canonical.collection == LiveSyncRecords.profile && unread.rows.contains(canonical))
            || (canonical.collection == LiveSyncRecords.site && canonical.id == LiveSyncRecords.defaultSiteID)
            || canonical.collection == LiveSyncRecords.tweakSettings
            || canonical.collection == LiveSyncRecords.settings
          state.shown[k] = isSynthesizedDefault ? presentLocal : (tracked[k] ?? presentLocal)
        }
      } else {
        state.shown.removeValue(forKey: k)
      }
      let clearedHeld = state.held.removeValue(forKey: k) != nil
      if inserted || prevShown != state.shown[k] || clearedHeld {
        changed.insert(k)
      }
    }

    // Partly unread rows and healthy rows that reference a lost record:
    // - If the record couldn't produce a local record (`localFields == nil`, e.g. a favorite with an unparseable url),
    //   park it as lost (`shown = nil`) so `diffAll` never deletes it.
    // - Otherwise, start from existing `shown` or `expectedFields` and replace ONLY the damaged/broken fields with
    //   `local` (mapping canonical field names to format-0 wire names when `wireFormat < 1`) so healthy offline edits
    //   still sync while damaged defaults/broken references stay protected.
    for (k, fields) in tracked where !lost.contains(k) {
      if state.pending[k]?.delete != nil { continue }
      guard state.base[k] != nil || state.pending[k]?.create == true else { continue }
      guard let wireKey = LiveRecordKey(string: k) else { continue }
      let canonical = LiveSyncNames.current(wireKey)
      let brokenPartly = (unread.partly[canonical] ?? []).union(unread.partly[wireKey] ?? [])
      let brokenRefs = referencesLostFields(canonical.collection, fields: fields, lostIDs: lostIDs)
      let broken = brokenPartly.union(brokenRefs)
      guard !broken.isEmpty else { continue }
      let inserted = state.unapplied.insert(k).inserted
      let prevShown = state.shown[k]
      if let presentLocal = localFields(for: wireKey, canonical: canonical) {
        var targetShown = state.shown[k] ?? fields
        var wireBroken = broken
        if state.wireFormat < 1 {
          for field in broken {
            wireBroken.formUnion(LiveSyncNames.wire([field: .null], in: canonical.collection, format: state.wireFormat).keys)
          }
        }
        for field in wireBroken {
          if let val = presentLocal[field] {
            targetShown[field] = val
          } else {
            targetShown.removeValue(forKey: field)
          }
        }
        state.shown[k] = targetShown
      } else {
        state.shown.removeValue(forKey: k)
      }
      let clearedHeld = state.held.removeValue(forKey: k) != nil
      if inserted || prevShown != state.shown[k] || clearedHeld { changed.insert(k) }
    }

    return changed
  }

  /// Persists `unread` directly into `liveRecord` during `SessionStore.loadLibrary` (even when live sync is currently
  /// off or offline) so `unapplied` survives relaunches and startup tidy-ups until sync reconnects.
  /// Returns `true` if a live sync ledger existed and was updated cleanly.
  @discardableResult
  public static func holdInFile(library: BrowserLibrary, unread: UnreadRows, in database: AppDatabase) -> Bool {
    guard !unread.isEmpty else { return true }
    do {
      let loaded: LiveSyncState? = try database.writer.read { db in
        let (meta, corruptMeta) = try LiveSyncLedger.readMetaRows(db)
        guard let account = meta[LiveMetaRecord.account] ?? nil, !account.isEmpty else { return nil }
        var state = LiveSyncState()
        state.wireFormat = (meta[LiveMetaRecord.wireFormat] ?? nil).flatMap(Int.init) ?? 0
        state.baseUnread = corruptMeta || (meta[LiveMetaRecord.baseUnread] ?? nil) == "1"
        try LiveSyncLedger.readRecordRows(db, into: &state)
        return state
      }
      guard var state = loaded else { return false }
      let local = LiveSyncNames.wire(LiveSyncRecords.all(LiveSyncSources(library: library)), format: state.wireFormat)
      let changed = hold(unread, local: local, library: library, state: &state)
      guard !changed.isEmpty || state.baseUnread else { return true }
      var jsonWriter = LiveLedgerJSON()
      var writes = LiveStateWrites()
      writes.rows.reserveCapacity(changed.count)
      for key in changed.sorted() {
        writes.rows.append(LiveRecordRow(key: key,
                                         base: state.base[key].flatMap { jsonWriter.encode($0) },
                                         pending: state.pending[key].flatMap { jsonWriter.encode($0) },
                                         held: state.held[key].flatMap { jsonWriter.encode($0) },
                                         unapplied: state.unapplied.contains(key),
                                         shown: state.shown[key].flatMap { jsonWriter.encode($0) }))
      }
      if state.baseUnread {
        writes.meta.append(LiveMetaRecord(key: LiveMetaRecord.baseUnread, value: "1"))
      }
      try database.writer.write { db in try writes.apply(db) }
      return true
    } catch {
      Logger(subsystem: "com.dewbrowser.macos", category: "live-sync")
        .error("holding unreadable rows in ledger failed: \(String(describing: error), privacy: .public)")
      return false
    }
  }

  private static func isChild(_ collection: String, fields: LiveFields, of lostIDs: [String: Set<String>]) -> Bool {
    switch collection {
    case LiveSyncRecords.page, LiveSyncRecords.folder, LiveSyncRecords.rule:
      if let ws = fields["workspace"]?.string, lostIDs[LiveSyncRecords.workspace]?.contains(ws) == true { return true }
      return false
    case LiveSyncRecords.tweak:
      if let ws = fields["recipe"]?.object?["where"]?.object?["workspace"]?.string,
         lostIDs[LiveSyncRecords.workspace]?.contains(ws) == true { return true }
      return false
    case LiveSyncRecords.divider:
      if let folder = fields["folder"]?.string, lostIDs[LiveSyncRecords.folder]?.contains(folder) == true { return true }
      return false
    case LiveSyncRecords.favorite:
      // `FavoriteScope.storageKey` stores a profile scope as the bare profile UUID string.
      if let scope = fields["scope"]?.string, lostIDs[LiveSyncRecords.profile]?.contains(scope) == true { return true }
      return false
    case LiveSyncRecords.bookmark:
      if let parent = fields["parent"]?.string, lostIDs[LiveSyncRecords.bookmark]?.contains(parent) == true { return true }
      return false
    case LiveSyncRecords.agentEvent:
      if let thread = fields["thread"]?.string, lostIDs[LiveSyncRecords.agentThread]?.contains(thread) == true { return true }
      return false
    default:
      return false
    }
  }

  /// Returns the specific field names on a healthy record that reference a lost record id.
  private static func referencesLostFields(_ collection: String, fields: LiveFields, lostIDs: [String: Set<String>]) -> Set<String> {
    var out = Set<String>()
    switch collection {
    case LiveSyncRecords.page:
      if let p = fields["parent"]?.string, lostIDs[LiveSyncRecords.page]?.contains(p) == true { out.insert("parent") }
      if let a = fields["attachedTo"]?.string, lostIDs[LiveSyncRecords.page]?.contains(a) == true { out.insert("attachedTo") }
      if let f = fields["folder"]?.string, lostIDs[LiveSyncRecords.folder]?.contains(f) == true { out.insert("folder") }
      if let d = fields["divider"]?.string, lostIDs[LiveSyncRecords.divider]?.contains(d) == true { out.insert("divider") }
      if let p = fields["profile"]?.string, lostIDs[LiveSyncRecords.profile]?.contains(p) == true { out.insert("profile") }
    case LiveSyncRecords.workspace:
      if let p = fields["profile"]?.string, lostIDs[LiveSyncRecords.profile]?.contains(p) == true { out.insert("profile") }
    case LiveSyncRecords.folder, LiveSyncRecords.divider:
      if let b = fields["before"]?.string, lostIDs[LiveSyncRecords.page]?.contains(b) == true { out.insert("before") }
      if let a = fields["after"]?.string, lostIDs[LiveSyncRecords.page]?.contains(a) == true { out.insert("after") }
    case LiveSyncRecords.settings:
      if let p = fields["defaultProfile"]?.string, lostIDs[LiveSyncRecords.profile]?.contains(p) == true { out.insert("defaultProfile") }
    default:
      break
    }
    return out
  }

  private static func takeRetired(from state: LiveSyncState, into library: BrowserLibrary) {
    let prefix = LiveSyncRecords.agentRetired + "/"
    var retired: [UUID: Date] = [:]
    var privateIDs = Set<UUID>()
    for (k, base) in state.base where k.hasPrefix(prefix) && !base.isDeleted {
      guard let id = UUID(uuidString: String(k.dropFirst(prefix.count))),
            let at = base.fields["at"]?.number else { continue }
      retired[id] = Date(timeIntervalSince1970: at)
      if base.fields["private"]?.bool == true { privateIDs.insert(id) }
    }
    for (k, pending) in state.pending where k.hasPrefix(prefix) && pending.delete == nil {
      guard let id = UUID(uuidString: String(k.dropFirst(prefix.count))),
            let at = pending.fields["at"]?.value.number else { continue }
      retired[id] = Date(timeIntervalSince1970: at)
      if pending.fields["private"]?.value.bool == true { privateIDs.insert(id) }
    }
    guard !retired.isEmpty else { return }
    library.changeLog.withoutRecording {
      for (id, at) in retired where library.retiredAgentThreads[id] == nil {
        library.retiredAgentThreads[id] = at
        if privateIDs.contains(id) { library.privatelyRetiredAgentThreads.insert(id) }
      }
    }
  }
}
