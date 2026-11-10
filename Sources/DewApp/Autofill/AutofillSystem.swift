import AppKit
import DewCore
import Observation
import SwiftUI

/// Address and card autofill on top of `AutofillController`, the password manager's sibling: it shares
/// `PasswordsSystem`'s gating (on only while Dew is the default password manager), its engine hooks, its account scope
/// and its Touch ID (`PasswordsSystem.authenticate`, `LAContext`). The suggestions list under address and card fields,
/// "Save address?" / "Save card?" prompts, the cards modals, and Settings › Passwords & AutoFill › Addresses and Cards.
/// No Touch ID for addresses; every card fill, copy or reveal asks for it.
///
/// `PasswordsSystem` owns it (`passwords.autofill`) and forwards the page script's messages, navigations and closes, so
/// it is rebuilt with the passwords on an account switch.
@MainActor
@Observable
final class AutofillSystem {
  @ObservationIgnored weak var passwords: PasswordsSystem?
  let controller: AutofillController

  var env: CommandEnvironment? { passwords?.env }

  /// `store`: nil = the Keychain, or an in-memory store wherever passwords use one (E2E, dev copies).
  init(passwords: PasswordsSystem, store: (any AutofillStore)? = nil, account: PasswordAccountScope? = nil) {
    self.passwords = passwords
    let store = store ?? (PasswordsSystem.usesTestStore ? InMemoryAutofillStore() : KeychainAutofillStore(account: account))
    controller = AutofillController(store: store, isActive: passwords.isBuiltInDefault)
    // E2E fixtures and dev copies serve http on a loopback address; the shipped app asks for https.
    controller.treatsLoopbackAsSecure = PasswordsSystem.usesTestStore
    controller.runScript = { [weak passwords] tabID, script in
      guard let browser = passwords?.browserForTab(tabID) else { return }
      Task { @MainActor in _ = try? await browser.evaluateJavaScript(script) }
    }
    controller.mainFrameURL = { [weak passwords] tabID in passwords?.controller.mainFrameURL(tabID) }
    controller.otherListVisible = { [weak passwords] tabID in passwords?.controller.suggestions[tabID]?.visible == true }
    controller.onRowAction = { [weak self] tabID, action in self?.perform(action, tabID: tabID) }
    controller.onPendingSave = { [weak self] tabID, _ in self?.presentPrompt(.saveAddress(tabID: tabID), tabID: tabID) }
    controller.onPendingCardSave = { [weak self] tabID, _ in self?.presentPrompt(.saveCardDetails(tabID: tabID), tabID: tabID) }
  }

  // MARK: Engine events (from PasswordsSystem)

  func handleScriptMessage(name: String, body: String, origin: URL?, isMainFrame: Bool, tabID: UUID) -> Bool {
    guard name == AutofillPageScript.messageName else { return false }
    controller.isActive = passwords?.isBuiltInDefault ?? false
    return controller.handle(name: name, body: body, origin: origin, isMainFrame: isMainFrame, tabID: tabID)
  }

  /// The default password manager changed: an extension's brings its own autofill.
  func setActive(_ active: Bool) {
    controller.isActive = active
    if !active { for tabID in controller.suggestions.keys { controller.hide(tabID: tabID) } }
  }

  // MARK: Rows

  private func perform(_ action: AutofillController.RowAction, tabID: UUID) {
    switch action {
    case .fill(let address):
      do {
        try controller.fill(tabID: tabID, address: address)
      } catch {
        passwords?.context.showToast(ToastRequest(title: "No address form found", subtitle: "Click in the page's address field, then try again.",
                                                  icon: "house.fill", sentiment: .negative))
      }
    case .fillCard(let card):
      fill(card, tabID: tabID)
    case .manage(let kind):
      openSettings(kind)
    }
  }

  /// Touch ID / password, every time, then the card into the page's card form.
  func fill(_ card: SavedCard, tabID: UUID) {
    Task { @MainActor in
      guard let passwords, await passwords.authenticate(reason: "fill your \(card.displayName) on this page") else { return }
      do {
        try controller.fill(tabID: tabID, card: card)
      } catch AutofillController.FillError.missingCard {
        passwords.context.showToast(ToastRequest(title: "Card not found", icon: "creditcard.fill", sentiment: .negative))
      } catch {
        passwords.context.showToast(ToastRequest(title: "No card form found", subtitle: "Click in the page's card number field, then try again.",
                                                 icon: "creditcard.fill", sentiment: .negative))
      }
    }
  }

  /// Touch ID / password, then the card number on the clipboard.
  func copyNumber(_ card: SavedCard) {
    Task { @MainActor in
      guard let passwords, await passwords.authenticate(reason: "copy your \(card.displayName) number to your clipboard"),
            let secret = try? controller.store.cardSecret(id: card.id) else { return }
      passwords.context.copyToPasteboard(secret.number)
      passwords.context.showToast(ToastRequest(title: "Card number copied", icon: "clipboard.fill", importance: .critical))
    }
  }

  func openSettings(_ kind: AutofillKind) {
    guard let env else { return }
    switch kind {
    case .address: env.autofillSection = .addresses
    case .card: env.autofillSection = .cards
    }
    env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
  }

  // MARK: Save prompts

  /// As for passwords: right away for the key window's page(s); other tabs' prompts are dropped with their page.
  private func presentPrompt(_ modal: Modal, tabID: UUID) {
    guard let passwords, let env else { return }
    let context = passwords.context
    let keyWindowTabs = context.miniWindowTabID.map { [$0] } ?? [context.primaryTabID, context.secondaryTabID].compactMap { $0 }
    guard env.modals.modal == nil, keyWindowTabs.contains(tabID) else { return }
    env.modals.present(modal, keyboardShortcut: false)
  }

  func confirmCardSave(tabID: UUID, nickname: String) {
    do {
      try controller.confirmCardSave(tabID: tabID, nickname: nickname)
    } catch {
      passwords?.context.showToast(ToastRequest(title: "Couldn't save the card", subtitle: String(describing: error), icon: "creditcard.fill",
                                                sentiment: .negative))
    }
  }

  func dismissCardSave(tabID: UUID) { controller.dismissCardSave(tabID: tabID) }

  func confirmSave(tabID: UUID) {
    do {
      try controller.confirmSave(tabID: tabID)
    } catch {
      passwords?.context.showToast(ToastRequest(title: "Couldn't save the address", subtitle: String(describing: error), icon: "house.fill",
                                                sentiment: .negative))
    }
  }

  func dismissSave(tabID: UUID) { controller.dismissSave(tabID: tabID) }

  // MARK: Store edits (Settings)

  /// Saves an entry from Settings; returns the error to show, if any.
  func save(_ address: SavedAddress) -> String? {
    do {
      try controller.store.saveAddress(address)
      controller.storeDidChange()
      return nil
    } catch {
      return String(describing: error)
    }
  }

  func delete(_ address: SavedAddress) {
    try? controller.store.deleteAddress(id: address.id)
    controller.storeDidChange()
  }

  /// Saves a card from Settings or "Add a card"; returns the error to show, if any.
  func save(_ card: SavedCard, secret: CardSecret) -> String? {
    do {
      try controller.store.saveCard(card, secret: secret)
      controller.storeDidChange()
      return nil
    } catch {
      return String(describing: error)
    }
  }

  func delete(_ card: SavedCard) {
    try? controller.store.deleteCard(id: card.id)
    controller.storeDidChange()
  }
}
