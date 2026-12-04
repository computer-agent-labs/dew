import Foundation

/// Records and fields under the names they had before sync format 1, read as their names now. Until format 1 a favorite
/// was a record of `applet`, a page's, folder's or favorite's pin its `locked` and `lockedUrl` fields, and three of the
/// account's settings and some command ids had the old words (`LegacyNames`). They still come in: from the account's
/// rows a Mac on format 1 hasn't moved yet, and from a version history restore of a copy made before.
///
/// The first Mac on format 1 moves them as it diffs (`LiveSyncRecords.structure` names the old collection, so a record
/// there is one this Mac no longer has, and goes): it sends each favorite under `favorite` and deletes it under `applet`,
/// a remap likewise. So for a while the account can hold both keys of one item, and a pull can bring the old key's
/// delete before, with or after the new key's record. One rule keeps that from losing anything: an item is there while
/// either of its keys is a live row on the server. A delete of one key goes to the model only when the other isn't live.
public enum LiveSyncNames {
  /// The key now of a record under a name from before.
  public static func current(_ key: LiveRecordKey) -> LiveRecordKey {
    if key.collection == LegacyNames.favoriteCollection { return LiveRecordKey(LiveSyncRecords.favorite, key.id) }
    if key.collection == LiveSyncRecords.remap, let id = LegacyNames.commandIDs[key.id] { return LiveRecordKey(LiveSyncRecords.remap, id) }
    return key
  }

  /// The keys from before that name the same item as `key` (a key now).
  static func earlier(_ key: LiveRecordKey) -> [LiveRecordKey] {
    switch key.collection {
    case LiveSyncRecords.favorite: return [LiveRecordKey(LegacyNames.favoriteCollection, key.id)]
    case LiveSyncRecords.remap: return LegacyNames.commandIDs.filter { $0.value == key.id }.map { LiveRecordKey(LiveSyncRecords.remap, $0.key) }
    default: return []
    }
  }

  /// A collection's fields before format 1, with their names now.
  static func renamedFields(_ collection: String) -> [String: String] {
    switch collection {
    case LiveSyncRecords.page, LiveSyncRecords.folder, LiveSyncRecords.favorite, LegacyNames.favoriteCollection: return LegacyNames.pinFields
    case LiveSyncRecords.settings: return LegacyNames.settingFields
    default: return [:]
    }
  }

  /// The name before of a field now, in a record of `collection`.
  static func earlierField(_ field: String, in collection: String) -> String? {
    renamedFields(collection).first { $0.value == field }?.key
  }

  /// A record's fields under their names now. A field's name before counts only where the row (`times`) has no newer
  /// or as new a value under its name now, whether or not that one is given here (a field this Mac has a change of
  /// waiting isn't): a row a Mac on format 1 has moved keeps the old field, older than the new one, for good. With no
  /// times known, the name now wins when given.
  public static func current(_ fields: LiveFields, in collection: String, times: [String: Double]? = nil) -> LiveFields {
    let renamed = renamedFields(collection)
    guard fields.keys.contains(where: { renamed[$0] != nil }) else { return fields }
    var out = fields.filter { renamed[$0.key] == nil }
    for (old, now) in renamed {
      guard let value = fields[old] else { continue }
      if let newer = times?[now], newer >= (times?[old] ?? -1) { continue }
      if times?[now] == nil, times?[old] == nil, out[now] != nil { continue }
      out[now] = value
    }
    return out
  }

  /// The live row this Mac's state has under a key before of `key` (a key now), when there's none under `key`.
  static func earlierRow(_ key: LiveRecordKey, in state: LiveSyncState) -> LiveSyncState.Base? {
    for old in earlier(key) {
      if let row = state.base[old.string], !row.isDeleted { return row }
    }
    return nil
  }

  /// When a field now was last set on a row that may still have it under its name before: its own time, else its name
  /// before's, else the row's newest.
  static func time(of field: String, in row: LiveSyncState.Base, collection: String) -> Double {
    if let time = row.times[field] { return time }
    if let old = earlierField(field, in: collection), let time = row.times[old] { return time }
    return row.newest
  }

  /// A field now's value on a row that may still have it under its name before.
  static func value(of field: String, in row: LiveSyncState.Base, collection: String) -> LiveValue? {
    row.fields[field] ?? earlierField(field, in: collection).flatMap { row.fields[$0] }
  }

  /// Changes this Mac made under the names before and hasn't sent (a Mac paused on format 0, updated since): under the
  /// names now, with the times they were made, so an edit made elsewhere since stays newer. A change of a favorite or a
  /// remap goes to its key now; the delete of its key before comes from the full diff, as for any key before.
  /// `keys`: favorites' and remaps' changes too (once this launch's first exchange is in, `LiveSyncService.movesReady`);
  /// fields of a record under its key now always.
  public static func movePending(_ state: inout LiveSyncState, keys: Bool = true) {
    for (k, pending) in state.pending {
      guard let key = LiveRecordKey(string: k) else { continue }
      let now = current(key), renamed = renamedFields(key.collection)
      if now != key {
        guard keys else { continue }
        var moved = state.pending[now.string] ?? LiveSyncState.Pending()
        if let delete = pending.delete, moved.fields.isEmpty, !moved.create, moved.delete == nil { moved.delete = delete }
        if pending.create { moved.create = true }
        for (field, change) in pending.fields {
          let name = renamed[field] ?? field
          if let had = moved.fields[name], had.time >= change.time { continue }
          moved.fields[name] = change
        }
        state.pending[now.string] = moved
        state.pending[k] = nil
      } else if pending.fields.keys.contains(where: { renamed[$0] != nil }) {
        var fields = pending.fields
        for (old, name) in renamed {
          guard let change = fields.removeValue(forKey: old) else { continue }
          if let had = fields[name], had.time >= change.time { continue }
          fields[name] = change
        }
        var updated = pending
        updated.fields = fields
        state.pending[k] = updated
      }
    }
  }

  /// Whether a plan names anything only as before format 1: a key, or a field without its name now beside it (a row a
  /// Mac on format 1 has moved keeps the old field, unread).
  public static func hasEarlierNames(_ plan: LiveApplyPlan) -> Bool {
    let renamed = LegacyNames.pinFields.merging(LegacyNames.settingFields) { a, _ in a }
    return plan.deletes.contains { current($0) != $0 }
      || plan.upserts.contains { key, fields in
        current(key) != key || renamed.contains { fields[$0.key] != nil && fields[$0.value] == nil }
      }
  }

  /// The plan with every key and field under its name now. `row`: the server's row for a key, as this Mac's state has
  /// it (the pull's rows are in by now), for the rule above and for times. When both keys of an item are live (between
  /// a move and its delete reaching here, or after a restore of a version from before), each field is the newer of the
  /// two rows'; within a row with both names of a field, the newer too.
  public static func current(_ plan: LiveApplyPlan, row: (LiveRecordKey) -> LiveSyncState.Base?) -> LiveApplyPlan {
    func live(_ key: LiveRecordKey) -> LiveSyncState.Base? { row(key).flatMap { $0.isDeleted ? nil : $0 } }
    var out = LiveApplyPlan()
    for key in plan.upserts.keys.sorted() {
      let now = current(key)
      guard out.upserts[now] == nil else { continue }
      let rows = ([now] + earlier(now)).compactMap { k in live(k).map { (k, $0) } }
      if rows.count > 1 {
        var merged: [String: (value: LiveValue, time: Double)] = [:]
        for (k, base) in rows {
          let renamed = renamedFields(k.collection)
          for (field, value) in base.fields {
            let name = renamed[field] ?? field, time = base.times[field] ?? base.newest
            if let had = merged[name], had.time > time || (had.time == time && k != now) { continue }
            merged[name] = (value, time)
          }
        }
        // Only the fields the pull brought: one this Mac has a change of waiting isn't among them, and stays as it is here.
        let given = Set(([now] + earlier(now)).flatMap { k in
          (plan.upserts[k]?.keys).map { $0.map { renamedFields(k.collection)[$0] ?? $0 } } ?? []
        })
        out.upserts[now] = merged.filter { given.contains($0.key) }.mapValues(\.value)
      } else if let fields = plan.upserts[now] ?? plan.upserts[key] {
        let given = plan.upserts[now] != nil ? now : key
        if given != now, live(now) != nil { continue }
        out.upserts[now] = current(fields, in: now.collection, times: row(given)?.times)
      }
    }
    for key in plan.deletes {
      let now = current(key)
      guard out.upserts[now] == nil else { continue }
      let others = ([now] + earlier(now)).filter { $0 != key }
      if others.contains(where: { live($0) != nil }) { continue }
      out.deletes.insert(now)
    }
    return out
  }
}
