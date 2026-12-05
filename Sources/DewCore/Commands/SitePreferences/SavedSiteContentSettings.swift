import Foundation

/// Saved site rows' Location, Notifications and Auto-Play in every persistent Chromium profile.
///
/// Chromium decides those from its own store (camera and microphone are answered at request time from the row,
/// `TabRuntime.answerFromSiteRow`), and an edit in Settings writes only the shared profile and the page's. So a row that
/// came from another Mac or an import, and every "separate cookies" workspace profile, never reached it: Settings said
/// Never and the site still asked.
///
/// Each profile keeps what was last written to it (`written`, saved across launches). The first time a profile is used
/// in a run, a row's choice the record doesn't hold yet is written (Chromium reads back its default for a site with no
/// value of its own, so a check would skip a row that equals today's default, and the site would follow the default
/// when it changes); one the record holds is only checked and written where Chromium differs. What was written there
/// before but no row holds now (a row that went back to the default or away while the profile wasn't used) is cleared. After that, a row that
/// changes (an edit, another Mac, an import) goes to every profile used in this run (`refresh`).
///
/// An inherited value is never written. For a kind with prompts (Location, Notifications) "Ask me first" isn't either:
/// it's Chromium's default, and writing ASK would undo a prompt's answer given on this Mac since. Auto-Play has no
/// prompt, so all its choices are written. A choice that goes back to what isn't written is cleared only where Chromium
/// still holds it.
@MainActor
public final class SavedSiteContentSettings {
  public typealias Choices = [ContentSettingKind: ContentSettingValue]

  /// The kinds Chromium reads from its own store, and whether "Ask me first" is written for them (`writesAsk`: no
  /// prompt answer to undo).
  public struct Kind: Sendable {
    public let permission: SitePermissionKind
    public let writesAsk: Bool
  }

  public static let kinds: [Kind] = [Kind(permission: .location, writesAsk: false), Kind(permission: .notifications, writesAsk: false),
                                     Kind(permission: .autoPlay, writesAsk: true)]
  static let defaultsKey = "savedSiteContentSettings"

  private let engine: any BrowserEngine
  private let defaults: UserDefaults?
  private let rows: () -> [PagePreference]
  /// The profiles used in this run (their rows checked; they get every change).
  public private(set) var profiles: Set<ProfileKind> = []
  /// Per profile (`Self.key`), each host's choices as last written there.
  private var written: [String: [String: Choices]]

  /// `defaults` nil keeps what was written in memory only (tests).
  public init(engine: any BrowserEngine, defaults: UserDefaults?, rows: @escaping () -> [PagePreference]) {
    self.engine = engine
    self.defaults = defaults
    self.rows = rows
    written = defaults.map(Self.load) ?? [:]
  }

  /// A row's written choice per kind; a kind it leaves to Chromium's default is absent.
  public static func choices(of row: PagePreference) -> Choices {
    var out: Choices = [:]
    for kind in kinds {
      guard let value = SitePreferenceRules.permission(kind.permission, of: row)?.contentSettingValue, value != .default,
            value != .ask || kind.writesAsk else { continue }
      out[kind.permission.contentSetting] = value
    }
    return out
  }

  /// The writes that take Chromium from `before` to `after` for one origin.
  public static func writes(from before: Choices, to after: Choices) -> [ContentSettingWrite] {
    kinds.map(\.permission.contentSetting).compactMap { kind in
      if let value = after[kind] { return before[kind] == value ? nil : ContentSettingWrite(kind, value) }
      return before[kind].map { ContentSettingWrite(kind, .default, ifCurrently: $0) }
    }
  }

  /// A page is about to load in `profile`: the first time in this run, its rows are checked against Chromium (written
  /// only where it differs) and what no row holds any more is cleared. Private pages' profiles are left alone (they
  /// start from the settings changed on private pages, `TabRuntime`).
  public func profileWillLoad(_ profile: ProfileKind) {
    guard let key = Self.key(profile), !profiles.contains(profile) else { return }
    profiles.insert(profile)
    let current = Self.current(rows())
    let before = written[key] ?? [:]
    for host in Set(before.keys).union(current.keys) {
      let now = current[host] ?? [:], was = before[host] ?? [:]
      for origin in SitePreferenceRules.origins(host: host, pageURL: nil) {
        for (kind, value) in now {
          if was[kind] == value {
            engine.reconcileContentSetting(kind, origin: origin, value: value, profile: profile)
          } else {
            engine.setContentSetting(kind, origin: origin, value: value, profile: profile)
          }
        }
        for (kind, value) in was where now[kind] == nil {
          engine.clearContentSetting(kind, origin: origin, ifCurrently: value, profile: profile)
        }
      }
    }
    if written[key] != current {
      written[key] = current
      save()
    }
  }

  /// Rows may have changed (an edit, another Mac's, an import): what differs from the last write goes to every profile
  /// used in this run.
  public func refresh() {
    let current = Self.current(rows())
    var changed = false
    for profile in profiles {
      guard let key = Self.key(profile) else { continue }
      let before = written[key] ?? [:]
      guard before != current else { continue }
      for host in Set(before.keys).union(current.keys) {
        let writes = Self.writes(from: before[host] ?? [:], to: current[host] ?? [:])
        guard !writes.isEmpty else { continue }
        for origin in SitePreferenceRules.origins(host: host, pageURL: nil) {
          for write in writes { write.apply(to: engine, origin: origin, profile: profile) }
        }
      }
      written[key] = current
      changed = true
    }
    if changed { save() }
  }

  /// A deleted profile's record goes with its data.
  public func profileDeleted(_ profile: ProfileKind) {
    profiles.remove(profile)
    guard let key = Self.key(profile), written.removeValue(forKey: key) != nil else { return }
    save()
  }

  // MARK: Storage

  static func key(_ profile: ProfileKind) -> String? {
    switch profile {
    case .shared: return "shared"
    case .isolated(let id): return "isolated:\(id)"
    case .incognito: return nil
    }
  }

  private static func current(_ rows: [PagePreference]) -> [String: Choices] {
    var out: [String: Choices] = [:]
    for row in rows {
      guard let host = PagePreference.normalizedHost(row.host), !host.isEmpty else { continue }
      let choices = choices(of: row)
      if !choices.isEmpty { out[host] = choices }
    }
    return out
  }

  private static let names: [ContentSettingValue: String] = [.allow: "allow", .block: "block", .ask: "ask", .default: "default"]

  private func save() {
    guard let defaults else { return }
    let plist = written.mapValues { hosts in
      hosts.mapValues { choices in
        Dictionary(uniqueKeysWithValues: choices.compactMap { kind, value in Self.names[value].map { (kind.rawValue, $0) } })
      }
    }
    defaults.set(plist, forKey: Self.defaultsKey)
  }

  private static func load(_ defaults: UserDefaults) -> [String: [String: Choices]] {
    guard let plist = defaults.dictionary(forKey: defaultsKey) as? [String: [String: [String: String]]] else { return [:] }
    let values = Dictionary(uniqueKeysWithValues: names.map { ($1, $0) })
    return plist.mapValues { hosts in
      hosts.mapValues { choices in
        Dictionary(uniqueKeysWithValues: choices.compactMap { kind, value in
          ContentSettingKind(rawValue: kind).flatMap { k in values[value].map { (k, $0) } }
        })
      }
    }
  }
}
