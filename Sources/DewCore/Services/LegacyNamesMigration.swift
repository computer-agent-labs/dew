import Foundation

extension LegacyNames {
  /// At launch, before anything reads them (`main.swift`, right after the profile lock): what an earlier build kept under
  /// its old names takes the names now. A few file checks; once done, there's nothing left to do.
  /// - The session token's file in the data root is renamed.
  /// - The engine's old logs are deleted (only logs), in the engine's root with and without account data.
  /// - Each profile's camera and microphone "allow once" sites are renamed, before the engine reads them.
  /// - The Mac's sign-in settings move to their keys now; a value already under a new key stays.
  /// A file whose new name is taken already stays as it is.
  @MainActor
  public static func migrate(dataRoot: URL, machineDefaults: UserDefaults) {
    rename(dataRoot.appendingPathComponent(tokenFile), to: AccountDataFolders.tokenFileName)
    let folders = AccountDataFolders(root: dataRoot)
    // The engine's root: `<root>/Chromium` without account data (`EngineWiring.engineRoot`), `Accounts/Chromium` with it.
    for engineRoot in [dataRoot.appendingPathComponent("Chromium", isDirectory: true), folders.websiteDataDirectory] {
      guard FileManager.default.fileExists(atPath: engineRoot.path) else { continue }
      for log in engineLogs {
        let url = engineRoot.appendingPathComponent(log)
        if FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: url) }
      }
      // The engine's own root keeps a profile's sites without account data; each account's profile keeps its own
      // (`Accounts/Chromium/<folder>/`, `DewEngineCore accountFilesPath`).
      rename(engineRoot.appendingPathComponent(mediaOriginsFile), to: AccountDataFolders.mediaOriginsFileName)
    }
    let profiles = (try? FileManager.default.contentsOfDirectory(at: folders.websiteDataDirectory, includingPropertiesForKeys: nil)) ?? []
    for profile in profiles {
      rename(profile.appendingPathComponent(mediaOriginsFile), to: AccountDataFolders.mediaOriginsFileName)
    }
    let keys = [DewAccount.profileDefaultsKey, DewAccount.newAccountsDefaultsKey]
    for key in keys {
      let old = accountDefaultsPrefix + key.dropFirst(DewAccount.defaultsPrefix.count)
      guard let value = machineDefaults.object(forKey: old) else { continue }
      if machineDefaults.object(forKey: key) == nil { machineDefaults.set(value, forKey: key) }
      machineDefaults.removeObject(forKey: old)
    }
  }

  /// `old` takes `name` in its folder, unless it isn't there or `name` is taken.
  private static func rename(_ old: URL, to name: String) {
    let new = old.deletingLastPathComponent().appendingPathComponent(name)
    guard FileManager.default.fileExists(atPath: old.path), !FileManager.default.fileExists(atPath: new.path) else { return }
    try? FileManager.default.moveItem(at: old, to: new)
  }
}
