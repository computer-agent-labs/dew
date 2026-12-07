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
    let sheet: any PasskeyVerifying = TestLaunch.isE2E() ? AllowingPasskeyVerifier() : LocalPasskeyVerifier()
    // Touch ID in Dew's passkey card when the card that handed the request on is still up for its page; else the sheet.
    let verifier = CardPasskeyVerifier(sheet: sheet, cards: passkeyCards)
    let service = PasskeyService(authenticator: PasskeyAuthenticator(store: passkeyStore), verifier: verifier)
    service.onSaved = { [weak self] _ in self?.passkeysDidChange() }
    service.onAnswer = { [weak self] rpID, browser, status in self?.passkeyCards.answered(rpID: rpID, browser: browser, status: status) }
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

/// Dew's passkey card asks for Touch ID itself (`PasskeyModal`), on a Mac where Touch ID can answer in Dew's view: its
/// first step's touch, kept for that one request (`PasskeyPreApprovals`), is the yes the store's question for it takes;
/// after a pick among several of Dew's passkeys, the store's question for that page and site is asked in the card. Any
/// other question (a sign-in that skips the card, a pick in the list under a field, no Touch ID, nothing matching) asks
/// with `sheet`. A touch in the card is the person verified, as the sheet's yes is (UV).
struct CardPasskeyVerifier: PasskeyVerifying {
  let sheet: any PasskeyVerifying
  let cards: PasskeyCardHandOffs

  var canVerify: Bool { sheet.canVerify }
  func verify(reason: String) async -> Bool { await sheet.verify(reason: reason) }

  func verify(_ verification: PasskeyVerification) async -> Bool {
    // The card's first step was touched for exactly this request (page, site, kind, account): that touch is the yes.
    if let card = cards.takeApproval(verification) {
      card.approvalTaken()
      return true
    }
    guard let card = cards.take(verification) else { return await sheet.verify(verification) }
    // A request canceled during Touch ID (the page gave up, or Chromium canceled it) takes the card down with it.
    return await withTaskCancellationHandler {
      await card.askInCard(verification, sheet: sheet)
    } onCancel: {
      Task { @MainActor in card.cancelAsk() }
    }
  }
}

/// The passkey cards waiting for their request's Touch ID (`CardPasskeyVerifier`): each for one page, site and kind,
/// for a few seconds after the person's yes, until the store asks; then until the store answers.
@MainActor
final class PasskeyCardHandOffs {
  private struct Entry {
    weak var card: PasskeyModal?
    var rpID: String
    var browser: BrowserID
    var isCreate: Bool
    var at: Date
    var asked = false
  }
  private var entries: [Entry] = []
  /// First-step touches, each for one request (`PasskeyPreApprovals`), by the card that took it.
  let approvals = PasskeyPreApprovals()
  private var approvers: [UUID: Weak] = [:]
  private final class Weak { weak var card: PasskeyModal?; init(_ card: PasskeyModal) { self.card = card } }
  /// How long after the yes the store's question may come.
  static let window: TimeInterval = 15

  /// The card's first step was touched for this page's create or sign-in with `account`.
  func approve(_ card: PasskeyModal, rpID: String, browser: BrowserID, isCreate: Bool, account: String) {
    approvers[card.token] = Weak(card)
    approvals.approve(rpID: rpID, browser: browser, isCreate: isCreate, account: account, owner: card.token)
  }

  /// The card whose first-step touch answers this question, once (nil: none matches, or its card went). From then on
  /// the store's answer to that page is the card's.
  func takeApproval(_ verification: PasskeyVerification) -> PasskeyModal? {
    guard let owner = approvals.take(verification) else { return nil }
    guard let card = approvers.removeValue(forKey: owner)?.card, let browser = verification.browser else { return nil }
    entries.append(Entry(card: card, rpID: verification.rpID, browser: browser, isCreate: verification.isCreate, at: Date(),
                         asked: true))
    return card
  }

  func add(_ card: PasskeyModal, rpID: String, browser: BrowserID, isCreate: Bool) {
    remove(card)
    entries.append(Entry(card: card, rpID: rpID.lowercased(), browser: browser, isCreate: isCreate, at: Date()))
  }

  /// The card went, or left its Touch ID step: its hand-off and any first-step approval go with it.
  func remove(_ card: PasskeyModal) {
    entries.removeAll { $0.card == nil || $0.card === card }
    approvals.drop(owner: card.token)
    approvers[card.token] = nil
  }

  /// The card waiting for this question: the same page, site and kind, asked within the window. Never for a question
  /// from another page: a card only ever answers its own request.
  func take(_ verification: PasskeyVerification) -> PasskeyModal? {
    let now = Date()
    entries.removeAll { $0.card == nil || (!$0.asked && now.timeIntervalSince($0.at) > Self.window) }
    guard let browser = verification.browser,
          let index = entries.firstIndex(where: {
            !$0.asked && $0.browser == browser && $0.rpID == verification.rpID && $0.isCreate == verification.isCreate
          }) else { return nil }
    entries[index].asked = true
    return entries[index].card
  }

  /// The store answered a page: the card that asked for it shows how it went.
  func answered(rpID: String, browser: BrowserID?, status: PasskeyService.Status) {
    guard let browser, let index = entries.firstIndex(where: { $0.asked && $0.browser == browser && $0.rpID == rpID.lowercased() }) else {
      return
    }
    let card = entries.remove(at: index).card
    card?.storeAnswered(ok: status == .ok)
  }
}

/// E2E runs: no Touch ID prompt.
struct AllowingPasskeyVerifier: PasskeyVerifying {
  var canVerify: Bool { true }
  func verify(reason: String) async -> Bool { true }
}
