import AppKit
import DewCore
import SwiftUI

extension ExtensionsSystem {
  /// Docked popup for the right panel (show while `sidePopupExtensionID != nil`).
  func sidePopupView() -> some View { ExtensionSidePopupView(system: self) }
}

/// Embeds a `BrowserHandle`'s view (the engine keeps Chromium in sync with the frame).
struct ExtensionBrowserHost: NSViewRepresentable {
  let handle: any BrowserHandle

  func makeNSView(context: Context) -> NSView {
    let container = NSView()
    container.wantsLayer = true
    container.layer?.cornerRadius = 8
    container.layer?.masksToBounds = true
    attach(to: container)
    return container
  }

  func updateNSView(_ container: NSView, context: Context) {
    if handle.view.superview !== container { attach(to: container) }
  }

  private func attach(to container: NSView) {
    let view = handle.view
    view.removeFromSuperview()
    view.frame = container.bounds
    view.autoresizingMask = [.width, .height]
    container.addSubview(view)
    handle.setVisible(true)
    handle.focusContent()
  }

  static func dismantleNSView(_ container: NSView, coordinator: ()) {
    container.subviews.forEach { $0.removeFromSuperview() }
  }
}

/// Centered popup card (old `ModalView(style: .extension)`): send-to-side button, icon 30 + name, the popup page at
/// its content size (min 50×50), padding 20, radius 18. Positioned by itself (the modal layer gives it no offset).
struct ExtensionPopupCard: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: ExtensionsSystem
  let extensionID: String
  let windowSize: CGSize
  var topBarHeight: CGFloat = 0

  var body: some View {
    if let session = system.popup, session.extensionID == extensionID, let handle = session.handle {
      let size = session.contentSize
      VStack(spacing: 20) {
        ZStack(alignment: .topTrailing) {
          HStack(spacing: 12) {
            ExtensionPopupIcon(system: system, id: extensionID, size: 30)
            Text(system.model.info(extensionID)?.name ?? "")
              .font(.title.bold())
              .lineLimit(2)
              .frame(maxWidth: 220, alignment: .leading)
          }
          .frame(maxWidth: .infinity)
          if system.setSidePopupVisible != nil {
            Button { system.movePopup(to: .side) } label: {
              Image(systemName: "rectangle.rightthird.inset.fill").font(.title2).foregroundColor(.secondary)
            }
            .buttonStyle(.basic)
            .help("Send to side")
          }
        }
        ExtensionBrowserHost(handle: handle)
          .frame(width: size.width, height: size.height)
          .smoothCornerRadius(8)
      }
      .padding(.vertical, 20)
      .padding(.horizontal, 20)
      .frame(width: size.width + 40)
      .background(theme.background)
      .panelOverlay(showOverlay: true, cornerRadius: 18)
      .padding(.top, max(0, (windowSize.height - 24 - (size.height + 180)) / 2) + topBarHeight)
    }
  }
}

/// Right-panel popup (old side `ModalView`): "‹ Back" to the manager · name + icon · send-to-center; the page centred
/// at min(panel, content) size.
struct ExtensionSidePopupView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: ExtensionsSystem

  var body: some View {
    if let session = system.popup, session.placement == .side, let handle = session.handle {
      VStack(spacing: 0) {
        HStack {
          Button { system.closePopup(returnToManager: true) } label: {
            HStack(spacing: 4) {
              Image(systemName: "chevron.left")
              Text("Back")
            }
            .font(.body)
          }
          .buttonStyle(.basic)
          Spacer()
          HStack(spacing: 6) {
            Text(system.model.info(session.extensionID)?.name ?? "").lineLimit(2).multilineTextAlignment(.center)
            ExtensionPopupIcon(system: system, id: session.extensionID, size: 20)
          }
          .font(.title2.bold())
          Spacer()
          Button { system.movePopup(to: .center) } label: {
            Image(systemName: "rectangle.center.inset.fill").font(.title2).foregroundColor(.secondary)
          }
          .buttonStyle(.basic)
          .help("Send to center")
        }
        .padding(.vertical, 10)
        GeometryReader { proxy in
          ExtensionBrowserHost(handle: handle)
            .frame(width: min(proxy.size.width, session.contentSize.width), height: min(proxy.size.height, session.contentSize.height))
            .smoothCornerRadius(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
      }
      .padding(.vertical, 15)
      .padding(.horizontal, 20)
      .background(theme.background)
      .smoothCornerRadius(8)
    }
  }
}

/// Extension icon for popup headers (fallback `puzzlepiece.extension.fill` in the accent colour).
struct ExtensionPopupIcon: View {
  @Environment(Palette.self) private var palette: Palette?
  let system: ExtensionsSystem
  let id: String
  let size: CGFloat

  var body: some View {
    if let icon = system.icon(id) {
      Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit).frame(width: size, height: size)
    } else {
      Image(systemName: "puzzlepiece.extension.fill")
        .font(.system(size: size, weight: .semibold))
        .foregroundColor(CommandTheme(palette).accent)
    }
  }
}

/// "Install <name>" (old inline `ModalView` for Web Store installs, skinny 350).
struct ExtensionInstallPromptView: View {
  let system: ExtensionsSystem
  let name: String
  let icon: IconSpec

  var body: some View {
    let workspace = system.workspaceLabel(system.currentWorkspaceID)
    ModalDialogView(
      title: "Install \(name)", icon: icon, text: "This will install the extension from the Chrome Web Store.",
      buttons: [
        ModalButton(title: workspace.map { "Only add to \($0)" } ?? "Add to this workspace", style: .mainAction) { [system] in
          system.answerInstall(system.currentWorkspaceID.map { .workspace($0) } ?? .global)
        },
        ModalButton(title: "Add to all workspaces", style: .secondaryAction) { [system] in system.answerInstall(.global) },
        ModalButton(title: "Cancel", style: .cancelAction) { [system] in system.answerInstall(nil) },
      ])
  }
}
