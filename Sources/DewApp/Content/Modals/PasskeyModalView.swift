import CoreImage
import CoreImage.CIFilterBuiltins
import DewCore
import SwiftUI

/// A site's passkey request with a phone (QR code) or a security key, shown as Dew's card over its page instead of
/// Chromium's dialog (Chromium patch 0029). The card follows the request's steps (`PasskeyCard`);
/// Chromium closing the request takes it down, after "Signed in" / "Passkey saved" for a moment when the page got its
/// passkey (`ModalPresenter.present`).
struct PasskeyModalView: View {
  /// How long "Signed in" / "Passkey saved" stays.
  static let doneDuration: Duration = .milliseconds(800)

  let request: any PasskeyRequest
  let onDismiss: () -> Void

  @Environment(Palette.self) private var palette
  @State private var state: PasskeyState
  @State private var succeeded: Bool
  @State private var pin = ""
  @State private var confirmation = ""
  @State private var localError: String?
  @State private var selected = 0
  @FocusState private var pinFocused: Bool
  /// A page's card that isn't the focused pane's (split view) leaves the keyboard in the page being typed in: the field
  /// takes it as it appears only with the keys (`modalTakesKeys`); a click into it still does.
  @Environment(\.modalTakesKeys) private var takesKeys

  init(request: any PasskeyRequest, onDismiss: @escaping () -> Void) {
    self.request = request
    self.onDismiss = onDismiss
    _state = State(initialValue: request.state)
    _succeeded = State(initialValue: request.didSucceed)
  }

  private var card: PasskeyCard { PasskeyCard.card(for: state, succeeded: succeeded) }

  private var rows: [PasskeyCard.Row] {
    switch card.content {
    case .accounts(let rows), .mechanisms(let rows): return rows
    default: return []
    }
  }

  private func perform(_ action: PasskeyAction) {
    request.perform(action)
    // Cancel ends the request: the card goes now (Chromium's close then finds it gone).
    if action == .cancel { onDismiss() }
  }

  /// The PIN fields' button: checked here first (a new PIN's length and confirmation), then given to the key.
  private func submitPIN() {
    guard !state.uiDisabled else { return }
    if card.content == .newPIN, let problem = PasskeyCard.newPINProblem(pin, confirmation: confirmation, minLength: state.pinMinLength) {
      localError = problem
      return
    }
    guard !pin.isEmpty else { return }
    let given = pin
    pin = ""
    confirmation = ""
    localError = nil
    request.enterPIN(given)
  }

  private var buttons: [ContentModalButton] {
    card.buttons.map { button in
      let role: ActionButtonStyle.Role = switch button.role {
      case .main: .mainAction
      case .secondary: .secondaryAction
      case .cancel: .cancelAction
      }
      return ContentModalButton(title: button.title, role: role, keyboardShortcuts: button.closes ? ["esc"] : [],
                                testID: "modal.passkey.button.\(button.title)") {
        if let action = button.action { perform(action) } else { submitPIN() }
      }
    }
  }

  var body: some View {
    let card = card
    let error = localError ?? card.error
    ContentModalCard(title: card.title, icon: .icon(card.icon), text: card.text, buttons: buttons,
                     contentSpacing: card.content == .none && error == nil ? nil : 12) {
      VStack(spacing: 8) {
        content(card.content)
        if let error {
          Text(error).font(.callout).foregroundStyle(Color.mildDanger)
            .multilineTextAlignment(.center)
            .accessibilityIdentifier("modal.passkey.error")
        }
      }
    }
    .modalKeyHandling(buttons)
    .background(ContentKeyMonitor { event in moveSelection(event) })
    .accessibilityIdentifier("modal.passkey")
    .accessibilityValue(succeeded ? "done" : state.step.rawValue)
    .e2eFrame(succeeded ? "modal.passkey.done" : "modal.passkey.step.\(state.step.rawValue)")
    .onAppear {
      request.onChange = { refresh() }
      refresh()
    }
  }

  @ViewBuilder
  private func content(_ content: PasskeyCard.Content) -> some View {
    switch content {
    case .none:
      EmptyView()
    case .qr(let text, let securityKey):
      VStack(spacing: 12) {
        PasskeyQRCode(text: text)
        if securityKey {
          // Secondary, not tertiary: readable on a dark card too (text at least 4.5:1, as the update card's inks).
          Label("Or insert your security key", systemImage: "key.horizontal")
            .font(.callout).foregroundStyle(.secondary)
        }
      }
    case .spinner:
      ProgressView().controlSize(.small)
    case .pinEntry:
      SecureField("PIN", text: $pin)
        .contentSpaciousTextField(inModal: true)
        .focused($pinFocused)
        .onSubmit(submitPIN)
        .onAppear { if takesKeys { pinFocused = true } }
        .accessibilityIdentifier("modal.passkey.pin")
    case .newPIN:
      VStack(spacing: 5) {
        SecureField("New PIN", text: $pin)
          .contentSpaciousTextField(inModal: true)
          .focused($pinFocused)
          .onSubmit(submitPIN)
          .accessibilityIdentifier("modal.passkey.pin")
        SecureField("Confirm PIN", text: $confirmation)
          .contentSpaciousTextField(inModal: true)
          .onSubmit(submitPIN)
          .accessibilityIdentifier("modal.passkey.pinConfirm")
      }
      .onAppear { if takesKeys { pinFocused = true } }
    case .accounts(let rows), .mechanisms(let rows):
      ScrollView {
        VStack(spacing: 4) {
          ForEach(Array(rows.enumerated()), id: \.offset) { index, row in rowView(row, index: index) }
        }
      }
      .frame(maxHeight: 200)
      .fixedSize(horizontal: false, vertical: rows.count <= 4)
    }
  }

  private func rowView(_ row: PasskeyCard.Row, index: Int) -> some View {
    let isSelected = index == selected
    return Button { perform(row.action) } label: {
      HStack(spacing: 10) {
        Image(systemName: row.icon).font(.system(size: 16)).foregroundStyle(palette.accent).frame(width: 22)
        VStack(alignment: .leading, spacing: 1) {
          Text(row.title).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
          if let subtitle = row.subtitle {
            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
          }
        }
        Spacer(minLength: 4)
        // The theme's accent, as the row's icon and the card's buttons (`.secondary` is its second colour: purple beside
        // a dark theme's orange).
        if isSelected { ContentKeyCapView(keyboardShortcut: "return", highlighted: false, size: 15, style: .primary) }
      }
      .padding(.vertical, 6)
      .padding(.horizontal, 8)
      .contentShape(Rectangle())
      .background(RoundedRectangle(cornerRadius: 8).fill(isSelected ? palette.accent.opacity(0.14) : Color.primary.opacity(0.04)))
    }
    .buttonStyle(.dewPlain)
    .disabled(state.uiDisabled)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier(rowID(row, index: index))
  }

  private func rowID(_ row: PasskeyCard.Row, index: Int) -> String {
    if case .mechanism = row.action { return "modal.passkey.mechanism.\(index)" }
    return "modal.passkey.account.\(index)"
  }

  private func refresh() {
    let previous = state.step
    state = request.state
    succeeded = request.didSucceed
    if state.step != previous {
      pin = ""
      confirmation = ""
      localError = nil
      selected = 0
    } else if state.pinError != .none {
      // The engine said why the PIN didn't work: its message, not the card's own.
      localError = nil
    }
  }

  /// ↑ / ↓ pick an account or a way, Return takes it (plain keys only, not while a text field has the keyboard).
  private func moveSelection(_ event: NSEvent) -> Bool {
    guard !rows.isEmpty, !state.uiDisabled, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
          !(event.window?.firstResponder is NSText) else { return false }
    switch event.keyCode {
    case 125: selected = min(selected + 1, rows.count - 1)
    case 126: selected = max(selected - 1, 0)
    case 36, 76: perform(rows[min(selected, rows.count - 1)].action)
    default: return false
    }
    return true
  }
}

/// The caBLE QR code a phone's camera scans (`FIDO:/…`), drawn sharp on white.
struct PasskeyQRCode: View {
  /// In a narrow pane's card (`modalCardRoom`), the code shrinks to fit the card's text column, its white margin kept:
  /// still square, its modules scaled whole (`.interpolation(.none)`).
  @Environment(\.modalCardRoom) private var cardRoom
  private static let fullSide: CGFloat = 168
  private static let padding: CGFloat = 10
  /// The card's own padding each side (`ContentModalCard`).
  private static let cardPadding: CGFloat = 20
  private var side: CGFloat {
    max(0, min(Self.fullSide, cardRoom - 2 * Self.cardPadding - 2 * Self.padding))
  }
  let text: String

  private var image: NSImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
    let rep = NSCIImageRep(ciImage: output)
    let image = NSImage(size: rep.size)
    image.addRepresentation(rep)
    return image
  }

  var body: some View {
    Group {
      if let image {
        Image(nsImage: image).interpolation(.none).resizable()
      } else {
        Color.clear
      }
    }
    .frame(width: side, height: side)
    .padding(Self.padding)
    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.black.opacity(0.07)))
    .accessibilityLabel("QR code for your phone")
    .accessibilityIdentifier("modal.passkey.qr")
  }
}
