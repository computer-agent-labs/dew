import Foundation

/// One change an outside agent asks for while Full access is off, as the person's card shows it: a setting, a command's
/// shortcut or a button.
public struct AgentChangeProposal: Equatable, Sendable {
  /// Where it is: "Appearance › Theme", "Shortcuts › New page", "Buttons".
  public let place: String
  /// What it is now; nil where `new` says the whole change ("Add Lock page to the top bar").
  public let old: String?
  public let new: String
  /// What the agent wants, after its name: "change a setting".
  public let title: String

  public init(place: String, old: String?, new: String, title: String) {
    self.place = place; self.old = old; self.new = new; self.title = title
  }
}

/// A setting an outside agent asked to change while Full access is off (`dew settings set`), as the person's card shows
/// it: checked before the card, and what's set once they press Change. One setting, or one item of a list.
public struct AgentSettingChange: Equatable, Sendable {
  public let change: HelpSettingChange
  public init(change: HelpSettingChange) { self.change = change }

  /// Where it is, the card's bold line: "Appearance › Theme", "Site Search › gh", "example.com › Zoom".
  public var place: String { change.item == nil ? "\(change.section) › \(change.title)" : change.shownName }
  /// What it is now, cut where it's long and without anything invisible: it's the person's own, so an odd one is no
  /// reason not to ask.
  public var oldWord: String {
    let word = String(shown(change.from).replacingOccurrences(of: "\n", with: " ").unicodeScalars.filter(Self.isSeen))
    return word.count > Self.longestOld ? word.prefix(Self.longestOld - 1).trimmingCharacters(in: .whitespaces) + "…" : word
  }
  /// What it would be, always whole: a value too long or odd to read on the card never gets one (`DewSettings.agentChange`).
  public var newWord: String { shown(change.to) }
  /// It's that already: nothing to ask.
  public var isAlreadySo: Bool { change.from == change.to }

  public var proposal: AgentChangeProposal {
    AgentChangeProposal(place: place, old: oldWord, new: newWord, title: "change a setting")
  }

  static let longestOld = 120
  static let longestNew = 300
  static let longestItem = 100

  /// A value as Settings says it; an address a search goes to in full, since its site's name alone could hide where.
  private func shown(_ value: String) -> String {
    if isAddress(value) { return value }
    if change.item != nil { return change.itemWord(value) }
    if change.isPersonsText { return value.isEmpty ? HelpSettingChange.shownText(value, key: change.key) : "“\(value)”" }
    return HelpSettingChange.word(value, key: change.key)
  }

  func isAddress(_ value: String) -> Bool {
    switch change.key {
    case "site-search": return !value.isEmpty
    case "search-engine": if case .custom = SearchEngine(rawValue: value) { return true } else { return false }
    default: return false
    }
  }

  /// Whether the card can show the new value and the item whole and as they are: short enough, on one line, nothing
  /// invisible in them, and an address in plain letters (another alphabet's can look like a site it isn't).
  var canBeRead: Bool {
    let item = change.item ?? ""
    guard newWord.count <= Self.longestNew, item.count <= Self.longestItem else { return false }
    if isAddress(change.to), !change.to.allSatisfy(\.isASCII) { return false }
    return (newWord + item).unicodeScalars.allSatisfy(Self.isSeen)
  }

  /// Not invisible, a line's end or a turn of the text's direction.
  private static func isSeen(_ scalar: Unicode.Scalar) -> Bool {
    if insideWords.contains(scalar) { return true }
    switch scalar.properties.generalCategory {
    case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate: return false
    default: return !scalar.properties.isDefaultIgnorableCodePoint
    }
  }
  /// Invisible but part of what's read: the joiners inside emoji and some scripts' words, and an emoji's own style.
  private static let insideWords: Set<Unicode.Scalar> = ["\u{200C}", "\u{200D}", "\u{FE0F}"]
}

extension DewSettings {
  /// What an outside agent's `dew settings set` would change, checked as setting it checks, without setting anything; or
  /// why not, in `set`'s own words. The two switches no `dew` changes, those only the person sees (`cardOnly`) and one
  /// that isn't here are refused here too. Done again once the person answers: anything that changed since makes another
  /// change than the one they saw.
  public static func agentChange(_ key: String, item: String?, to value: String, env: CommandEnvironment) throws -> AgentSettingChange {
    guard let setting = setting(key) else { throw DewSettingError.unknownKey(key) }
    func unavailable(_ reason: String) -> DewSettingError { .unavailable(key: setting.key, reason: reason) }
    if let why = setting.cardOnly ?? OutsideAgentAccess.settingRefusal(setting.key) { throw unavailable(why) }
    if let why = unavailableReason(setting.key, env: env) { throw unavailable(why) }
    let change: HelpSettingChange
    if let list = setting.list {
      let kept = try list.check(item ?? "", value.trimmingCharacters(in: .whitespacesAndNewlines))
      let name = kept.name
      var to = kept.value
      if !to.isEmpty, let resolve = list.resolve { to = try resolve(env, to) }
      change = HelpSettingChange(key: setting.key, section: setting.section, title: setting.title, item: name,
                                 from: try self.item(setting.key, name, env: env), to: to,
                                 builtInOff: env.settings.settings.siteSearchOff.contains(name),
                                 defaultWord: siteSetting(setting.key).flatMap { siteDefaultWord($0.field, env: env) })
    } else {
      var to = try check(setting.key, value).1
      if let resolve = setting.resolve { to = try resolve(env, to) }
      to = try agentValue(setting.key, to, env: env)
      change = HelpSettingChange(key: setting.key, section: setting.section, title: setting.title, from: HelpCatalog.current(setting, env), to: to)
    }
    let asked = AgentSettingChange(change: change)
    guard asked.canBeRead else { throw unavailable(unreadableReason) }
    return asked
  }

  /// A checked value as setting it keeps it, or why it wouldn't: what only `DewSetting.set` checks for `dew`.
  private static func agentValue(_ key: String, _ value: String, env: CommandEnvironment) throws -> String {
    switch key {
    case "search-engine": return try searchEngine(from: value).rawValue
    case "translation-language":
      guard let language = TranslationLanguage.all.first(where: { $0.name.caseInsensitiveCompare(value) == .orderedSame }) else {
        throw DewSettingError.invalidValue(key: key, value: value, expected: "a language name, like French or English (US)")
      }
      return language.name
    case "ask-before-keep-loaded" where value != "true":
      throw DewSettingError.unavailable(key: key, reason: askBeforeKeepLoadedRefusal)
    case "downloads-folder" where value != "ask":
      var isDirectory: ObjCBool = false
      guard let folder = helpCardValue(key, value), FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw DewSettingError.invalidValue(key: key, value: value, expected: "a folder that exists and isn't one macOS runs files from, or \"ask\"")
      }
      return folder
    case "favorite-rows":
      if let to = Int(value), let why = favoriteRowsStepRefusal(now: env.context.favoriteRows, to: to) {
        throw DewSettingError.unavailable(key: key, reason: why)
      }
      return value
    default: return value
    }
  }

  nonisolated static let unreadableReason = "Dew's question couldn't show that value whole: ask the person to set it, in Settings."
}
