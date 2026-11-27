import AppKit

// The app icon picker's choices (moved out of AppIconPickerRow.swift): SwiftUI-free, so the AppKit twin
// (docs/app-ui.md) shares it.

/// Settings › General › Look's App icon choices, from the app (`AppIconController`): the Dew icon set's default and its
/// alternates, each a picture for Light mode and one for Dark mode.
public struct AppIconChoices {
  public struct Option: Identifiable {
    public let id: String
    public let title: String
    /// One short line under the title.
    public let detail: String
    public let light: NSImage?
    public let dark: NSImage?

    public init(id: String, title: String, detail: String, light: NSImage?, dark: NSImage?) {
      self.id = id
      self.title = title
      self.detail = detail
      self.light = light
      self.dark = dark
    }
  }

  public var options: [Option]
  /// The picked option's id.
  public var selected: () -> String
  public var select: (String) -> Void

  public init(options: [Option], selected: @escaping () -> String, select: @escaping (String) -> Void) {
    self.options = options
    self.selected = selected
    self.select = select
  }
}
