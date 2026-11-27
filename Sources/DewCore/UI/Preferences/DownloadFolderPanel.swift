import AppKit

// The download folder chooser (moved out of AdvancedPreferencesView.swift): SwiftUI-free, so the AppKit twin
// (docs/app-ui.md) shares it.

/// A folder chooser that opens on the current download folder.
public enum DownloadFolderPanel {
  @MainActor
  public static func make(message: String, directory: URL?) -> NSOpenPanel {
    let panel = NSOpenPanel()
    panel.message = message
    panel.prompt = "Select"
    panel.showsResizeIndicator = false
    panel.showsHiddenFiles = false
    panel.showsToolbarButton = false
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.directoryURL = directory ?? Preferences.defaultDownloadsFolder
    panel.canCreateDirectories = true
    panel.isFloatingPanel = true
    return panel
  }
}
