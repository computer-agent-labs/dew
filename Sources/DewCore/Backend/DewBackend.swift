import Foundation
import Observation

/// Dew's server as the app uses it: the account, Dew Agent's settings, and (attached by the app) cloud
/// sync. One per profile, built by `AppDelegate`; views reach it through `CommandEnvironment.backend`.
@MainActor
@Observable
public final class DewBackend {
  public let config: DewBackendConfig
  public let api: DewAPIClient
  public let account: DewAccount
  public let dewAgentSettings: DewAgentSettings
  /// The person's reports from Help (problems and ideas), and their notices.
  public let reports: ReportsStore
  /// Cloud session sync (session dumps), attached by the app (it owns the session it syncs).
  public var sync: SyncService?
  /// The open account's own settings.
  let accountDefaults: UserDefaults
  /// What the private repository keeps on the backend (`DewExtras`): billing's store, Dew Agent's model list.
  @ObservationIgnored public let extras = ExtrasBag()

  // App hooks (set by the app target).
  /// Opens a page in a new tab of "Shared with me".
  @ObservationIgnored public var openURL: ((URL) -> Void)?
  /// Shows the sign-in modal (a feature that needs an account was used while signed out).
  @ObservationIgnored public var presentSignIn: (() -> Void)?
  /// Shows a toast (title, subtitle, SF Symbol, negative?).
  @ObservationIgnored public var toast: ((_ title: String, _ subtitle: String?, _ icon: String, _ negative: Bool) -> Void)?
  /// SigmaOS is on this Mac (its container exists; nothing in it is read). The app turns this off for automated runs,
  /// which never read the installed SigmaOS; tests set it.
  @ObservationIgnored public var sigmaOSInstalled: () -> Bool = { SigmaOSApp.isInstalled() }
  /// "Bring over your SigmaOS data?" may be offered (the question, Settings › Account's row).
  /// This profile already has SigmaOS's local data (an earlier "Import from SigmaOS…"), from the app.
  @ObservationIgnored public var sigmaOSDataImported: () -> Bool = { false }
  /// Imports SigmaOS's local data into this profile (the app's "Import from SigmaOS…", which reports its own progress).
  @ObservationIgnored public var importSigmaOSData: (() -> Void)?

  /// `defaults`: the Mac's (the sign-in, whoever it is for); `accountDefaults`: the open account's own (Dew Agent's
  /// settings), the same where the Mac's data isn't divided by account.
  public init(config: DewBackendConfig, transport: any DewHTTPTransport = URLSessionDewTransport(), tokenStore: any DewTokenStore,
              defaults: UserDefaults, accountDefaults: UserDefaults? = nil) {
    self.config = config
    self.accountDefaults = accountDefaults ?? defaults
    let api = DewAPIClient(config: config, transport: transport)
    self.api = api
    account = DewAccount(api: api, tokenStore: tokenStore, defaults: defaults)
    dewAgentSettings = DewAgentSettings(defaults: self.accountDefaults)
    let account = self.account
    reports = ReportsStore(api: api, token: { [weak account] in account?.isSignedIn == true ? account?.token : nil },
                           defaults: self.accountDefaults)
  }

  public func start() {
    account.start()
    // Signed out: the list was the account's.
    let signedOut = account.onSignedOut
    account.onSignedOut = { [weak self] in
      signedOut?()
      self?.reports.clear()
    }
    reports.start()
    DewExtras.core?.backendStarted(self)
  }

  /// Another account's data opens in this process: nothing of this backend runs any more, and its hooks into the app
  /// go.
  public func stop() {
    account.stop()
    reports.stop()
    sync?.stop()
    sync = nil
    openURL = nil
    presentSignIn = nil
    toast = nil
    importSigmaOSData = nil
  }

  /// "Bring it over" (the offer, or Settings › Account). With SigmaOS on this Mac: what's left of it, its data into
  /// this profile and, in Dew's own build, the account's half (`DewCoreExtras.bringOverSigmaOSProfile`), each reporting
  /// its own result.
  public func bringOverSigmaOS() async {
    guard sigmaOSInstalled() else { return }
    if !sigmaOSDataImported() { importSigmaOSData?() }
    await DewExtras.core?.bringOverSigmaOSProfile(self)
  }

  /// An image's "Set as Profile Photo", said in a toast: the photo shows only in
  /// Preferences › Account and Dew Agent's chat.
  public func setProfilePhoto(_ url: URL) async {
    do {
      try await account.updateProfilePicture(url)
      toast?("Profile photo updated", nil, "person.crop.circle.fill", false)
    } catch {
      toast?("Couldn't set your profile photo", DewAccount.message(error), "exclamationmark.triangle.fill", true)
    }
  }
}

/// Dew Agent preferences, in the account's defaults.
@MainActor
@Observable
public final class DewAgentSettings {
  @ObservationIgnored let defaults: UserDefaults

  /// The chat's model as the person picked it: an id from the private side's catalog, or `default`. Kept and synced as
  /// it is, even an id this build doesn't know (another Mac's newer pick), so a build never rewrites a choice it can't
  /// read; what it stands for is the private side's (`DewExtras`).
  public var modelID: String { didSet { defaults.set(modelID, forKey: Keys.model) } }

  /// The model id of a person who hasn't picked one.
  public static let defaultModelID = "default"

  /// Preferences › Dew Agent › "Page Rename": pages rename themselves when locked (`magicRename`, default on).
  public var magicRename: Bool { didSet { defaults.set(magicRename, forKey: Keys.magicRename) } }
  /// Preferences › Dew Agent › "Magic Previews" (`magicPreviews`, default on).
  public var magicPreviews: Bool { didSet { defaults.set(magicPreviews, forKey: Keys.magicPreviews) } }
  /// Settings › Dew Agent › "Rename downloads": finished downloads with names that say nothing get clear ones
  /// (`tidyDownloads`, default on like the other Dew Agent features; Arc's Tidy Downloads).
  public var tidyDownloads: Bool { didSet { defaults.set(tidyDownloads, forKey: Keys.tidyDownloads) } }

  public init(defaults: UserDefaults) {
    self.defaults = defaults
    modelID = defaults.string(forKey: Keys.model) ?? Self.defaultModelID
    magicRename = defaults.object(forKey: Keys.magicRename) as? Bool ?? true
    magicPreviews = defaults.object(forKey: Keys.magicPreviews) as? Bool ?? true
    tidyDownloads = defaults.object(forKey: Keys.tidyDownloads) as? Bool ?? true
  }

  public enum Keys {
    public static let model = "dewAgentModel"
    public static let magicRename = "magicRename"
    public static let magicPreviews = "magicPreviews"
    public static let tidyDownloads = "tidyDownloads"
  }
}
