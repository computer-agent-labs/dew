import AppKit
import DewCore
import Observation
import SwiftUI

/// Address autofill on top of `AutofillController`, the password manager's sibling: it shares `PasswordsSystem`'s
/// gating (on only while Dew is the default password manager), its engine hooks and its account scope. The suggestions
/// list under address fields, "Save address?" prompts and Settings › Passwords & AutoFill › Addresses. No Touch ID for
/// addresses (2026-11-09).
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
    controller.runScript = { [weak passwords] tabID, script in
      guard let browser = passwords?.browserForTab(tabID) else { return }
      Task { @MainActor in _ = try? await browser.evaluateJavaScript(script) }
    }
    controller.mainFrameURL = { [weak passwords] tabID in passwords?.controller.mainFrameURL(tabID) }
    controller.otherListVisible = { [weak passwords] tabID in passwords?.controller.suggestions[tabID]?.visible == true }
    controller.onRowAction = { [weak self] tabID, action in self?.perform(action, tabID: tabID) }
    controller.onPendingSave = { [weak self] tabID, pending in self?.pendingSaveDidChange(tabID, pending) }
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
    case .manage(let kind):
      openSettings(kind)
    }
  }

  func openSettings(_ kind: AutofillKind) {
    guard let env else { return }
    switch kind {
    case .address: env.autofillSection = .addresses
    }
    env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
  }

  // MARK: Save prompts

  /// As for passwords: right away for the key window's page(s); other tabs' prompts are dropped with their page.
  private func pendingSaveDidChange(_ tabID: UUID, _ pending: AutofillController.PendingSave) {
    guard let passwords, let env else { return }
    let context = passwords.context
    let keyWindowTabs = context.miniWindowTabID.map { [$0] } ?? [context.primaryTabID, context.secondaryTabID].compactMap { $0 }
    guard env.modals.modal == nil, keyWindowTabs.contains(tabID) else { return }
    env.modals.present(.saveAddress(tabID: tabID), keyboardShortcut: false)
  }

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
}
