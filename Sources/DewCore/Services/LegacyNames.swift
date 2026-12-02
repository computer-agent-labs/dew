import Foundation

/// Names Dew's earlier builds kept on people's Macs, and its tools used: the one place they are
/// spelled (a rename leaves this file alone). Everything else uses the names now and asks here when it has to know an
/// old one: a launch renames what it finds (`LegacyNames.migrate`), and readers take an old value as its new one.
/// Foundation only: the iOS app builds it too.
public enum LegacyNames {
  // MARK: Files in the data folder

  /// The session token's file in the data root (`FileDewTokenStore`; `AccountDataFolders.tokenFileName` now).
  public static let tokenFile = "older-account.token"
  /// The engine's log and the one it rotated out, in the engine's root (`dew-engine.log` now). A launch deletes them.
  public static let engineLogs = ["older-engine.log", "older-engine.previous.log"]
  /// The sites a profile let use the camera or microphone once (`AccountDataFolders.mediaOriginsFileName` now).
  public static let mediaOriginsFile = "older-media-origins.plist"

  // MARK: Settings

  /// The prefix of the Mac's sign-in settings (`DewAccount.defaultsPrefix` now).
  public static let accountDefaultsPrefix = "olderAccount."

  // MARK: Ids in stored data

  /// Command ids a saved or synced remap, button or step may still name, with their id now (`CommandID.aliases`).
  public static let commandIDs = ["viewOlderPasswords": "viewDewPasswords"]
  /// The Keychain service of the T3 Code grant (`KeychainT3GrantStore.service` now). A launch deletes its item.
  public static let t3GrantService = "com.dewbrowser.macos.t3code-mcp"
  /// The incognito hat's older name, as earlier workspaces store their icon (`Workspace.isIncognitoIcon`).
  public static let incognitoIcon = "older.incognito"
  /// Extensions' built-in choice (password manager, ad blocker) as earlier builds saved it (`ExtensionSettings`).
  public static let builtInExtensionChoice = "earlierBuiltIn"
  /// The key an earlier build added to the native messaging hosts' manifests it copied (`NativeMessagingHosts`).
  public static let nativeHostImportedFromKey = "earlier_imported_from"

  // MARK: The mock server and the iOS app's launch options, accepted until a later cutover

  /// The mock server's old API mount (`DewBackendConfig.mockAPIPath` now). The mock no longer serves it; the app still
  /// reads a server there as the mock.
  public static let mockAPIPath = "/older-api"
  /// The iOS app's server option (`--dew-api=` now).
  public static let iosAPIOption = "older-api"
  /// The iOS app's launch key for the server (its key now), as a home-screen launch may still have it saved.
  public static let iosAPIKey = "OlderServerAPI"
  /// The prefix of the iOS app's environment variables (`DEW_` now).
  public static let iosEnvironmentPrefix = "OLDER_"

  // MARK: Dew Agent's stored names (its names now, not earlier ones), spelled once here for every reader

  /// Dew Agent's name as people, models and saved chats write it (one spelling for every reader): search finds Dew
  /// Agent's commands and Help by it, lower cased.
  public static let agentName = "Dew Agent"
  /// Its id where other Macs and the server read it: the synced AI settings record, a drawn symbol's maker, a thread's
  /// kind, a button's token, the sparkle symbol, a review's kind.
  public static let agentID = "dewAgent"
  /// Set Up with Dew's command id, as synced shortcuts and buttons name it (`CommandID.setUpWithDew`).
  public static let setUpCommandID = "setUpWithDew"
  /// Commands' older ids and titles, lowercased, with their title now (`DewAgentChat.commandWords`, `dew command`).
  public static let agentCommandTitles: [String: String] = [:]
}
