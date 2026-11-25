import DewCore
import SwiftUI

/// Renders the UI-track modals presented through `ModalPresenter` (confirmations, page prompts). `.popup` is
/// rendered by `PopupModalContainer` (it hosts a live `BrowserHandle`), so it is a no-op here.
struct PromptModalView: View {
  let modal: ModalPresenter.Modal
  /// The main window's or a mini-window's (`AppEffects.modals(for:)`).
  let presenter: ModalPresenter

  var body: some View {
    switch modal {
    case .confirmation(let request):
      ConfirmationModalView(request: request)
    case .jsDialog(let request, let tabTitle):
      JSDialogModalView(request: request, tabTitle: tabTitle, onDismiss: dismiss)
    case .permission(let request, _):
      PermissionModalView(request: request, onDismiss: dismiss)
    case .mediaCapture(let request, _, let isPrivate):
      MediaCaptureModalView(request: request, isPrivate: isPrivate, onDismiss: dismiss)
    case .httpAuth(let request):
      HTTPAuthModalView(request: request, onDismiss: dismiss)
    case .externalProtocol(let request):
      ExternalProtocolModalView(request: request, onDismiss: dismiss)
    case .certificate(let request):
      CertificateModalView(request: request, onDismiss: dismiss)
    case .deviceChooser(let request):
      DeviceChooserModalView(request: request, onDismiss: dismiss)
    case .fileAccess(let question):
      FileAccessModalView(question: question, onDismiss: dismiss)
    case .passkey(let request):
      PasskeyModalView(request: request, onDismiss: dismiss)
        .id(ObjectIdentifier(request))
    case .popup:
      EmptyView()
    case .whatsNew(let card):
      WhatsNewModalView(card: card, reports: (NSApp.delegate as? AppDelegate)?.services?.backend?.reports, onDismiss: dismiss)
    case .agentPermission(let question):
      AgentPermissionModalView(question: question) { answer, everySite in
        (NSApp.delegate as? AppDelegate)?.agentPermissions?.answer(question, answer, everySite: everySite)
      }
      // Each question starts on this site, this session: what was picked for the last one (every site, always) never
      // carries to the next, which SwiftUI would otherwise keep in the same place.
      .id(question.id)
    case .agentSwitch(let question):
      AgentSwitchModalView(question: question) { allow in
        (NSApp.delegate as? AppDelegate)?.agentPermissions?.answer(question, allow: allow)
      }
    case .setupPreview:
      EmptyView()
    case .agentFiles(let question):
      AgentFileModalView(question: question) { allow in
        (NSApp.delegate as? AppDelegate)?.agentPermissions?.answer(question, allow: allow)
      }
    }
  }

  private func dismiss() { presenter.remove(id: modal.id) }
}

/// Floating action bar above the popup modal: done ·
/// pop-out · send to side, sliding up 40 pt with a 0.5 s ease-in-out on appear. The Lazy Search glass from macOS 26
/// (2026-10-29).
struct PopupActionBar: View {
  let onDone: () -> Void
  let onPopOut: () -> Void
  let onSendToSide: () -> Void

  @Environment(Palette.self) private var palette
  @State private var appeared = false

  static let height: CGFloat = 30
  /// 8 pt continuous, like Lazy Search's highlighted rows and its 28 pt mode chips: off the 14 pt one-line-bar rule,
  /// which on a 30 pt bar reads as a capsule (from 5 / 14 / 8 / 10 / 11 captures; it was 5 before
  /// the corner rules, 14 after).
  /// Its own literal, not `ShellGeometry.minimumCornerRadius`: the cards' floor may move without this bar.
  static let cornerRadius: CGFloat = 8

  var body: some View {
    ZStack {
      if LiquidGlass.isAvailable {
        PanelGlass(cornerRadius: Self.cornerRadius)
      } else {
        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous).fill(palette.background)
      }
      HStack(spacing: 0) {
        button(icon: "checkmark", help: "Mark pop-up as done", id: "popup.done", action: onDone)
        divider
        button(icon: "pip.exit", help: "Pop out to mini-window", id: "popup.popOut", action: onPopOut)
        divider
        button(icon: "rectangle.righthalf.inset.fill.arrow.right", help: "Open as side page", id: "popup.sendToSide", action: onSendToSide)
      }
      .frame(height: Self.height)
      .layoutPriority(1)
    }
    .fixedSize()
    .opacity(appeared ? 1 : 0)
    .offset(y: appeared ? 0 : 40)
    .animationWrapper(.easeInOut(duration: 0.5), value: appeared)
    .onAppear { appeared = true }
  }

  private var divider: some View {
    Divider().padding(.vertical, 5).opacity(0.5)
  }

  private func button(icon: String, help: String, id: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).frame(width: 25, height: 30)
    }
    .buttonStyle(TopBarButtonStyle())
    .dewToolTip(help, side: .above)
    .accessibilityLabel(help)
    .accessibilityIdentifier(id)
    .e2eFrame(id)
  }
}

// MARK: - Key handling

/// Confirmation/prompt cards trigger Return/Esc (and any other declared shortcut) through a window-level key
/// monitor, as `ContentModalActionButton` expects of its presenting view.
extension View {
  func modalKeyHandling(_ buttons: [ContentModalButton]) -> some View {
    background(ContentKeyMonitor { event in
      for button in buttons where !button.triggerShortcuts.isEmpty {
        if event.matches(keyCapTokens: button.triggerShortcuts) {
          button.action()
          return true
        }
      }
      return false
    })
  }
}
