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
  public static let commandIDs = ["viewOlderPasswords": "viewDewPasswords"].merging(pinAndFavoriteCommandIDs) { now, _ in now }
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
  // Values other Macs, the server or analytics read. Each has one name here and one in the code; enum raw values can
  // only be literals, so `LegacyNamesTests` checks those match.

  /// Dew Agent's id: the synced AI settings record's (`LiveSyncRecords.dewAgentID`), a thread's kind and title source
  /// (`AgentThread.Kind.dewAgent`, `AgentThread.TitleSource.dewAgent`), a button's token (`ButtonLayout.BuiltIn.dewAgent`),
  /// the sparkle symbol's name (`DewSymbol.dewAgent`), a drawn symbol's maker (`DrawnSymbol.agentMaker`), a review's
  /// kind (`DewAgentReviewEntry.dewAgent`) and analytics' actor (`AnalyticsActor.dewAgent`).
  public static let agentID = "dewAgent"
  /// The filled sparkle's name (`DewSymbol.dewAgentFilled`), as icons store it.
  public static let agentFilledSymbol = "dewAgent.filled"
  /// The AI switches' fields in the synced AI settings record, and their settings keys (`AIFeature.key`).
  public static let agentFeatureKeys = (chat: "dewAgentChat", voice: "dewAgentVoice", files: "dewAgentFiles",
                                        agents: "dewAgentHub", summaries: "dewAgentSummaries",
                                        rewrite: "dewAgentRewrite")
  /// Set Up with Dew's command id, as synced shortcuts and buttons name it (`CommandID.setUpWithDew`).
  public static let setUpCommandID = "setUpWithDew"
  /// Commands' older ids and titles, lowercased, with their title now (`DewAgentChat.commandWords`, `dew command`).
  public static let agentCommandTitles: [String: String] = [:]

  // MARK: Dew Agent's own things on this Mac (a launch moves any under an older name: `LegacyNames.migrate`)

  /// Its folder and files under an older name in the data root and in each account's folder, with their names now.
  public static let agentFiles: [String: String] = [:]
  /// Its settings under an older key in the Mac's defaults and each account's, with their keys now.
  public static let agentDefaults: [String: String] = [:]
  /// Auto mode's seals (`DewAgentAutoModeSeal`): each one's purpose, which is part of its digest, and its token's name
  /// (a Keychain item, or a key file in the data root for automated runs).
  public static let autoModeSeal = (purpose: "dewAgentAutoMode", token: "dew-agent-auto-mode")
  public static let signInsSeal = (purpose: "dewAgentAutoSignIns", token: "dew-agent-auto-sign-ins")
  public static let sitesSeal = (purpose: "dewAgentAutoSites", token: "dew-agent-auto-sites")

  /// Names its JSON files kept under an older name, keys and values alike, with their names now
  /// (`LegacyNames.renamed(json:_:)`). The password manager's settings (`passwords.json`).
  public static let agentPasswordsKeys: [String: String] = [:]
  /// Onboarding's state (`onboarding.json`).
  public static let agentOnboardingKeys: [String: String] = [:]
  /// The hints' ledger: a hint's id, the tour's steps, signals and anchors.
  public static let agentHintNames: [String: String] = [:]
  /// The flight journal's kinds of event for Dew Agent's errors (`JournalEvent.Kind.dewAgentError`).
  public static let agentJournalKinds: [String: String] = [:]

  /// The key of Dew Agent's thread in a notification (`AgentNotifications.dewAgentChatKey`).
  public static let agentNotificationKey = "dewAgentChat"
  /// Guide anchors under an older name, as a saved Help guide or an agent may name them (`UIAnchors.renamed`). Lazy
  /// Search's button went (2026-12-05): New Page, which opens it, stands for it.
  public static let agentAnchors = ["topbar.lazySearch": "sidebar.newPage"]

  /// Its column and table in the Mac's database (`AppDatabase`), and the iOS app's model column.
  public static let agentReportColumn = "dewAgentReport"
  public static let agentRunJournalTable = "dewAgentRunJournal"
  public static let iosAgentModelColumn = "dew_agent_model"
  // MARK: Favorites and pinned pages

  // Until sync format 1, pinned pages were "locked" and favorites "applets" in what Dew stored and synced.

  /// The command ids, with their id now (in `commandIDs`).
  public static let pinAndFavoriteCommandIDs: [String: String] = [
    "lockMainPage": "pinMainPage", "unlockMainPage": "unpinMainPage", "toggleLockPage": "togglePinPage",
    "lockSidePage": "pinSidePage", "unlockSidePage": "unpinSidePage", "editLockedUrl": "editPinnedUrl",
    "editSideLockedUrl": "editSidePinnedUrl", "goBackToMainLockedUrl": "goBackToMainPinnedUrl",
    "goBackToSideLockedUrl": "goBackToSidePinnedUrl", "pinPageAsApplet": "addPageToFavorites", "unpinApplet": "unfavorite",
    "addApplet": "addFavorite",
  ].merging((0..<20).map { ("goToApplet\($0)", "goToFavorite\($0)") }) { now, _ in now }
  /// The live sync collection of favorites (`LiveSyncRecords.favorite` now).
  public static let favoriteCollection = "applet"
  /// Fields of synced records: a page's, folder's or favorite's pin, and the account's settings (`LiveSyncNames`).
  public static let pinFields = ["locked": "pinned", "lockedUrl": "pinnedUrl"]
  public static let settingFields = ["orderedLockedTabList": "orderedPinnedTabList", "peekAppletLinks": "peekFavoriteLinks",
                                     "peekLockedPageLinks": "peekPinnedPageLinks"]
  /// The database's favorites table and the pin's columns, before `v35-favorite-and-pinned-names`.
  public static let favoriteTable = "applet"
  public static let pinColumns = ["locked": "pinned", "lockedURL": "pinnedURL"]
  /// Settings as `dew settings` named them (`DewSettings`), with their name now.
  public static let settingNames = ["locked-pages-first": "pinned-pages-first", "peek-applet-links": "peek-favorite-links",
                                    "peek-locked-page-links": "peek-pinned-page-links"]
}
