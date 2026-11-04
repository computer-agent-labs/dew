import AppKit
import DewCore

/// Which account's data this launch opens (`AccountData`), chosen before the engine starts: the engine's profile, the
/// database and every other account file live in that folder.
@MainActor
enum AccountDataWiring {
  /// Each account has its own data, except in automated runs (E2E, UI scenarios, perf: their throwaway profile is the
  /// test's data, and their sign-ins switch accounts within one launch). `--account-data` / `--account-data=off`
  /// override that for one launch.
  static func isOn(_ options: LaunchOptions) -> Bool {
    options.accountData ?? !AppDelegate.isAutomatedRun
  }

  /// Opens the folder for this launch: moves the data from before accounts had their own into a folder of its own (the
  /// first time), then picks the signed-in account's folder, or the one no account has. Sets
  /// `options.accountDirectory`. Nil when this launch doesn't divide the Mac's data. Throws when the folders can't be
  /// read or written: the app then opens no one's data.
  /// `websiteDataInUse`: an account switch's last account's folder (Chromium may still have its profiles loaded).
  static func open(options: inout LaunchOptions, websiteDataInUse: Set<String> = []) throws -> AccountData? {
    guard isOn(options) else { return nil }
    var folders = AccountDataFolders(root: options.resolvedUserDataDirectory)
    folders.websiteDataInUse = websiteDataInUse
    let machine = AppDelegate.profileDefaults(options)
    let machineSettings = UserDefaults.standard.persistentDomain(forName: AppDelegate.profileDefaultsDomain(options))
    var registry = try folders.prepare(machineSettings: machineSettings) { copied, settingsFile in
      guard let account = UserDefaults(suiteName: settingsFile.standardizedFileURL.path) else { return }
      MachineSettings.removeAccountKeys(copied, from: machine, keptIn: account)
    }
    let folder = try folders.folderForLaunch(storedSession(options: options, machine: machine), registry: &registry)
    let data = AccountData(folders: folders, folder: folder)
    options.accountDirectory = data.folder
    return data
  }

  /// The Mac's stored Dew session, as the launch sees it: its token's digest, and the account the Mac's cached profile
  /// names. A token that isn't Dew's (not `dew_…`) is no session: that launch opens the data no account has yet.
  static func storedSession(options: LaunchOptions, machine: UserDefaults) -> AccountDataFolders.StoredSession? {
    guard let token = AppDelegate.tokenStore(options: options).load(), token.hasPrefix(DewAccount.tokenPrefix) else { return nil }
    let profile = machine.data(forKey: DewAccount.profileDefaultsKey)
      .flatMap { try? JSONDecoder().decode(DewAccount.Profile.self, from: $0) }
    return .init(tokenDigest: AccountDataFolders.digest(token: token), cachedAccountID: profile?.userID, cachedEmail: profile?.email)
  }

  /// The account's own settings: a UserDefaults domain kept in its folder.
  static func accountDefaults(_ data: AccountData) -> UserDefaults {
    UserDefaults(suiteName: data.settingsSuiteName) ?? .standard
  }

  /// This launch's settings before `AppServices` exists (the engine's launch switches): the open account's, or the Mac's
  /// where its data isn't divided by account.
  static func settings(_ options: LaunchOptions) -> UserDefaults {
    guard let folder = options.accountDirectory else { return AppDelegate.profileDefaults(options) }
    let path = folder.appendingPathComponent(AccountDataFolders.settingsFileName).standardizedFileURL.path
    return UserDefaults(suiteName: path) ?? AppDelegate.profileDefaults(options)
  }


  /// The folders couldn't be read or written: nothing is opened (no one's data could be shown to the wrong account).
  static func failed(_ error: any Error) -> Never {
    let alert = NSAlert()
    alert.messageText = "Dew couldn't open your data"
    alert.informativeText = "Your workspaces and pages are kept on this Mac. Quit other copies of Dew, check there's free disk "
      + "space, then open Dew again.\n\n\(error.localizedDescription)"
    alert.runModal()
    exit(1)
  }
}
