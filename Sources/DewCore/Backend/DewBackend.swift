import Foundation
import Observation

/// Dew's server as the app uses it: the account, the Dew Agent transport and settings, and (attached by the app) cloud
/// sync. One per profile, built by `AppDelegate`; views reach it through `CommandEnvironment.backend`.
@MainActor
@Observable
public final class DewBackend {
  public let config: DewBackendConfig
  public let api: DewAPIClient
  public let account: DewAccount
  public let dewAgentSettings: DewAgentSettings
  /// Settings › AI: what may be sent to a model (`AIControls`; kept with Dew's settings, synced with them).
  public var ai: AIControls { dewAgentSettings.ai }
  /// The person's reports from Help (problems and ideas), and their notices.
  public let reports: ReportsStore
  /// The day's currency rates for Lazy Search's conversions, kept on the Mac (fetched signed out too).
  public let currencyRates: CurrencyRatesStore
  /// Cloud session sync (session dumps), attached by the app (it owns the session it syncs).
  public var sync: SyncService?
  /// The open account's own settings.
  let accountDefaults: UserDefaults
  /// What the private repository keeps on the backend (`DewExtras`): billing's store, Dew Agent's model list.
  @ObservationIgnored public let extras = ExtrasBag()

  // App hooks (set by the app target).
  /// Opens a page in a new tab of Junk drawer.
  @ObservationIgnored public var openURL: ((URL) -> Void)?
  /// Shows the sign-in modal (a feature that needs an account was used while signed out). Call `askToSignIn(for:)`,
  /// which says what asked first.
  @ObservationIgnored public var presentSignIn: (() -> Void)?
  /// What asked for the account (the card says it in its line), until the card goes; nil: a plain sign-in.
  public var signInAsk: SignInAsk?
  /// Shows a toast (title, subtitle, SF Symbol, negative?).
  @ObservationIgnored public var toast: ((_ title: String, _ subtitle: String?, _ icon: String, _ negative: Bool) -> Void)?
  /// SigmaOS is on this Mac (its container exists; nothing in it is read). The app turns this off for automated runs,
  /// which never read the installed SigmaOS; tests set it.
  @ObservationIgnored public var sigmaOSInstalled: () -> Bool = { SigmaOSApp.isInstalled() }
  /// "Bring over your SigmaOS data?" may be offered (the question, Settings › Account's row).
  /// The app turns it off for dev copies and test runs (`LaunchOptions.offersSigmaOSData`); tests of the offer turn it on.
  @ObservationIgnored public var offersSigmaOSData = true
  /// How many SigmaOS logins this Mac has, as the keychain helper last counted them (`SigmaOSPasswordImporter.count`,
  /// no secrets read): nil until counted, or when the count couldn't be taken (treated as unknown). The import sheet
  /// offers the SigmaOS source, and the data offer names saved passwords, only when this is above 0. Counted lazily
  /// just before the sheet or the offer shows, never at startup; a dev copy or test run sets it from a scenario.
  @ObservationIgnored public var sigmaOSPasswordCount: Int?
  /// This profile already has SigmaOS's local data (an earlier "Import from SigmaOS"), from the app.
  @ObservationIgnored public var sigmaOSDataImported: () -> Bool = { false }
  /// That import also read SigmaOS's login stores (an import macOS kept them from didn't), from the app.
  @ObservationIgnored public var sigmaOSLoginsImported: () -> Bool = { false }
  /// Imports SigmaOS's local data into this profile (the app's "Import from SigmaOS", which reports its own progress),
  /// returning once it's done, cookies included.
  @ObservationIgnored public var importSigmaOSData: (() async -> Void)?
  /// Lets Dew read SigmaOS's container on this Mac: macOS 27 keeps it from Dew (another team's app), and
  /// the app asks for its folder once (the Authorize panel), unless Dew may read it already. False when the user closed
  /// the panel or macOS still keeps it (the app said so). Nil (tests): readable.
  @ObservationIgnored public var allowReadingSigmaOS: (() async -> Bool)?
  /// Brings SigmaOS's saved passwords over through its keychain helper (the app's `SigmaOSPasswordImportFlow`: Touch ID,
  /// the helper, then Dew's store), reporting its own result. Runs once a bring-over finished without being cancelled,
  /// in both the installed and cloud paths, since the helper reads the (iCloud-synced) keychain either way.
  @ObservationIgnored public var importSigmaOSPasswords: (() async -> Void)?

  /// `defaults`: the Mac's (the sign-in, whoever it is for); `accountDefaults`: the open account's own (Dew Agent's
  /// settings), the same where the Mac's data isn't divided by account.
  public init(config: DewBackendConfig, transport: any DewHTTPTransport = URLSessionDewTransport(), tokenStore: any DewTokenStore,
              defaults: UserDefaults, accountDefaults: UserDefaults? = nil, preloadedToken: String?? = nil) {
    self.config = config
    self.accountDefaults = accountDefaults ?? defaults
    let dewAgentSettings = DewAgentSettings(defaults: self.accountDefaults)
    self.dewAgentSettings = dewAgentSettings
    let api = DewAPIClient(config: config, transport: transport, aiGate: dewAgentSettings.ai.gate)
    self.api = api
    account = DewAccount(api: api, tokenStore: tokenStore, defaults: defaults, preloadedToken: preloadedToken)
    let account = self.account
    reports = ReportsStore(api: api, token: { [weak account] in account?.isSignedIn == true ? account?.token : nil },
                           accountID: { [weak account] in account?.profile.map { $0.userID ?? $0.email.lowercased() } },
                           defaults: self.accountDefaults)
    currencyRates = CurrencyRatesStore(api: api, defaults: defaults, firstLook: 180)
    DewExtras.core?.backendMade(self)
  }

  /// `start` ran (E2E: at a launch, after the window's first frame).
  @ObservationIgnored public private(set) var isStarted = false

  public func start() {
    isStarted = true
    account.start()
    // Signed out: the list was the account's.
    let signedOut = account.onSignedOut
    account.onSignedOut = { [weak self] in
      signedOut?()
      self?.reports.clear()
      if let self { DewExtras.core?.backendSignedOut(self) }
    }
    reports.start()
    currencyRates.start()
    DewExtras.core?.backendStarted(self)
  }

  /// Another account's data opens in this process: nothing of this backend runs any more, and its hooks into the app
  /// go.
  public func stop() {
    account.stop()
    reports.stop()
    currencyRates.stop()
    DewExtras.core?.backendSignedOut(self)
    sync?.stop()
    sync = nil
    openURL = nil
    presentSignIn = nil
    toast = nil
    importSigmaOSData = nil
    allowReadingSigmaOS = nil
    importSigmaOSPasswords = nil
  }

  /// The sign-in, saying what needs the account (`SignInAsk`: AI or Sync).
  public func askToSignIn(for ask: SignInAsk?) {
    signInAsk = ask
    presentSignIn?()
  }

  /// "Bring it over" (the offer, or Settings › Account). With SigmaOS on this Mac: what's left of it, its data into
  /// this profile and, in Dew's own build, the account's half (`DewCoreExtras.bringOverSigmaOSProfile`), each reporting
  /// its own result.
  public func bringOverSigmaOS() async {
    // The data step first (installed: the local store + sign-in; otherwise: the cloud session). Saved passwords come
    // after it, through the SigmaOS password import's helper, in both paths, unless the person cancelled the data step (the Authorize panel).
    let proceed: Bool
    if sigmaOSInstalled() {
      proceed = await bringOverSigmaOSLocal()
    } else {
      proceed = true
    }
    if proceed { await importSigmaOSPasswords?() }
  }

  /// The installed path's data + the account's half. Returns false only when the person closed the Authorize panel
  /// (backed out of the whole bring-over), so the caller then brings no passwords either.
  private func bringOverSigmaOSLocal() async -> Bool {
    func wantsProfile() -> Bool { DewExtras.core?.sigmaOSProfileWanted(self) == true }
    // Data already fully in and no profile to bring: nothing for this half, but passwords may still come over.
    guard !sigmaOSDataImported() || wantsProfile() else { return true }
    // Both halves read SigmaOS's container: one Authorize first, and the account's half only after the data is in
    // (read at once, it fails while macOS keeps the folder). The keychain the password helper reads needs no Authorize,
    // but closing the panel still backs out of it all.
    if let allowReadingSigmaOS, !(await allowReadingSigmaOS()) { return false }
    // The data half runs again, once, for an import that came without the logins (macOS kept their stores, and the
    // account's half failed too): until a login import has read its stores (`sigmaOSLoginsImported`), so
    // a login removed in Dew since isn't brought back on every try. The store isn't merged twice (`LegacyImportService`'s
    // marker) and logins Dew has win (`ChromiumCookieRules`).
    if !sigmaOSDataImported() || (wantsProfile() && !sigmaOSLoginsImported()) { await importSigmaOSData?() }
    if wantsProfile() { await DewExtras.core?.bringOverSigmaOSProfile(self) }
    return true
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
  /// The effort the person picked for each model, by model id. Synced, like the model.
  public var efforts: [String: String] { didSet { defaults.set(efforts, forKey: Keys.efforts) } }
  /// Settings › AI › Tidy pages › "How Tidy sorts": how the person wants Tidy to sort, in their words. Synced; kept while
  /// Tidy is off.
  public var tidyInstructions: String { didSet { defaults.set(tidyInstructions, forKey: Keys.tidyInstructions) } }

  /// The model id of a person who hasn't picked one.
  public static let defaultModelID = "default"

  /// Auto mode for new chats (Settings › AI › Ask Dew › Auto mode): off unless the person turns it on. Per Mac, not
  /// synced (a trust setting shouldn't switch on from another device), and not in `dew settings`. "On" is sealed
  /// (`DewAgentAutoModeSeal`, a key in the Keychain): one written outside Dew (`defaults write …`) reads as off until the
  /// person confirms it (`autoModeChangedOutside`).
  public var autoMode: Bool {
    didSet {
      guard !restoring else { return }
      defaults.set(autoMode, forKey: Keys.autoMode)
      if autoMode {
        defaults.set(autoModeSeal?.turnOn(), forKey: Keys.autoModeSeal)
      } else {
        autoModeSeal?.turnOff()
        defaults.removeObject(forKey: Keys.autoModeSeal)
      }
    }
  }
  /// Set while the stored "on" is read back as it was (`installAutoModeSeal`): nothing is rewritten.
  private var restoring = false
  /// "On" was found without Dew's seal: the app asks the person whether to keep it.
  public private(set) var autoModeChangedOutside = false
  private var autoModeSeal: DewAgentAutoModeSeal?

  /// Checks the stored "on" against the seal, once the Keychain is at hand (`BackendWiring`). Without a seal, "on" is off.
  public func installAutoModeSeal(_ seal: DewAgentAutoModeSeal) {
    autoModeSeal = seal
    let stored = defaults.bool(forKey: Keys.autoMode)
    if stored, seal.holds(defaults.string(forKey: Keys.autoModeSeal)) {
      restoring = true
      autoMode = true
      restoring = false
    } else if stored {
      autoModeChangedOutside = true
    }
  }

  /// The person's answer to "turned on outside Dew": on (sealed now) or off.
  public func confirmAutoModeChangedOutside(keepOn: Bool) {
    autoModeChangedOutside = false
    autoMode = keepOn
  }
  /// Set Up with Dew has been started on this Mac (`dewAgentSetupUsed`): its suggestion bubble goes, as it's been used
  /// once.
  public var setupUsed: Bool { didSet { defaults.set(setupUsed, forKey: Keys.setupUsed) } }
  /// Settings › AI: the "AI" switch and each feature's (Page Rename and Magic Previews under their original keys).
  public let ai: AIControls
  /// What the private repository keeps with these settings (`DewExtras`): Use your files' folders.
  @ObservationIgnored public let extras = ExtrasBag()

  public init(defaults: UserDefaults) {
    self.defaults = defaults
    modelID = defaults.string(forKey: Keys.model) ?? Self.defaultModelID
    efforts = defaults.dictionary(forKey: Keys.efforts)?.compactMapValues { $0 as? String } ?? [:]
    // Off until the seal says the stored "on" is Dew's own (`installAutoModeSeal`).
    autoMode = false
    setupUsed = defaults.bool(forKey: Keys.setupUsed)
    ai = AIControls(defaults: defaults)
    tidyInstructions = defaults.string(forKey: Keys.tidyInstructions) ?? ""
  }

  public enum Keys {
    public static let model = "dewAgentModel"
    public static let efforts = "dewAgentEfforts"
    public static let setupUsed = "dewAgentSetupUsed"
    public static let tidyInstructions = "tidyInstructions"
    public static let autoMode = "dewAgentAutoMode"
    public static let autoModeSeal = "dewAgentAutoModeSeal"
  }
}

/// What asked for a Dew account while signed out: the sign-in card's line says it.
public enum SignInAsk: Equatable, Sendable {
  case ai, sync

  /// The card's line under "Sign in to Dew".
  public var line: String {
    switch self {
    case .ai: "AI needs a Dew account."
    case .sync: "Sync needs a Dew account."
    }
  }
}
