import AppKit
import DewCore
import LocalAuthentication

/// Dew's own passkeys (docs/passkeys-dew-store.md): kept in the Keychain beside the logins, answered as this Mac's
/// passkey authenticator (Chromium patch 0067). Chromium checks the site and shows the steps in Dew's passkey card
/// (patch 0029); this asks for Touch ID before every save and sign-in, and puts a page's autofill passkeys in Dew's
/// list under its sign-in field.
extension PasswordsSystem {
  func makePasskeyService() -> PasskeyService {
    // Only E2E runs skip Touch ID: a copy with another bundle id (a copy for trying a build) keeps its in-memory store but
    // asks as a release build does, so it shows what users get.
    let verifier: any PasskeyVerifying = TestLaunch.isE2E() ? AllowingPasskeyVerifier() : LocalPasskeyVerifier()
    let service = PasskeyService(authenticator: PasskeyAuthenticator(store: passkeyStore), verifier: verifier)
    service.onSaved = { [weak self] _ in self?.passkeysDidChange() }
    return service
  }

  /// The engine answers sites' WebAuthn with Dew's store (nothing changes on an engine without patch 0067).
  func installPasskeyStore(engine: any BrowserEngine) {
    guard engine.supportsPasskeyStore else { return }
    engine.setPasskeyStore(passkeyService)
    passkeyStoreActive = true
  }

  // MARK: Autofill

  /// A tab's passkey autofill request (nil `passkeys`: it ended). Only Dew's own and Apple Passwords' are listed.
  func passkeyAutofill(tabID: UUID, passkeys: [PasskeySuggestion]?, otherDevice: Bool) {
    guard let passkeys else {
      controller.endPasskeyRequest(tabID: tabID)
      return
    }
    let offers = passkeys.filter { $0.source == .dew || $0.source == .icloud }.map {
      PasswordsController.PasskeyOffer(credentialID: $0.credentialID, rpID: $0.rpID, userName: $0.userName, displayName: $0.displayName)
    }
    controller.setPasskeyRequest(tabID: tabID, passkeys: offers, otherDevice: otherDevice)
  }

  /// A passkey picked in the list: the page's request goes on with it, and Dew's store asks for Touch ID.
  func usePasskey(_ passkey: PasswordsController.PasskeyOffer, tabID: UUID) {
    guard browserForTab(tabID)?.selectPasskey(credentialID: passkey.credentialID) == true else {
      context.showToast(ToastRequest(title: "Couldn't sign in with the passkey", subtitle: "Reload the page and try again.",
                                     icon: "person.badge.key.fill", sentiment: .negative))
      return
    }
  }

  // MARK: Settings

  /// Every passkey of the open account, oldest first (none when the Keychain refuses): read once per
  /// `passkeysRevision`. Passkeys another Mac synced in show at the next unlock of Settings › Passwords.
  func allPasskeys() -> [Passkey] {
    let revision = passkeysRevision
    if let read = passkeysRead, read.revision == revision { return read.passkeys }
    let passkeys = (try? passkeyStore.passkeys()) ?? []
    passkeysRead = (revision, passkeys)
    return passkeys
  }

  /// Settings › Passwords' Delete Passkey (the list is behind Touch ID already), after its "Delete permanently".
  @discardableResult
  func deletePasskey(_ passkey: Passkey) -> Bool {
    do {
      try passkeyStore.delete(credentialID: passkey.credentialID)
    } catch {
      context.showToast(ToastRequest(title: "Couldn't delete the passkey", icon: "person.badge.key.fill", sentiment: .negative))
      return false
    }
    passkeysDidChange()
    return true
  }

  func passkeysDidChange() { passkeysRevision += 1 }
}

/// Touch ID, an Apple Watch or the Mac's password before a passkey is saved or used. Unlike password fills, a Mac that
/// can't verify the person doesn't pass silently: the passkey then says the person wasn't verified (UV 0).
struct LocalPasskeyVerifier: PasskeyVerifying {
  var canVerify: Bool {
    var error: NSError?
    return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
  }

  /// A canceled request (the page gave up, or Chromium canceled it) takes the Touch ID prompt down with it.
  func verify(reason: String) async -> Bool {
    let context = PromptContext()
    return await withTaskCancellationHandler {
      (try? await context.context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    } onCancel: {
      context.context.invalidate()
    }
  }

  /// LAContext's `invalidate` may be called from any thread.
  private final class PromptContext: @unchecked Sendable {
    let context = LAContext()
  }
}

/// E2E runs: no Touch ID prompt.
struct AllowingPasskeyVerifier: PasskeyVerifying {
  var canVerify: Bool { true }
  func verify(reason: String) async -> Bool { true }
}
