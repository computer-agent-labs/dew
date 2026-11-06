import DewCore
import SwiftUI

/// JS `alert`/`confirm`/`prompt`: "Got it!" alone for `alert`,
/// "Got it!"/"Cancel" for `confirm`, plus a text field (seeded with `defaultPrompt`) for `prompt`.
struct JSDialogModalView: View {
  let request: any JSDialogRequest
  let tabTitle: String?
  let onDismiss: () -> Void

  @State private var promptText: String
  /// prompt()'s field takes the keys, not the page under the card.
  @FocusState private var fieldFocused: Bool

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
            .focused($fieldFocused)
            .onAppear { fieldFocused = true }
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
                     text: PromptCopy.permissionText(for: request.kinds), buttons: buttons, contentSpacing: 12) {
      PermissionRowsView(rows: rows, remember: $remember)
    }
    .modalKeyHandling(buttons)
    .accessibilityIdentifier("modal.permission")
  }
}

/// `getDisplayMedia`/camera/microphone capture prompt — same shape as `PermissionModalView`. Camera and
/// microphone: an Allow stays the site's (what pages read as their permission: device names, a call's next request), so
/// the buttons say so — "Always allow" (on a private page "Allow": it lasts as long as the page) / "Not now" (asked again
/// next time; Website settings › Never blocks the site). Screen sharing is asked every time.
struct MediaCaptureModalView: View {
  let request: any MediaCaptureRequest
  let isPrivate: Bool
  let onDismiss: () -> Void

  @State private var remember = false

  private var rows: [PromptCopy.Row] { PromptCopy.rows(for: request.kinds) }
  private var isScreenShare: Bool { PromptCopy.isScreenShare(request.kinds) }

  private func respond(allow: Bool) {
    request.respond(allowed: allow ? request.kinds : [], remember: isScreenShare && remember)
    onDismiss()
  }

  private var buttons: [ContentModalButton] {
    if isScreenShare {
      return [ContentModalButton(title: "Allow", role: .mainAction) { respond(allow: true) },
              ContentModalButton(title: "Don't allow", role: .cancelAction) { respond(allow: false) }]
    }
    return [ContentModalButton(title: isPrivate ? "Allow" : "Always allow", role: .mainAction) { respond(allow: true) },
            ContentModalButton(title: "Not now", role: .cancelAction) { respond(allow: false) }]
  }

  /// What macOS keeps from Dew of this request, said under the list: an Allow then opens System Settings on that switch
  /// (`PermissionGuide`) and the site gets it once it's on.
  private var macOSNote: String? {
    // The whole request's, not only what is asked here: an Allow leads to System Settings for a camera the site already
    // has, too (`MediaCaptureRequest.macOSTurnedOff`).
    let kinds = request.kinds
    let turnedOff = request.macOSTurnedOff
    let camera = turnedOff.contains(.camera) || kinds.contains(.camera) && SystemPermission.camera.status() == .denied
    let microphone = turnedOff.contains(.microphone) || kinds.contains(.microphone) && SystemPermission.microphone.status() == .denied
    switch (camera, microphone) {
    case (true, true): return "Camera and microphone are off for Dew in System Settings."
    case (true, false): return "Camera is off for Dew in System Settings."
    case (false, true): return "Microphone is off for Dew in System Settings."
    default: break
    }
    if isScreenShare, SystemPermission.screenRecording.status() != .granted { return "Screen Recording is off for Dew in System Settings." }
    return nil
  }


  var body: some View {
    ContentModalCard(title: PromptCopy.host(request.origin), icon: .icon(PromptCopy.mediaCaptureIcon(for: request.kinds)),
                     text: "This website would like to:", buttons: buttons, contentSpacing: 12) {
      PermissionRowsView(rows: rows, remember: isScreenShare ? $remember : nil, note: macOSNote)
    }
    .modalKeyHandling(buttons)
    .accessibilityIdentifier("modal.mediaCapture")
  }
}

/// Shared row list + "Remember for this site" toggle (nil: none) for the two permission-shaped prompts.
private struct PermissionRowsView: View {
  let rows: [PromptCopy.Row]
  let remember: Binding<Bool>?
  /// A caption under the list (what macOS keeps from Dew): in the rows' text column and their details' style, no icon.
  var note: String?

  private static let iconColumn: CGFloat = 20
  private static let iconGap: CGFloat = 8

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(rows, id: \.label) { row in
        HStack(alignment: .top, spacing: Self.iconGap) {
          ContentIconView(icon: row.icon)
            .frame(width: Self.iconColumn, height: 18)
          VStack(alignment: .leading, spacing: 2) {
            Text(row.label)
              .font(.body)
              .foregroundStyle(.secondary)
            if let detail = row.detail {
              Text(detail)
                .font(.callout)
                .foregroundStyle(.tertiary)
            }
          }
          .fixedSize(horizontal: false, vertical: true)
        }
      }
      if let note {
        Text(note)
          .font(.callout)
          .foregroundStyle(.tertiary)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.leading, rows.isEmpty ? 0 : Self.iconColumn + Self.iconGap)
          .padding(.top, rows.isEmpty ? 0 : -4)
          .e2eFrame("modal.mediaCapture.macOSNote")
      }
      if let remember {
        Toggle("Remember for this site", isOn: remember)
          .toggleStyle(.checkbox)
          .font(.body)
          .padding(.top, rows.isEmpty ? 0 : 4)
      }
    }
    // The card's width, from its left edge: one row and several line up the same (a lone row sized to itself was
    // centred under the sentence).
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
