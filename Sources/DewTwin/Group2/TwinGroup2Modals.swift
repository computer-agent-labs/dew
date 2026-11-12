import AppKit
import DewCore

/// Group 2's command modals (Modals/CommandModalLayer.swift's `CommandModalContent` cases), for the twin's modal layer:
/// archived workspaces, the report sheet, Your reports and the extension launcher.
@MainActor
enum TwinGroup2Modals {
  /// The view for `modal`, or nil when it isn't one of these.
  static func view(for modal: Modal, env: CommandEnvironment, app: AppState) -> NSView? {
    switch modal {
    case .archivedWorkspaces:
      return TwinArchivedWorkspaces(env: env, app: app)
    case .report(let request):
      return TwinReportSheet(env: env, app: app, request: request)
    case .reports(let number):
      return TwinReports(env: env, app: app, number: number)
    case .extensionLauncher:
      return TwinExtensionLauncher.view(env: env, app: app)
    default:
      return nil
    }
  }

  /// Where the layer puts one of these (nil: its own rule), given the layer's bounds, the top bar's height and the modal's
  /// top (`ModalLayout.topOffset`, plus the top bar when it adds it): the archived workspaces and the reports at their own
  /// width and height, centred; the send sheet in the room its window has (`TwinReportSheetRoom`).
  static func frame(for content: NSView, in bounds: CGRect, topBarHeight: CGFloat, top: CGFloat) -> CGRect? {
    if let sheet = content as? TwinReportSheet {
      return sheet.frame(in: bounds, topBarHeight: topBarHeight, top: top - topBarHeight)
    }
    guard content is TwinArchivedWorkspaces || content is TwinReports else { return nil }
    let size = content.fittingSize
    let width = min(size.width, bounds.width)
    return CGRect(x: ((bounds.width - width) / 2).rounded(), y: top, width: width, height: size.height)
  }
}

/// `.extensionLauncher` (Modals/Views/ExtensionLauncherModalView.swift's `ExtensionLauncherModalView`): the active
/// extensions, numbered, plus "See all other extensions" (⌥E), which opens the extensions side view.
@MainActor
enum TwinExtensionLauncher {
  static func view(env: CommandEnvironment, app: AppState) -> NSView {
    var options = env.activeExtensions.enumerated().map { index, ext -> TwinModalOption in
      let icon: IconSpec = ext.iconURL.map { .image($0, fallback: "puzzlepiece.extension.fill") } ?? .symbol("puzzlepiece.extension.fill")
      return TwinModalOption(title: ext.name, icon: icon, shortcutLabels: ["\(index + 1)"]) { env.toggleExtensionPopup(ext.id) }
    }
    options.append(TwinModalOption(title: "See all other extensions", icon: .symbol("puzzlepiece.extension.fill"),
                                   shortcutLabels: env.shortcuts.keycaps(for: .toggleExtensionsManager)) {
      env.run(.toggleExtensionsManager)
    })
    return TwinModalSearchList(env: env, app: app, placeholder: "Search active extensions", iconName: "star.fill", celebratingCompletion: false,
                               options: options)
  }
}
