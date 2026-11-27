/// The part of the setup preview (`SetupPreviewSpec`) an import row's data lands in (its badge marks it there). Apart
/// from the preview so the import flow and the AppKit twin (docs/app-ui.md) name it without SwiftUI.
public enum SetupImportTarget: Hashable, Sendable {
  case workspaces, lockedPages, applets, folders
}
