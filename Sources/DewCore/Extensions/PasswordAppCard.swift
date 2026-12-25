import Foundation

/// The needs-you card for a password manager whose Mac app trusts browsers from its own list, and Dew isn't on it. While
/// it is the default and its extension is in, the card says what to do on this Mac. Two kinds:
/// - Its extension fills only through the app, which asks to allow Dew (`ExtensionDefaults.KnownExtension.appDownload`:
///   Enpass): get the app, or open it and allow Dew when it asks.
/// - Its extension works alone, and unlocks with the app only once the person adds Dew in the app's settings
///   (`addsBrowserInApp`: 1Password, which asks for its password again and again until then): open the app and add Dew.
///   No card without that app.
/// Dew can't see the app's list, so the card also shows to someone who added Dew already, once: Done ends it.
/// Each card is ended here on its own (`ExtensionSettings.passwordAppCardDismissed`, `key`): Not now on Get still lets
/// Connect show once the app is in; Done on Connect ends it for good.
public enum PasswordAppCard {
  public enum Stage: String, Equatable, Sendable {
    /// Its Mac app isn't on this Mac: Get <name>.
    case getApp
    /// Its Mac app is here: Open <name>, and allow Dew when it asks or add Dew in its settings.
    case connect
  }

  /// `current`: the default password manager as committed (a pick still installing isn't one yet);
  /// `extensionInstalled`: its extension is in Dew's list and on; `appFound`: the Mac app the card opens resolves on this
  /// Mac (`KnownExtension.connectAppBundleIDs`); `dismissed`: the cards ended here (`key`).
  public static func decide(current: String, extensionInstalled: Bool, appFound: Bool, dismissed: Set<String>) -> Stage? {
    guard let known = ExtensionDefaults.passwordManagers.first(where: { $0.id == current }), known.hasAppCard,
          extensionInstalled else { return nil }
    // Works without its app: nothing to get.
    guard appFound || known.appDownload != nil else { return nil }
    let stage: Stage = appFound ? .connect : .getApp
    // Done on Connect ends the Get card too: the app was here.
    guard !dismissed.contains(key(current, stage)), !dismissed.contains(key(current, .connect)) else { return nil }
    return stage
  }

  /// How an ended card is kept: "<extension id>.<stage>".
  public static func key(_ id: String, _ stage: Stage) -> String { "\(id).\(stage.rawValue)" }
}
