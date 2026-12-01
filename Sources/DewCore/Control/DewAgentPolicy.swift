import Foundation

/// What a call through `dew mcp` can't make Dew do, where Dew's own commands and keys are concerned (the commands
/// themselves are held in `DewCommands+Catalogue.swift`). By rule where a name says it, so a command added
/// later can't slip through: everything under `settings.`, what deletes, clears, imports, resets or migrates, the
/// person's own commands (`tweak.`, `UserCommands`), and every Hindsight command (what Dew keeps of the person's reading
/// is theirs to forget, pause, show or export; reading it is the `memory` grant's, later).
public enum DewAgentPolicy {
  /// Ids that start with these (case aside) are the person's.
  public static let personOnlyPrefixes = ["settings.", "delete", "clear", "import", "reset", "migrate", UserCommands.prefix, "hindsight"]

  /// The rest by name: signing in and out, saved passwords and cards, settings without the prefix, sharing outside Dew,
  /// the microphone, the clipboard (pasting into a page, and Paste link as new page, which opens what's copied where
  /// `tabs` reads it), the debug state, turning tweaks on and off (only the person keeps a tweak, and only they turn them
  /// back on), Set Up with Dew and its Put Back (a setup sends their pages and most visited sites to
  /// Dew Agent, and putting one back can't itself be undone: theirs to choose), and the recovery code page (it shows the
  /// account's recovery code, kept from agents like the page itself).
  public static let personOnlyCommands: Set<CommandID> = [
    .logOut, .signIn, .openPasswordManager, .viewDewPasswords, .addNewCreditCard, .viewCardCredentials, .viewSavedAddresses,
    .changePasswordManager,
    .setDefaultBrowser, .changeAdBlocker, .autoHideTopbar, .editAutoSyncPreferences, .toggleNudges,
    .toggleRecordingForAssistant, .pasteAndMatchStyle, .pasteLinkAsNewPage, .importUnpackedExtension,
    .turnOffAllTweaks, .hideOnPage, .setUpWithDew, .putBackSetup, .recoveryCode,
  ]

  /// One of Dew's commands an agent can't run (`run`, `press`).
  public static func isPersonOnly(_ id: CommandID) -> Bool {
    let raw = id.rawValue.lowercased()
    return personOnlyCommands.contains(id) || personOnlyPrefixes.contains { raw.hasPrefix($0.lowercased()) }
  }

  /// A key an agent can't press in a page: ⌘V (with ⇧ or ⌥ too) pastes the person's clipboard, where `text` or `js` reads
  /// it.
  public static func isPaste(_ shortcut: Shortcut) -> Bool {
    shortcut.modifiers.contains(.command) && String(shortcut.key.character).lowercased() == "v"
  }

  /// What `dew ui` an agent may do: read its state (`ui`, `ui state`), and scroll. A list of what's allowed, so a new verb (or another name
  /// for one, `press` for `click`) isn't let through.
  public static let uiVerbs: Set<String> = ["state", "scroll"]
}
