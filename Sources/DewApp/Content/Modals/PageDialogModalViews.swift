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
  /// A page's card that isn't the focused pane's (split view) leaves the keyboard in the page being typed in: the field
  /// takes it as it appears only with the keys (`modalTakesKeys`); a click into it still does.
  @Environment(\.modalTakesKeys) private var takesKeys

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
            .onAppear { if takesKeys { fieldFocused = true } }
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
/// site name as the title, requested kinds listed with their icons. Kinds Chrome can grant once (location): Allow /
/// Don't allow and "Remember for this site" — off, the answer lasts this visit (an Allow is Chrome's "Allow this time",
/// a Don't allow asks again next time). Kinds it can't (notifications, clipboard): an Allow is the site's for good, so
/// the buttons say so — "Always allow" / "Not now" (asked again; Website settings › Never blocks the site).
struct PermissionModalView: View {
  let request: any PermissionRequest
  let onDismiss: () -> Void

  @State private var remember = false

  private var rows: [PromptCopy.Row] { PromptCopy.rows(for: request.kinds, pageURL: request.pageURL) }

  private var answers: PromptCopy.Answers { PromptCopy.permissionAnswers(canAllowOnce: request.canAllowOnce) }

  private func respond(allow: Bool) {
    request.respond(allow ? .allow : answers.refusal, remember: answers.remember(allow: allow, toggle: remember))
    onDismiss()
  }

  private var buttons: [ContentModalButton] {
    [ContentModalButton(title: answers.allowTitle, role: .mainAction) { respond(allow: true) },
     ContentModalButton(title: answers.refuseTitle, role: .cancelAction) { respond(allow: false) }]
  }

  var body: some View {
    ContentModalCard(title: PromptCopy.host(request.origin), icon: .icon(PromptCopy.permissionIcon(for: request.kinds)),
                     text: PromptCopy.permissionText(for: request.kinds), buttons: buttons, contentSpacing: 12) {
      PermissionRowsView(rows: rows, remember: answers.asksRemember ? $remember : nil)
    }
    .modalKeyHandling(buttons)
    .accessibilityIdentifier("modal.permission")
  }
}

/// `getDisplayMedia`/camera/microphone capture prompt — same shape as `PermissionModalView`. Camera and
/// microphone, as screen sharing: Allow / Don't allow and "Remember for this site" — off, the answer lasts this visit
/// (Chrome's "Allow this time": the page reads it as its permission — device names, a call's next request — until the
/// site's last page closes or goes elsewhere; a Don't allow asks again next time); on, the site keeps it (Allow, or
/// Never). On an engine that can't grant once, an Allow stays the site's, so the buttons say so — "Always allow" (on a
/// private page "Allow": it lasts as long as the page) / "Not now" (asked again next time; Website settings › Never
/// blocks the site). Screen sharing is asked every time; its "Remember" keeps the choice of what to share.
struct MediaCaptureModalView: View {
  let request: any MediaCaptureRequest
  let isPrivate: Bool
  let onDismiss: () -> Void

  @State private var remember = false

  private var rows: [PromptCopy.Row] { PromptCopy.rows(for: request.kinds) }
  private var isScreenShare: Bool { PromptCopy.isScreenShare(request.kinds) }

  private var answers: PromptCopy.Answers {
    PromptCopy.mediaAnswers(screenShare: isScreenShare, canAllowOnce: request.canAllowOnce, isPrivate: isPrivate)
  }

  private func respond(allow: Bool) {
    request.respond(allowed: allow ? request.kinds : [], remember: answers.remember(allow: allow, toggle: remember))
    onDismiss()
  }

  private var buttons: [ContentModalButton] {
    [ContentModalButton(title: answers.allowTitle, role: .mainAction) { respond(allow: true) },
     ContentModalButton(title: answers.refuseTitle, role: .cancelAction) { respond(allow: false) }]
  }

  /// What macOS keeps from Dew of this request, said under the list: an Allow then opens System Settings on that switch
  /// (`PermissionGuide`) and the site gets it once it's on. A needs-you card says it too.
  static func macOSNote(for request: any MediaCaptureRequest) -> String? {
    // The whole request's, not only what is asked here: an Allow leads to System Settings for a camera the site already
    // has, too (`MediaCaptureRequest.macOSTurnedOff`).
    let isScreenShare = PromptCopy.isScreenShare(request.kinds)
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
      PermissionRowsView(rows: rows, remember: answers.asksRemember ? $remember : nil, note: Self.macOSNote(for: request))
    }
    .modalKeyHandling(buttons)
    .accessibilityIdentifier("modal.mediaCapture")
  }
}

/// Shared row list + "Remember for this site" toggle (nil: none) for the two permission-shaped prompts.
struct PermissionRowsView: View {
  let rows: [PromptCopy.Row]
  let remember: Binding<Bool>?
  /// A caption under the list (what macOS keeps from Dew): in the rows' text column and their details' style, no icon.
  var note: String?
  /// Inside a card at a window's top right (the corner cards' climb): each row's words in that card's body ink
  /// at its 12 pt, their column on its title's (its 12 pt icon and 6 gap). Nil: the centred card's rows, as before.
  var bodyInk: Color? = nil

  private static let iconColumn: CGFloat = 20
  private static let iconGap: CGFloat = 8
  private var iconColumn: CGFloat { bodyInk == nil ? Self.iconColumn : 12 }
  private var iconGap: CGFloat { bodyInk == nil ? Self.iconGap : 6 }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(rows, id: \.label) { row in
        HStack(alignment: .top, spacing: iconGap) {
          ContentIconView(icon: row.icon)
            .font(bodyInk == nil ? nil : .system(size: 11))
            .frame(width: iconColumn, height: bodyInk == nil ? 18 : 15)
          VStack(alignment: .leading, spacing: 2) {
            Text(row.label)
              .font(bodyInk == nil ? .body : .system(size: 12))
              .foregroundStyle(bodyInk.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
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
          .padding(.leading, rows.isEmpty ? 0 : iconColumn + iconGap)
          .padding(.top, rows.isEmpty ? 0 : -4)
          .e2eFrame("modal.mediaCapture.macOSNote")
      }
      if let remember {
        Toggle("Remember for this site", isOn: remember)
          .toggleStyle(.checkbox)
          .font(.body)
          .padding(.top, rows.isEmpty ? 0 : 4)
          .e2eFrame("modal.permission.remember")
      }
    }
    // The card's width, from its left edge: one row and several line up the same (a lone row sized to itself was
    // centred under the sentence).
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
