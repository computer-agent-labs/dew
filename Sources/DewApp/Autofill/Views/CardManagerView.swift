import AppKit
import DewCore
import SwiftUI

/// Settings › Passwords & AutoFill › Cards: locked until Touch ID / the device password (as the passwords are), then
/// the saved cards (brand •••• last four, nickname, expiry) and a card's details — number, name on card, expiry,
/// nickname — with Edit / Save / Cancel and Delete (→ "Delete permanently"), "+" for a new one.
struct CardManagerView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: AutofillSystem

  @State private var locked = true
  @State private var authenticating = false
  @State private var selection: UUID?
  @State private var creating = false
  @State private var detailID = UUID()

  private var all: [SavedCard] {
    _ = system.controller.revision
    return system.controller.allCards()
  }

  var body: some View {
    VStack {
      if locked { lockView } else { manager }
    }
    .frame(minHeight: 300, maxHeight: .infinity)
    .task { if locked { await unlock() } }
  }

  private func unlock() async {
    guard !authenticating, let passwords = system.passwords else { return }
    authenticating = true
    defer { authenticating = false }
    if await passwords.authenticator.authenticate(reason: "access your saved cards") {
      system.controller.storeDidChange()
      locked = false
    }
  }

  private var lockView: some View {
    VStack(spacing: 25) {
      IconGlyph(icon: .symbol("creditcard.fill"), color: theme.background, font: .system(size: 26), size: 48)
        .frame(width: 48, height: 48)
        .background(theme.accent)
        .smoothCornerRadius(8)
      VStack(spacing: 7) {
        Text("Cards are locked").fontWeight(.medium)
        Text("Authorize access with Touch ID or your password to manage cards saved in Dew.")
          .foregroundColor(.secondary)
          .multilineTextAlignment(.center)
      }
      Button("Unlock") { Task { await unlock() } }
        .buttonStyle(ActionButtonStyle(.mainAction))
        .disabled(authenticating)
        .frame(height: 55)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.background)
    .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.cardRadius, style: .continuous))
  }

  private var manager: some View {
    VStack(spacing: 6) {
      HStack(spacing: 6) {
        Text("Filled at checkout after Touch ID. On this Mac only; security codes are never saved.")
          .font(.caption)
          .foregroundColor(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.leading, 4)
        Button {
          creating = true
          selection = nil
          detailID = UUID()
        } label: {
          Image(systemName: "plus").frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.standard(color: theme.background.highlighted(.low), foregroundColor: .secondary, horizontalPadding: 0, verticalPadding: 0,
                               fillContainer: true))
        .frame(width: 32, height: 32)
        .smoothCornerRadius(5)
        .dewToolTip("New card")
      }

      HStack(alignment: .top, spacing: 0) {
        ScrollView(showsIndicators: false) {
          LazyVStack(alignment: .leading, spacing: 3, pinnedViews: .sectionHeaders) {
            Section {
              if all.isEmpty {
                Text("No saved cards yet. Dew offers to save one when you pay with a card, or add one with +.")
                  .foregroundColor(.secondary)
                  .padding(10)
              }
              ForEach(Array(all.enumerated()), id: \.element.id) { index, card in
                Button {
                  creating = false
                  selection = selection == card.id ? nil : card.id
                  detailID = UUID()
                } label: {
                  CardRow(card: card, isSelected: selection == card.id && !creating)
                }
                .buttonStyle(.dewPlain)
                .e2eFrame("autofill.card.row.\(index)")
              }
            } header: {
              Text("Saved cards")
                .font(.title3.weight(.semibold))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.background.highlighted(.low).smoothCornerRadius(8))
                .padding(.top, 10)
            }
          }
          .frame(maxWidth: .infinity)
        }

        if creating || selection != nil {
          CardDetailView(system: system, original: creating ? nil : all.first { $0.id == selection }) { saved in
            creating = false
            selection = saved?.id
            detailID = UUID()
          }
          .id(detailID)
          .e2eFrame("autofill.card.detail")
          .frame(width: 400)
          .padding(.leading, 10)
          .padding(.vertical, 10)
          .transition(.move(edge: .trailing).combined(with: .opacity))
        }
      }
      .padding(.horizontal, 10)
      .background(theme.background.highlighted(.low).opacity(0.5))
      .smoothCornerRadius(SettingsMetrics.cardRadius)
      .animationWrapper(.slowSmooth, value: selection == nil && !creating)
      .onChange(of: system.controller.revision) { _, _ in
        if let selected = selection, !all.contains(where: { $0.id == selected }) { selection = nil }
      }
    }
  }
}

struct CardRow: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let card: SavedCard
  let isSelected: Bool
  @State private var hovered = false

  var body: some View {
    HStack(spacing: 10) {
      IconGlyph(icon: .symbol("creditcard.fill"), color: .secondary, size: 20)
        .frame(width: 20, height: 20)
      VStack(alignment: .leading, spacing: 0) {
        Text(verbatim: card.displayName).font(.body.weight(.medium)).lineLimit(1)
        if !card.summary.isEmpty { Text(verbatim: card.summary).font(.caption).foregroundColor(.secondary).lineLimit(1) }
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.accent.opacity((isSelected ? 1 : hovered ? 0.6 : 0) * 0.4))
    .contentShape(Rectangle())
    .smoothCornerRadius(6)
    .cmdHover { hovered = $0 }
  }
}

/// One card (the tab is unlocked, so its number is read): •••• last four until Edit, copy buttons, the expiry and
/// nickname; Delete asks again.
struct CardDetailView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: AutofillSystem
  let original: SavedCard?
  let onSaved: (SavedCard?) -> Void

  @State private var editing: Bool
  @State private var number: String
  @State private var name: String
  @State private var expiry: String
  @State private var nickname: String
  @State private var status: String?
  @State private var deleteIntention = false

  init(system: AutofillSystem, original: SavedCard?, onSaved: @escaping (SavedCard?) -> Void) {
    self.system = system
    self.original = original
    self.onSaved = onSaved
    let secret = original.flatMap { try? system.controller.store.cardSecret(id: $0.id) }
    _editing = State(initialValue: original == nil)
    _number = State(initialValue: secret?.number ?? "")
    _name = State(initialValue: secret?.nameOnCard ?? "")
    _expiry = State(initialValue: original?.expiry ?? "")
    _nickname = State(initialValue: original?.nickname ?? "")
  }

  private var preview: SavedCard { SavedCard(id: original?.id ?? UUID(), number: number, nickname: nickname) }

  private func save() {
    guard editing else { editing = true; return }
    let secret = CardSecret(number: number, nameOnCard: name)
    guard CardNumber.isValid(secret.number) else { flash("Check the card number"); return }
    let parsed = expiry.trimmingCharacters(in: .whitespaces).isEmpty ? (month: 0, year: 0) : AddCardModalView.parseExpiry(expiry)
    guard let parsed else { flash("Expiry as MM/YY"); return }
    let card = SavedCard(id: original?.id ?? UUID(), number: secret.number, nickname: nickname, expMonth: parsed.month, expYear: parsed.year)
    if let error = system.save(card, secret: secret) { flash(error); return }
    editing = false
    onSaved(card)
  }

  private func flash(_ text: String) {
    status = text
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(1.5))
      if status == text { status = nil }
    }
  }

  private func copy(_ value: String, _ what: String) {
    guard let context = system.passwords?.context else { return }
    context.copySecretToPasteboard(value)
    context.showToast(ToastRequest(title: "\(what) copied!", icon: "clipboard.fill", importance: .critical))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        IconGlyph(icon: .symbol("creditcard.fill"), color: theme.accent, font: .system(size: 20), size: 30)
          .frame(width: 30, height: 30)
        Text(number.isEmpty ? "New card" : preview.displayName).font(.headline).lineLimit(1)
      }
      .frame(height: 32)
      .padding(.bottom, 4)

      VStack(alignment: .leading, spacing: 6) {
        field("Number", icon: "creditcard", placeholder: "card number", text: $number, masked: true)
        field("Name on card", icon: "person.fill", placeholder: "name on card", text: $name)
        HStack(spacing: 6) {
          field("Expiry", icon: "calendar", placeholder: "MM/YY", text: $expiry)
          field("Nickname", icon: nil, placeholder: "nickname (optional)", text: $nickname)
        }
      }

      if let status { Text(status).foregroundColor(.mildDanger) }
      Spacer(minLength: 0)

      VStack(alignment: .leading, spacing: 3) {
        Text("⚠️ Deleting a card can not be reverted.")
          .foregroundColor(.secondary.opacity(0.7))
          .font(.caption)
          .opacity(deleteIntention ? 1 : 0)
        HStack {
          if editing {
            if let original {
              Button(deleteIntention ? "Delete permanently" : "Delete") {
                if deleteIntention {
                  system.delete(original)
                  onSaved(nil)
                } else {
                  deleteIntention = true
                }
              }
              .buttonStyle(.simple(.mildDanger))
            }
            Spacer()
            Button("Cancel") {
              deleteIntention = false
              if original == nil { onSaved(nil) } else { onSaved(original) }
            }
            .buttonStyle(.simple(Color.secondary))
          }
          Button(editing ? "Save" : "Edit", action: save)
            .buttonStyle(.simple(theme.accent))
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
    .padding(20)
    .background(theme.background)
    .panelOverlay(showShadow: true, showOverlay: true)
    .animationWrapper(.fastSnap, value: status)
    .animationWrapper(.fastSnap, value: editing)
  }

  @ViewBuilder
  private func field(_ title: String, icon: String?, placeholder: String, text: Binding<String>, masked: Bool = false) -> some View {
    if editing || !text.wrappedValue.isEmpty {
      HStack {
        if let icon {
          Image(systemName: icon).foregroundColor(.secondary.opacity(0.7)).frame(width: 20).dewToolTip(title, side: .leading)
        }
        HStack(spacing: 4) {
          Group {
            if editing {
              TextField(placeholder, text: text)
            } else if masked {
              Text(verbatim: "•••• •••• •••• \(String(text.wrappedValue.suffix(4)))").frame(maxWidth: .infinity, alignment: .leading)
            } else {
              Text(verbatim: text.wrappedValue).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
          }
          .textFieldStyle(.plain)
          // The icon names the field; one without an icon (the nickname) says its name itself.
          .dewToolTip(icon == nil ? [DewToolTip(title)] : [], side: .leading)
          .accessibilityHint(Text(verbatim: title))
          if !editing, !text.wrappedValue.isEmpty {
            Button { copy(text.wrappedValue, title) } label: { Image(systemName: "doc.on.doc") }
              .buttonStyle(.basic)
              .dewToolTip("Copy \(title.lowercased())")
          }
        }
        .passwordFieldChrome(theme)
      }
    }
  }
}
