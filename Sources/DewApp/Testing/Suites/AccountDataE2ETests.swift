import AppKit
import DewCore

/// Each account's data in a folder of its own (`AccountData`), in the running app
/// against the mock server. Automated runs don't divide their data by account, so these run only in a launch given
/// `--account-data`: `scripts/run-e2e.sh "account-data*" --extra "--account-data"`. The relaunches a switch asks for
/// are caught, not made.
final class AccountDataSuites: E2ESuiteProvider {
  @MainActor
  static func accountData(_ ctx: E2EContext) throws -> (AppState, AccountData) {
    let app = try ctx.unwrap(E2EDew.app, "app state")
    guard let data = app.accountData else { try ctx.skip("this launch doesn't divide its data by account (needs --account-data)") }
    return (app, data)
  }

  /// Signs in by the emailed code, as `E2EDew.signIn` does, without its checks (a sign-in for another account doesn't
  /// sign in here).
  @MainActor
  static func signIn(_ ctx: E2EContext, _ email: String) async throws {
    let backend = try E2EDew.backend(ctx)
    try await E2EDew.mock(ctx, "POST", "/__mock/user", body: ["email": email, "name": "Someone"])
    await backend.account.signIn(email: email)
    try ctx.require(backend.account.signInStep == .waitingForCode(email: email), "the code was mailed", "\(backend.account.signInStep)")
    await backend.account.submitCode(try await E2EDew.mailedCode(ctx, email: email))
  }

  override func suites() -> [E2ESuite] {
    [E2ESuite("account-data") { s in
      s.summary = "Each account's data on the Mac: the open folder, sign-ins placed on their own data, Log out — mock server"

      s.test("The launch opens an account folder: the database, the engine's profile and the settings are in it") { ctx in
        let (app, data) = try Self.accountData(ctx)
        let root = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.options.resolvedUserDataDirectory, "data root")
        let fm = FileManager.default
        ctx.expect(data.folder.path.hasPrefix(root.appendingPathComponent("Accounts").standardizedFileURL.path), "the folder is under Accounts/",
                   data.folder.path)
        ctx.expect(fm.fileExists(atPath: data.folder.appendingPathComponent("Dew.sqlite").path), "the database is the folder's")
        ctx.expect(fm.fileExists(atPath: data.folder.appendingPathComponent("Chromium").path), "the engine's profile (cookie stores) is the folder's")
        ctx.expect(!fm.fileExists(atPath: root.appendingPathComponent("Dew.sqlite").path), "no database in the root")
        ctx.expect(app.defaults !== app.machineDefaults, "the account's settings aren't the Mac's")
        app.defaults.set("e2e", forKey: "e2e.accountData.probe")
        defer { app.defaults.removeObject(forKey: "e2e.accountData.probe") }
        ctx.expectEqual(UserDefaults.standard.persistentDomain(forName: data.settingsSuiteName)?["e2e.accountData.probe"] as? String, "e2e",
                        "the account's settings are kept in its folder")
      }

      s.test("A custom workspace icon is kept in the open account's folder") { ctx in
        let (app, data) = try Self.accountData(ctx)
        let workspace = try ctx.unwrap(app.currentWorkspace, "current workspace")
        let previous = workspace.iconURL
        defer { app.actions.editWorkspace(workspace, iconURL: .some(previous)) }
        let image = FileManager.default.temporaryDirectory.appendingPathComponent("e2e-icon-\(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: image)
        defer { try? FileManager.default.removeItem(at: image) }
        app.storeWorkspaceIcon(from: image, for: workspace)
        let saved = try ctx.unwrap(workspace.iconURL, "the workspace's icon")
        ctx.expect(saved.standardizedFileURL.path.hasPrefix(data.folder.standardizedFileURL.path + "/WorkspaceIcons/"),
                   "the icon is in the account's folder", saved.path)
        ctx.expect(FileManager.default.fileExists(atPath: saved.path), "the file is there")
      }

      s.test("A sign-in takes the folder no account has; another account's opens its own data, never this one", requires: [.fixtures]) { ctx in
        let (app, data) = try Self.accountData(ctx)
        let backend = try E2EDew.backend(ctx)
        try await E2EDew.resetMock(ctx)
        let (openElsewhere, signedOutByUser) = (data.openElsewhere, data.signedOutByUser)
        var relaunches = 0, logOuts = 0
        data.openElsewhere = { relaunches += 1 }
        data.signedOutByUser = { logOuts += 1 }
        defer {
          backend.account.logOut(reason: "e2e")
          data.openElsewhere = openElsewhere
          data.signedOutByUser = signedOutByUser
        }
        backend.account.logOut(reason: "e2e")
        if data.ownerID != nil { try ctx.skip("this launch's folder is already an account's (run the suite on a fresh profile)") }

        try await Self.signIn(ctx, "first@example.com")
        try ctx.require(backend.account.isSignedIn, "signed in to the first account", "\(backend.account.signInStep)")
        let first = try ctx.unwrap(backend.account.profile?.userID, "first account's id")
        ctx.expectEqual(data.ownerID, first, "the open folder is the first account's now")
        ctx.expect(backend.account.ownsOpenData, "the signed-in account owns the open data (sync may run)")
        ctx.expectEqual(relaunches, 0, "no relaunch for the folder's own account")

        try await Self.signIn(ctx, "second@example.com")
        ctx.expectEqual(relaunches, 1, "the second account opens its own data in a new launch")
        ctx.expect(!backend.account.isSignedIn, "the second account isn't signed in on the first one's data")
        ctx.expect(!backend.account.ownsOpenData, "nothing syncs the first account's data for the second")
        ctx.expect(backend.sync?.isLiveSyncActive != true, "live sync stopped")
        ctx.expectEqual(data.ownerID, first, "the folder stays the first account's")
        let folders = data.folders
        let second = try ctx.unwrap(folders.loadRegistry()?.signedIn, "the Mac is signed in to the second account")
        ctx.expect(second.accountID != first, "the registry names the second account")

        // The next launch: the second account's own folder, empty, the first account's left as it was.
        let options = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.options, "launch options")
        var registry = try folders.prepare()
        let next = try folders.folderForLaunch(AccountDataWiring.storedSession(options: options, machine: app.machineDefaults), registry: &registry)
        ctx.expectEqual(next.accountID, second.accountID, "the next launch opens the second account's folder")
        ctx.expect(next.name != data.folderName, "a folder of its own")
        ctx.expect(!FileManager.default.fileExists(atPath: folders.folderURL(next.name).appendingPathComponent("Dew.sqlite").path),
                   "a new account starts empty")

        // The first account again, here: its own data, no relaunch. Then Log out opens no account's data.
        try await Self.signIn(ctx, "first@example.com")
        ctx.expect(backend.account.isSignedIn && backend.account.ownsOpenData, "the first account signs back in on its data")
        ctx.expectEqual(relaunches, 1, "no relaunch for it")
        backend.account.logOut()
        ctx.expectEqual(logOuts, 1, "Log out relaunches with no account's data open")
        ctx.expect(folders.loadRegistry()?.signedIn == nil, "the Mac is signed in to no one")
      }
    }]
  }
}
