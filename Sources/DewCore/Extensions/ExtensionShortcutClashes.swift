import Foundation

/// One of an extension's commands with a key, as Chrome has it (a profile's `extensions.commands`): a named command
/// (`chrome.commands.onCommand`) or "Activate the extension" (`ExtensionActionShortcut`), In Chromium or Global.
public struct ExtensionKeyBinding: Hashable, Sendable {
  public var extensionID: String
  public var commandName: String
  public var shortcut: Shortcut
  /// dew://extensions/shortcuts' Global: macOS gives the key to the extension from any app, before Dew sees it.
  public var isGlobal: Bool
  /// The profile whose key it is (`ExtensionsController.keyBindingProfiles`): the account's, or a separate-cookies
  /// workspace's. Each profile has its own keys.
  public var profile: String

  public init(extensionID: String, commandName: String, shortcut: Shortcut, isGlobal: Bool = false, profile: String = "") {
    self.extensionID = extensionID
    self.commandName = commandName
    self.shortcut = shortcut
    self.isGlobal = isGlobal
    self.profile = profile
  }

  /// This Mac's (`mac:`) bindings with a key Dew can match (`ExtensionActionShortcut.shortcut(chromeAccelerator:)`), each
  /// once.
  public static func keyBindings(from entries: [ExtensionActionShortcut.BindingEntry]) -> [ExtensionKeyBinding] {
    var seen = Set<ExtensionKeyBinding>()
    return entries.compactMap { entry -> ExtensionKeyBinding? in
      guard entry.key.hasPrefix("mac:"),
            let shortcut = ExtensionActionShortcut.shortcut(chromeAccelerator: String(entry.key.dropFirst("mac:".count))) else { return nil }
      let binding = ExtensionKeyBinding(extensionID: entry.extensionID, commandName: entry.commandName, shortcut: shortcut,
                                        isGlobal: entry.isGlobal, profile: entry.profile)
      return seen.insert(binding).inserted ? binding : nil
    }
  }
}

/// An extension's In Chromium key that is also one of Dew's shortcuts, which Dew takes before the page has it: Dew's
/// shortcut runs and the extension's command doesn't (it still does while the person types in a page, where Dew's
/// shortcuts wait for the page: Chromium gives the key to the extension before the page). Settings › Shortcuts names it
/// on Dew's row, and the person is told once (`ExtensionShortcutClashes.toAnnounce`).
public struct ExtensionShortcutClash: Hashable, Sendable {
  public var extensionID: String
  public var extensionName: String
  public var commandName: String
  /// As dew://extensions/shortcuts names it: the manifest's description, "Activate the extension" for the action's.
  public var commandTitle: String
  /// The key, as Dew matches it.
  public var shortcut: Shortcut
  public var dewCommand: CommandID
  /// Dew's key as Settings › Shortcuts has it (`ShortcutStore.shortcuts(for:)`), before the keyboard layout.
  public var dewShortcut: Shortcut
  /// Dew's key is one of Chrome's reserved ones (`Shortcut.reserved`): Dew runs it even while the person types in a
  /// page, so the extension's command never runs. Otherwise it still does there (the two "share" the keys).
  public var dewAlwaysTakes: Bool
  /// The profiles that have it (`ExtensionKeyBinding.profile`): one clash in Settings, told once.
  public var profiles: Set<String>

  public init(extensionID: String, extensionName: String, commandName: String, commandTitle: String, shortcut: Shortcut,
              dewCommand: CommandID, dewShortcut: Shortcut, dewAlwaysTakes: Bool = false, profiles: Set<String> = []) {
    self.extensionID = extensionID
    self.extensionName = extensionName
    self.commandName = commandName
    self.commandTitle = commandTitle
    self.shortcut = shortcut
    self.dewCommand = dewCommand
    self.dewShortcut = dewShortcut
    self.dewAlwaysTakes = dewAlwaysTakes
    self.profiles = profiles
  }

  /// "Page Tools: Toggle", as the other side of a clash in Settings › Shortcuts.
  public var name: String { "\(extensionName): \(commandTitle)" }

  /// The clash, whichever profile has it: the extension, its command, the key and Dew's command. Remembered once the
  /// person was told, for each profile that has it (`ExtensionShortcutClashes.toAnnounce`).
  public var announcementKey: String {
    "\(extensionID)|\(commandName)|\(shortcut.modifiers.rawValue)|\(shortcut.key.character)|\(dewCommand.rawValue)"
  }
}

public enum ExtensionShortcutClashes {
  /// What dew://extensions/shortcuts calls an extension's action command.
  public static let actionCommandTitle = "Activate the extension"

  /// The extensions' In Chromium keys Dew takes first, each once with the profiles that have it. `extensions`: the
  /// installed extensions on somewhere, by id, with their names; `titles`: an extension's command names
  /// (`ExtensionsController.commandTitles`); `dewTakes`: the Dew command a key runs before the page, with Dew's key
  /// (`CommandEnvironment.commandTakingKeyOverPage`). Global keys never clash: macOS gives them to the extension first.
  public static func find(bindings: [ExtensionKeyBinding], extensions: [String: String], titles: (String) -> [String: String],
                          dewTakes: (Shortcut) -> (id: CommandID, shortcut: Shortcut, always: Bool)?) -> [ExtensionShortcutClash] {
    var titlesByExtension: [String: [String: String]] = [:]
    var index: [String: Int] = [:]
    var clashes: [ExtensionShortcutClash] = []
    for binding in bindings where !binding.isGlobal {
      guard let name = extensions[binding.extensionID], let dew = dewTakes(binding.shortcut) else { continue }
      let commandTitle: String
      if ExtensionActionShortcut.actionCommandNames.contains(binding.commandName) {
        commandTitle = actionCommandTitle
      } else {
        if titlesByExtension[binding.extensionID] == nil { titlesByExtension[binding.extensionID] = titles(binding.extensionID) }
        commandTitle = titlesByExtension[binding.extensionID]?[binding.commandName] ?? binding.commandName
      }
      let clash = ExtensionShortcutClash(extensionID: binding.extensionID, extensionName: name, commandName: binding.commandName,
                                         commandTitle: commandTitle, shortcut: binding.shortcut, dewCommand: dew.id,
                                         dewShortcut: dew.shortcut, dewAlwaysTakes: dew.always, profiles: [binding.profile])
      if let at = index[clash.announcementKey] {
        clashes[at].profiles.insert(binding.profile)
      } else {
        index[clash.announcementKey] = clashes.count
        clashes.append(clash)
      }
    }
    return clashes.sorted { ($0.extensionName, $0.commandTitle) < ($1.extensionName, $1.commandTitle) }
  }

  /// The clashes to tell the person about (`announce`: the ones no profile was told of), and what's remembered as told
  /// after (`announced`: "profile#clash", one for each profile that has it). A told clash is forgotten in a profile once
  /// it's gone from there (the person changed either key, made it Global): only when that profile's keys were read
  /// (`loadedProfiles`), as a separate-cookies workspace's are once it's open, so a clash there isn't told again with
  /// each launch. Gone with the extension (Chrome's list is current, `installed`, and doesn't have it), it's forgotten
  /// in every profile. One that comes back is told again.
  public static func toAnnounce(_ clashes: [ExtensionShortcutClash], announced: [String], loadedProfiles: Set<String>,
                                installed: Set<String>?) -> (announce: [ExtensionShortcutClash], announced: [String]) {
    func split(_ entry: String) -> (profile: String, clash: Substring) {
      guard let mark = entry.firstIndex(of: "#") else { return ("", entry[...]) }
      return (String(entry[..<mark]), entry[entry.index(after: mark)...])
    }
    let now = clashes.flatMap { clash in clash.profiles.sorted().map { "\($0)#\(clash.announcementKey)" } }
    let nowSet = Set(now)
    let told = Set(announced.map { String(split($0).clash) })
    let kept = announced.filter { entry in
      guard !nowSet.contains(entry) else { return true }
      let (profile, clash) = split(entry)
      if let installed, !installed.contains(String(clash.prefix { $0 != "|" })) { return false }
      return !loadedProfiles.contains(profile)
    }
    let keptSet = Set(kept)
    let announce = clashes.filter { !told.contains($0.announcementKey) }
    return (announce, kept + now.filter { !keptSet.contains($0) })
  }
}

public extension CommandEnvironment {
  /// The Dew command `key` runs before a page in the main window has it, with Dew's key as Settings › Shortcuts shows it:
  /// one of Chrome's reserved keys (`KeyEventPipeline`, step 13, whatever "When shortcuts clash" says) or Dew's own
  /// shortcut (step 14) where Dew has the keys over a page (the shortcut style and the person's keys, under the current
  /// "When shortcuts clash" and Focus mode); the key is `reserved` when it's one of the reserved keys. `always`: Dew
  /// takes it while the person types in a page too, where Dew's own shortcuts are off: a reserved key, or a key with ⌃
  /// while ⌃ is the override key (held, it gives Dew the keys, and the rest of the key is what's matched). Nil when the
  /// page has the key first, and Chromium's extension keys before it: no Dew shortcut, a shortcut that's off, or one
  /// that waits for the page (layer-behind, or "Always the website").
  /// What's in front now (a modal, Settings itself, the peeking sidebar) doesn't count.
  func commandTakingKeyOverPage(_ key: Shortcut) -> (id: CommandID, shortcut: Shortcut, always: Bool)? {
    let overrideFlag = self.overrideFlag
    // fn as the override key never comes with an extension's key (Chrome has none with fn).
    let held = overrideFlag == .control && key.modifiers.contains(.control)
    let rest = held ? Shortcut(key.key, key.modifiers.subtracting(.control)) : key
    let mode = ShortcutModePreference.mode(ShortcutModeInputs(
      preference: settings.settings.shortcutPreference, overrideMode: held, focusMode: context.chrome.focusMode,
      ignoreTextField: false, includePanelOverride: false, mappingState: .app, firstResponderIsWebContent: true,
      webContentEditableFocused: false, chromePeeking: false))
    func hits(_ bound: Shortcut, _ pressed: Shortcut) -> Bool {
      bound.key == pressed.key && bound.matchingModifiers(overrideFlag: overrideFlag) == pressed.matchingModifiers(overrideFlag: overrideFlag)
    }
    // Dew's own single keys (⇧ or none: what's left of ⌃ and a letter) only while they're on.
    let ownKeys = !rest.modifiers.subtracting(.shift).isEmpty || settings.settings.enableSingleKeyShortcuts
    var matches: [(id: CommandID, shortcut: Shortcut)] = []
    for entry in shortcuts.mapping(for: .app).entries {
      // As the pipeline matches them: a reserved key with or without the override key, Dew's own without it.
      for bound in entry.shortcuts where !shortcuts.isDisabled(bound)
        && (bound.reserved ? hits(bound, rest) || hits(bound, key) : ownKeys && hits(bound, rest)) {
        matches.append((entry.id, bound))
      }
    }
    // A reserved key runs before the page first (step 13), then Dew's own in dispatch order (step 14): a layer-behind one
    // waits for the page, and while the website has the keys only a global command runs.
    let taken = matches.first { $0.shortcut.reserved } ?? matches.first { match in
      !(isLayerBehind(match.id) || match.shortcut.layerBehind)
    }
    guard let taken, taken.shortcut.reserved || mode == .preferDew || isGlobal(taken.id) else { return nil }
    var stored = shortcuts.shortcuts(for: taken.id).first { shortcuts.onLayout($0) == taken.shortcut } ?? taken.shortcut
    stored.reserved = taken.shortcut.reserved
    return (taken.id, stored, taken.shortcut.reserved || held)
  }
}
