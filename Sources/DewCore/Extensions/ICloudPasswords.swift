import Foundation

/// Apple's iCloud Passwords extension (Chrome Web Store, by Apple Inc.) reaches the Passwords app through Apple's
/// Passwords helper, as Dew Keychain's own Apple Passwords connect does: where the helper starts for Dew
/// (`ApplePasswordsHelperRoute.accepts`), Dew offers its own connect in the extension's place.
///
/// - `connectAsk`: a needs-you card, once on this Mac, for someone whose Dew Keychain fills without Apple Passwords
///   while the extension is in (Connect removes it once connected), or after another Mac's uninstall took it off this one.
/// - `installCard`: what adding it from the Web Store shows in place of the install prompt.
public enum ICloudPasswords {
  public static let extensionID = "pejdijmoenmkgeppbflobdenhhabjlaj"

  /// Which connect card shows.
  public enum ConnectAsk: String, Equatable, Sendable {
    /// The extension is in here: Connect removes it once Apple Passwords is connected.
    case replaceExtension
    /// Another Mac's uninstall took it off this Mac: Connect brings Apple Passwords back through Dew Keychain.
    case removedElsewhere
  }

  /// `offered`: this Mac's helper starts for Dew (Settings offers Connect); `dewKeychainFills`: Dew Keychain is the
  /// default password manager; `connected`: Apple Passwords is part of Dew Keychain already; `installed`: the extension
  /// is in; `removedByAnotherMac`: another Mac's uninstall took it off this one (`ExtensionSettings.removedByAnotherMac`);
  /// `answered`: the cards answered here (`key`). Each card is answered on its own: the other Mac's removal asks again
  /// on a Mac that kept the extension when asked.
  public static func connectAsk(offered: Bool, dewKeychainFills: Bool, connected: Bool, installed: Bool, removedByAnotherMac: Bool,
                                answered: Set<String>) -> ConnectAsk? {
    guard offered, dewKeychainFills, !connected else { return nil }
    let ask: ConnectAsk
    if installed { ask = .replaceExtension } else if removedByAnotherMac { ask = .removedElsewhere } else { return nil }
    return answered.contains(key(ask)) ? nil : ask
  }

  /// How an answered card is kept (`ExtensionSettings.passwordAppCardDismissed`): "<extension id>.<card>".
  public static func key(_ ask: ConnectAsk) -> String { "\(extensionID).\(ask.rawValue)" }
  /// The card asking to remove the extension once Apple Passwords is connected, answered.
  public static let removeKey = "\(extensionID).remove"
  /// Disconnecting Apple Passwords answers both connect cards: the person chose Dew Keychain without it, so neither asks
  /// them to connect again (Settings still offers Connect).
  public static let disconnectAnswers = [key(.replaceExtension), key(.removedElsewhere)]

  /// What adding the extension from the Web Store shows.
  public enum InstallCard: Equatable, Sendable {
    /// Dew's own install prompt: another password manager is the default (Dew Keychain's connect wouldn't fill).
    case prompt
    /// Connect in Dew Keychain instead, or add it anyway.
    case connect
    /// Apple Passwords is connected already: the extension isn't needed.
    case connected
    /// The helper refuses Dew, or Dew can't read it: it may not work (`ExtensionsSystem.presentNotWorkingYet`).
    case notWorkingYet
  }

  public static func installCard(route: ApplePasswordsHelperRoute, dewKeychainFills: Bool, connected: Bool) -> InstallCard {
    guard route == .accepts else { return .notWorkingYet }
    guard dewKeychainFills else { return .prompt }
    return connected ? .connected : .connect
  }
}
