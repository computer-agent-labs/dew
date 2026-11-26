import Foundation

/// Settings › AI › Auto mode's Configure sheet › "Let auto mode allow sign-ins": off unless the person turns it on.
/// With it on, auto mode may answer a sign-in card, strictly on the person's own words (`DewAgentAutoReview.decideSignIn`),
/// and Touch ID is skipped for that sign-in. Per Mac, as auto mode is: a trust setting doesn't switch on from another
/// device. Only the person turns it on, so its "on" is sealed as auto mode's is (`DewAgentAutoModeSeal`, its own token):
/// an "on" written outside Dew (`defaults write`, an agent's shell) reads as off. The seal is checked once
/// (`installSeal`, at the backend's start); turning it off deletes the token, so a copied digest never holds again.
public enum DewAgentSignInSettings {
  public static let autoAllowKey = "DewAgentAutoSignIns"
  public static let autoAllowSealKey = "DewAgentAutoSignInsSeal"
  @MainActor public static var store: UserDefaults = .standard
  @MainActor public internal(set) static var seal: DewAgentAutoModeSeal?
  /// The stored "on" is Dew's own: sealed when it was read at `installSeal`, or turned on here since.
  @MainActor private static var sealedOn = false

  @MainActor public static var autoAllow: Bool {
    get { store.bool(forKey: autoAllowKey) && sealedOn }
    set {
      store.set(newValue, forKey: autoAllowKey)
      if newValue, let seal {
        let digest = seal.turnOn()
        store.set(digest, forKey: autoAllowSealKey)
        // A Keychain that won't take the token: "on" reads as off.
        sealedOn = digest != nil
      } else {
        seal?.turnOff()
        store.removeObject(forKey: autoAllowSealKey)
        sealedOn = false
      }
    }
  }

  /// Checks the stored "on" against `seal`, once the store and the Keychain are at hand (`BackendWiring`).
  @MainActor public static func installSeal(_ seal: DewAgentAutoModeSeal) {
    self.seal = seal
    sealedOn = store.bool(forKey: autoAllowKey) && seal.holds(store.string(forKey: autoAllowSealKey))
  }
}
