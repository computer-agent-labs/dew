import AppKit
import DewCore
import SwiftUI

/// `.saveCardDetails` ("Save password?"'s sibling): "Save card?" / "Update card?" with the card as lists show it (brand,
/// last four, expiry, name), an optional nickname, and "Save card" / "Not now". The number stays in the controller.
struct SaveCardModalView: View {
  let system: AutofillSystem?
  let tabID: UUID
  @State private var nickname: String?

  var body: some View {
    if let system, let pending = system.controller.pendingCardSaves[tabID] {
      let verb = pending.isUpdate ? "Update" : "Save"
      let name = Binding(get: { nickname ?? pending.card.nickname }, set: { nickname = $0 })
      ModalDialogView(
        title: "\(verb) card?",
        icon: .symbol("creditcard.fill"),
        text: pending.isUpdate ? "Update your saved card with the new details?"
                               : "Save this card to fill it in at checkout? Dew asks for Touch ID first. The security code is never saved.",
        buttons: [
          ModalButton(title: "\(verb) card", style: .mainAction) {
            system.confirmCardSave(tabID: tabID, nickname: name.wrappedValue)
            system.env?.modals.dismiss()
          },
          ModalButton(title: "Not now", style: .cancelAction) {
            system.dismissCardSave(tabID: tabID)
            system.env?.modals.dismiss()
          },
        ]) {
          VStack(spacing: 8) {
            CardFace(card: pending.card, nameOnCard: pending.secret.nameOnCard)
            CardTextField(placeholder: "Nickname (optional)", text: name)
          }
        }
    } else {
      Color.clear.frame(height: 1).onAppear { system?.env?.modals.dismiss() }
    }
  }
}

/// A card as Dew shows it without its number: brand, •••• last four, expiry, name.
struct CardFace: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let card: SavedCard
  var nameOnCard: String = ""

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "creditcard.fill").font(.system(size: 20)).foregroundColor(theme.accent)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: card.displayName).fontWeight(.semibold)
        let details = [nameOnCard, card.expiry.isEmpty ? "" : "Expires \(card.expiry)"].filter { !$0.isEmpty }.joined(separator: " · ")
        if !details.isEmpty { Text(verbatim: details).font(.caption).foregroundColor(.secondary) }
      }
      Spacer(minLength: 0)
    }
    .padding(10)
    .background(theme.background.highlighted(.low).opacity(0.7))
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
  }
}

struct CardTextField: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let placeholder: String
  @Binding var text: String
  var onSubmit: () -> Void = {}

  var body: some View {
    TextField(placeholder, text: $text)
      .textFieldStyle(.plain)
      .onSubmit(onSubmit)
      .passwordFieldChrome(theme)
  }
}

/// `.viewCardCredentials`: "Search cards" over the saved cards (brand •••• last four, nickname, expiry); a choice copies
/// the number or fills the main / side page's card form, after Touch ID; "Add a card…" last.
struct ViewCardsModalView: View {
  let system: AutofillSystem
  let action: CredentialsAction

  private var options: [ModalOption] {
    var options = system.controller.allCards().map { card in
      ModalOption(title: card.displayName, subtitle: card.summary.isEmpty ? action.rawValue : "\(card.summary) · \(action.rawValue)",
                  icon: .symbol("creditcard.fill")) {
        switch action {
        case .copy:
          system.copyNumber(card)
        case .fillPrimary, .fillSecondary:
          guard let passwords = system.passwords else { return }
          let tabID = action == .fillPrimary ? passwords.context.primaryTabID : passwords.context.secondaryTabID
          guard let tabID else { return }
          system.fill(card, tabID: tabID)
        }
      }
    }
    options.append(ModalOption(title: "Add a card…", subtitle: "Saved on this Mac, filled after Touch ID", icon: .symbol("plus.circle.fill")) {
      Task { @MainActor in system.env?.modals.present(.addNewCreditCard, keyboardShortcut: false) }
    })
    return options
  }

  var body: some View {
    let _ = system.controller.revision
    ModalSearchList(placeholder: "Search cards", initialText: nil, iconName: "magnifyingglass", celebratingCompletion: false, primary: action != .fillSecondary,
                    options: options)
  }
}

/// `.addNewCreditCard`: number, name on card, expiry, nickname. Saved on this Mac; the security code isn't asked.
struct AddCardModalView: View {
  let system: AutofillSystem?
  @State private var number = ""
  @State private var name = ""
  @State private var expiry = ""
  @State private var nickname = ""
  @State private var error: String?

  /// "MM/YY", "MM / YYYY", "MMYY" → (month, year).
  static func parseExpiry(_ text: String) -> (month: Int, year: Int)? {
    let parts = text.split(whereSeparator: { !$0.isNumber }).map(String.init)
    let digits = text.filter(\.isNumber)
    let month: Int?, year: Int?
    if parts.count >= 2 { month = Int(parts[0]); year = Int(parts[1]) }
    else if digits.count == 4 || digits.count == 6 { month = Int(digits.prefix(2)); year = Int(digits.dropFirst(2)) }
    else { return nil }
    guard let month, let year, (1...12).contains(month), (0...99).contains(year) || (2000...2100).contains(year) else { return nil }
    return (month, SavedCard.fullYear(year))
  }

  private func save() {
    guard let system else { return }
    let secret = CardSecret(number: number, nameOnCard: name)
    guard CardNumber.isValid(secret.number) else { error = "Check the card number"; return }
    let parsed = expiry.trimmingCharacters(in: .whitespaces).isEmpty ? (month: 0, year: 0) : Self.parseExpiry(expiry)
    guard let parsed else { error = "Expiry as MM/YY"; return }
    let card = SavedCard(number: secret.number, nickname: nickname, expMonth: parsed.month, expYear: parsed.year)
    if let failure = system.save(card, secret: secret) { error = failure; return }
    system.passwords?.context.showToast(ToastRequest(title: "Card saved", subtitle: card.displayName, icon: "creditcard.fill", sentiment: .positive))
    system.env?.modals.dismiss()
  }

  var body: some View {
    ModalDialogView(
      title: "Add a card",
      icon: .symbol("creditcard.fill"),
      text: "Dew fills it in at checkout after Touch ID. It stays on this Mac, and the security code is never saved.",
      buttons: [
        ModalButton(title: "Save card", style: .mainAction) { save() },
        ModalButton(title: "Cancel", style: .cancelAction) { system?.env?.modals.dismiss() },
      ]) {
        VStack(spacing: 6) {
          CardTextField(placeholder: "Card number", text: $number, onSubmit: save)
          CardTextField(placeholder: "Name on card", text: $name, onSubmit: save)
          HStack(spacing: 6) {
            CardTextField(placeholder: "MM/YY", text: $expiry, onSubmit: save)
            CardTextField(placeholder: "Nickname (optional)", text: $nickname, onSubmit: save)
          }
          if let error { Text(error).font(.caption).foregroundColor(.mildDanger) }
        }
      }
  }
}
