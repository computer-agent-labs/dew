import AppKit
import DewCore

extension AppExtras {
  static var modals: (any ModalsExtras)? { object as? any ModalsExtras }
}

/// The command modals' private parts: Set Up with Dew's preview sheet and a new workspace's Magic Rename. Without them
/// (nil) the preview is a plain question card and a new workspace keeps the name typed.
@MainActor
protocol ModalsExtras: AnyObject {
  /// Set Up with Dew's preview sheet for `model`.
  func setupPreview(_ model: any SetupPreviewModal, app: AppState) -> NSView?
  /// A workspace just made from what was typed in Move to: Dew Agent names it, the title kept from then on.
  func magicRename(_ workspace: Workspace, app: AppState)
}
