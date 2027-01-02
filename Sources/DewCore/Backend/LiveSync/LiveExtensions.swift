import Foundation

/// The account's extensions and its default password manager / ad blocker as live sync's records:
/// - `webext/<Web Store id>`: an extension the account has installed (`SyncedExtension`, kept in
///   `ExtensionSettings.account`): `name`, a field per profile with its state there (`profileField`: "on", "off" or
///   "pinned"; extensions are per profile), and for builds from before profiles `on` ("everywhere",
///   "off", or "profiles" while it's on in some profiles only) and `pinned` (pinned in every profile). The record is there
///   while the account has it: an uninstall deletes it (a tombstone the server prunes after 90 days; a Mac that was away
///   longer downloads everything again and uninstalls what the server no longer has).
/// - `extdefaults/all`: `passwordManager`, `adBlocker` ("dew", "off" or an extension id).
///
/// Collections of their own, not records of `settings`: a build from before this compares `settings` as a whole and would
/// delete a record there it doesn't make; a collection it doesn't know it leaves alone. Unpacked extensions and known ad
/// blockers (the blocker choice decides those) never go.
///
/// Builds from before profiles: a record they made (no profile fields: `on`, `pinned` and a
/// field per workspace, `workspaceField`) is taken as profiles' states as this Mac's migration maps its own
/// (`SyncedExtension.profileStates`). Once a record has profile fields they decide, and an older build's `on` or `pinned`
/// over them is declined here (held, so it isn't sent back over theirs either). It keeps its own placement of an
/// extension that's on in some profiles only (`on` "profiles", a value it doesn't know).
///
/// The first sync (`LiveSyncState.webextJoined`): a Mac joining the account adds its extensions to the account's, over an
/// uninstall elsewhere too (`LiveSyncApplier.extensionsUnion`); a Mac already syncing that updates to this build sends
/// its own dated older than the account's (`firstTime(now:)`), so the account's rows (and their tombstones) win.
@MainActor
public extension LiveSyncRecords {
  nonisolated static let webext = "webext"
  nonisolated static let extDefaults = "extdefaults"
  /// The one `extDefaults` record's id.
  nonisolated static let extDefaultsID = "all"
  nonisolated static let extDefaultsKey = LiveRecordKey(extDefaults, extDefaultsID)
  /// The change log's setting key for the extensions (`ModelChangeLog.touchSetting`).
  nonisolated static let extensionsSetting = "live.extensions"
  nonisolated static let extensionCollections: Set<String> = [webext, extDefaults]

  /// Whether a record of these collections made here is a first sync's: until this Mac's extensions met the account's
  /// (`LiveSyncState.webextJoined`). Then it goes up dated `firstTime(now:)`, older than anything the server has.
  nonisolated static func isExtensionsFirstSync(_ key: LiveRecordKey, _ state: LiveSyncState) -> Bool {
    extensionCollections.contains(key.collection) && !state.webextJoined
  }

  /// A profile's field in a `webext` record: "p" and its id's 32 hex digits (the server takes letters and digits).
  nonisolated static func profileField(_ profile: String) -> String? {
    guard let uuid = UUID(uuidString: profile) else { return nil }
    return "p" + uuid.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  }

  /// The profile (`UUID.uuidString`) a `webext` record's field is for; nil: not a profile's field.
  nonisolated static func profileID(field: String) -> String? { uuid(field: field, prefix: "p") }

  /// A workspace's field in a record of a build from before profiles: "w" and its id's 32 hex digits.
  nonisolated static func workspaceField(_ workspace: String) -> String? {
    guard let uuid = UUID(uuidString: workspace) else { return nil }
    return "w" + uuid.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  }

  /// The workspace (`UUID.uuidString`) a `webext` record's field is for; nil: not a workspace's field.
  nonisolated static func workspaceID(field: String) -> String? { uuid(field: field, prefix: "w") }

  private nonisolated static func uuid(field: String, prefix: Character) -> String? {
    guard field.count == 33, field.first == prefix else { return nil }
    let hex = String(field.dropFirst())
    guard hex.allSatisfy(\.isHexDigit) else { return nil }
    let dashed = "\(hex.prefix(8))-\(hex.dropFirst(8).prefix(4))-\(hex.dropFirst(12).prefix(4))-\(hex.dropFirst(16).prefix(4))-\(hex.dropFirst(20))"
    return UUID(uuidString: dashed)?.uuidString
  }

  /// The extensions' records as this Mac has them now (none without the model).
  static func extensionRecords(_ sources: LiveSyncSources) -> [LiveRecordKey: LiveFields] {
    guard let model = sources.extensions else { return [:] }
    var out: [LiveRecordKey: LiveFields] = [:]
    for (id, synced) in model.syncedExtensions { out[LiveRecordKey(webext, id)] = webextRecord(synced) }
    out[extDefaultsKey] = extDefaultsRecord(model)
    return out
  }

  static func extensionRecord(for key: LiveRecordKey, in sources: LiveSyncSources) -> LiveFields? {
    guard let model = sources.extensions else { return nil }
    switch key.collection {
    case webext: return model.syncedExtensions[key.id].map { webextRecord($0) }
    case extDefaults: return key.id == extDefaultsID ? extDefaultsRecord(model) : nil
    default: return nil
    }
  }

  /// The most profile fields a record carries: the server takes 40 fields a change, and `name`, `on` and `pinned` go
  /// with a new record. Past it, the first by id go (the same ones every time, so it never sends back and forth).
  nonisolated static let maxProfileFields = 37

  /// `synced` as `SyncedExtension.summarized` gives it (its `on` and `pinned` from its profiles).
  nonisolated static func webextRecord(_ synced: SyncedExtension) -> LiveFields {
    var record: LiveFields = ["name": .string(synced.name), "on": .string(synced.on.rawValue), "pinned": .bool(synced.on == .everywhere && synced.pinned)]
    for (profile, state) in synced.profiles.sorted(by: { $0.key < $1.key }).prefix(maxProfileFields) {
      if let field = profileField(profile) { record[field] = .string(state.rawValue) }
    }
    return record
  }

  /// The defaults' record: a field this Mac keeps its own (an unpacked default) is left out, so it's never sent.
  static func extDefaultsRecord(_ model: ExtensionsModel) -> LiveFields {
    var record: LiveFields = [:]
    if let v = model.syncedDefault(.passwordManager) { record["passwordManager"] = .string(v) }
    if let v = model.syncedDefault(.adBlocker) { record["adBlocker"] = .string(v) }
    return record
  }

  /// A `webext` row (the server's, as live sync applies it: the whole record but for fields this Mac changed since) over
  /// this Mac's copy: nil when it doesn't make one (no copy and no `on` or profile this build reads). `perProfile`: the
  /// row has profile fields, and they decide; without any it's a build's from before profiles, mapped by `mapOlder` (an
  /// earlier placement as this Mac's profiles' states, `ExtensionsModel.profileStates(of:)`). A deleted profile's field
  /// is let go.
  static func syncedExtension(_ fields: LiveFields, over current: SyncedExtension?, id: String,
                               deletedProfiles: Set<String> = [],
                               mapOlder: (SyncedExtension) -> [String: ExtensionProfileState])
    -> (synced: SyncedExtension, perProfile: Bool)? {
    var synced = current ?? SyncedExtension(name: ExtensionDefaults.catalogNames[id] ?? id)
    // A deleted profile's state goes, the one this Mac had too: else it would go up again over the null.
    synced.profiles = synced.profiles.filter { !deletedProfiles.contains($0.key) }
    if let name = fields["name"]?.string, !name.isEmpty { synced.name = name }
    let profileFields = fields.compactMap { field, value in profileID(field: field).map { ($0, value) } }
    if !profileFields.isEmpty {
      for (profile, value) in profileFields where !deletedProfiles.contains(profile) {
        if let state = value.string.flatMap(ExtensionProfileState.init(rawValue:)) {
          synced.profiles[profile] = state
        } else if value == .null {
          synced.profiles[profile] = nil
        }
      }
      return (synced, true)
    }
    if let raw = fields["on"] {
      guard let on = raw.string.flatMap(SyncedExtension.On.init(rawValue:)), on != .profiles else { return current.map { ($0, false) } }
      synced.on = on
    } else if current == nil {
      return nil
    }
    if let pinned = fields["pinned"]?.bool { synced.pinned = pinned }
    for (field, value) in fields {
      guard let workspace = workspaceID(field: field) else { continue }
      switch value.string {
      case "pinned": synced.workspaces[workspace] = true
      case "on": synced.workspaces[workspace] = false
      default: synced.workspaces[workspace] = nil
      }
    }
    // Moving to everywhere or off leaves no workspace's place (as an older build's manager does).
    if synced.on != .workspaces { synced.workspaces = [:] }
    if synced.on != .everywhere { synced.pinned = false }
    synced.profiles = mapOlder(synced)
    return (synced, false)
  }

  /// A `webext` record as this Mac sends it: its own (`webextRecord`), against what it showed of the account's row
  /// (`shown`; nil: none). A workspace's field (an older build's) or a profile's it showed and doesn't have goes null: the
  /// profile was deleted, or the record is a profile one now.
  nonisolated static func outgoingWebext(_ mine: LiveFields, shown: LiveFields?) -> LiveFields {
    guard let shown else { return mine }
    var out = mine
    for (field, value) in shown where value != .null && mine[field] == nil {
      guard workspaceID(field: field) != nil || profileID(field: field) != nil else { continue }
      out[field] = .null
    }
    return out
  }
}

extension LiveSyncApplier {
  /// The extensions and defaults the plan brings (`LiveExtensions.swift`). Returns how many records changed, the fields
  /// declined (an older build's `on` or `pinned` over a record's profiles: held), and the records that failed.
  func applyExtensions(_ plan: LiveApplyPlan) -> (changed: Int, declined: [LiveRecordKey: Set<String>], failed: Set<LiveRecordKey>) {
    // Without the model (not attached yet), or before Chrome's list is in (the launch's first moments), they wait.
    guard let model = sources.extensions else {
      return (0, [:], Set(plan.upserts.keys).union(plan.deletes).filter { LiveSyncRecords.extensionCollections.contains($0.collection) })
    }
    // Before Chrome's list is in (the launch's first moments), what's installed here isn't known: nothing is placed,
    // uninstalled or picked from a guess. They wait (unapplied), and go once the list is in (`LiveSyncService.noteExtensions`).
    guard model.isInstalledListCurrent else {
      let keys = Set(plan.upserts.keys).union(plan.deletes).filter { LiveSyncRecords.extensionCollections.contains($0.collection) }
      return (0, [:], keys)
    }
    var changed = 0
    var declined: [LiveRecordKey: Set<String>] = [:]
    var failed = Set<LiveRecordKey>()
    let deletedProfiles = Set(library.deletedProfileIDs.map(\.uuidString))
    for key in plan.deletes.filter({ $0.collection == LiveSyncRecords.webext }).sorted() {
      // Kept over the account's uninstall (a join): its record goes up again.
      if model.takeSyncedRemoval(key.id, union: extensionsUnion) { library.changeLog.touchSetting(LiveSyncRecords.extensionsSetting) }
      changed += 1
    }
    for (key, fields) in plan.upserts.filter({ $0.key.collection == LiveSyncRecords.webext }).sorted(by: { $0.key < $1.key }) {
      guard ExtensionsModel.syncs(id: key.id) else { continue }
      guard let taken = LiveSyncRecords.syncedExtension(fields, over: model.settings.account[key.id], id: key.id,
                                                        deletedProfiles: deletedProfiles, mapOlder: model.profileStates(of:)) else {
        failed.insert(key)
        continue
      }
      model.takeSynced(key.id, taken.synced)
      // Its profiles decide: an `on` or `pinned` they don't give (an older build's) is held at this Mac's, not sent back.
      if taken.perProfile, let mine = model.syncedExtensions[key.id].map(LiveSyncRecords.webextRecord) {
        let other = Set(["on", "pinned"].filter { fields[$0] != nil && fields[$0] != mine[$0] })
        if !other.isEmpty { declined[key] = other }
      }
      changed += 1
    }
    // A delete of the defaults (no Mac makes one: it's always there; Reset account) is let go: this Mac's go up again.
    if plan.deletes.contains(LiveSyncRecords.extDefaultsKey) { library.changeLog.touchSetting(LiveSyncRecords.extensionsSetting) }
    if let f = plan.upserts[LiveSyncRecords.extDefaultsKey] {
      if let v = f["passwordManager"]?.string { model.takeSyncedDefault(v, kind: .passwordManager) }
      if let v = f["adBlocker"]?.string { model.takeSyncedDefault(v, kind: .adBlocker) }
      changed += 1
    }
    return (changed, declined, failed)
  }
}
