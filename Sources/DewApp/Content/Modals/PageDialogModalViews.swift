import DewCore
import SwiftUI

/// JS `alert`/`confirm`/`prompt`: "Got it!" alone for `alert`,
/// "Got it!"/"Cancel" for `confirm`, plus a text field (seeded with `defaultPrompt`) for `prompt`.
struct JSDialogModalView: View {
  let request: any JSDialogRequest
  let tabTitle: String?
  let onDismiss: () -> Void

  @State private var promptText: String

  init(request: any JSDialogRequest, tabTitle: String?, onDismiss: @escaping () -> Void) {
    self.request = request
    self.tabTitle = tabTitle
    self.onDismiss = onDismiss
    _promptText = State(initialValue: request.defaultPrompt)
  }

  private func respond(accept: Bool) {
    request.respond(accept: accept, text: request.kind == .prompt ? promptText : nil)
    onDismiss()
  }

  private var buttons: [ContentModalButton] {
    var result = [ContentModalButton(title: "Got it!", role: .mainAction) { respond(accept: true) }]
    if request.kind != .alert {
      result.append(ContentModalButton(title: "Cancel", role: .cancelAction) { respond(accept: false) })
    }
    return result
  }

  var body: some View {
    Group {
      if request.kind == .prompt {
        ContentModalCard(title: PromptCopy.alertTitle(tabTitle: tabTitle, origin: request.origin),
                         icon: .icon(PromptCopy.fallbackAlertIcon), text: request.message, buttons: buttons) {
          TextField("", text: $promptText)
            .textFieldStyle(.plain)
            .contentSpaciousTextField(inModal: true)
        }
      } else {
        ContentModalCard(title: PromptCopy.alertTitle(tabTitle: tabTitle, origin: request.origin),
                         icon: .icon(PromptCopy.fallbackAlertIcon), text: request.message, buttons: buttons)
      }
    }
    .modalKeyHandling(buttons)
    .accessibilityIdentifier("modal.jsDialog")
  }
}

/// `getUserMedia`/notification/etc. permission prompt (old notification-permission copy):
/// site name as the title, requested kinds listed with their icons, Allow / Don't allow, "Remember for this site".
struct PermissionModalView: View {
  let request: any PermissionRequest
  let onDismiss: () -> Void

  @State private var remember = false

  private var rows: [PromptCopy.Row] { PromptCopy.rows(for: request.kinds) }

  private func respond(_ decision: PermissionDecision) {
    request.respond(decision, remember: remember)
    onDismiss()
  }

  private var buttons: [ContentModalButton] {
    [ContentModalButton(title: "Allow", role: .mainAction) { respond(.allow) },
     ContentModalButton(title: "Don't allow", role: .cancelAction) { respond(.deny) }]
  }

  var body: some View {
    ContentModalCard(title: PromptCopy.host(request.origin), icon: .icon(PromptCopy.permissionIcon(for: request.kinds)),
                     text: PromptCopy.permissionText(for: request.kinds), buttons: buttons) {
      PermissionRowsView(rows: rows, remember: $remember)
    }
    .modalKeyHandling(buttons)
    .accessibilityIdentifier("modal.permission")
  }
}

/// `getDisplayMedia`/camera/microphone capture prompt — same shape as `PermissionModalView`.
struct MediaCaptureModalView: View {
  let request: any MediaCaptureRequest
  let onDismiss: () -> Void

  @State private var remember = false

  private var rows: [PromptCopy.Row] { PromptCopy.rows(for: request.kinds) }

  private func respond(allow: Bool) {
    request.respond(allowed: allow ? request.kinds : [], remember: remember)
    onDismiss()
  }

  private var buttons: [ContentModalButton] {
    [ContentModalButton(title: "Allow", role: .mainAction) { respond(allow: true) },
     ContentModalButton(title: "Don't allow", role: .cancelAction) { respond(allow: false) }]
  }

  var body: some View {
    ContentModalCard(title: PromptCopy.host(request.origin), icon: .icon(PromptCopy.mediaCaptureIcon(for: request.kinds)),
                     text: "This website would like to:", buttons: buttons) {
      PermissionRowsView(rows: rows, remember: $remember)
    }
    .modalKeyHandling(buttons)
    .accessibilityIdentifier("modal.mediaCapture")
  }
}

/// Shared row list + "Remember for this site" toggle for the two permission-shaped prompts.
private struct PermissionRowsView: View {
  let rows: [PromptCopy.Row]
  @Binding var remember: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(rows, id: \.label) { row in
        HStack(spacing: 8) {
          ContentIconView(icon: row.icon)
            .frame(width: 20)
          Text(row.label)
            .font(.body)
            .foregroundStyle(.secondary)
        }
      }
      Toggle("Remember for this site", isOn: $remember)
        .toggleStyle(.checkbox)
        .font(.body)
        .padding(.top, rows.isEmpty ? 0 : 4)
    }
  }
}
