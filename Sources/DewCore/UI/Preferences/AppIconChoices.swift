import AppKit

/// Dew's Dock icons: Dew's own and the icon set's alternates, by the id Settings' cards,
/// `dew settings app-icon` and the Mac's settings (`MachineSettings.appIconKey`) use. The app puts the pick on the Dock
/// (`AppIconController`); `CommandContext.appIcon` reads and changes it from here.
public enum AppIconChoice: String, CaseIterable, Sendable {
  case dew, luna, nebula, neptune, mars

  public var title: String {
    switch self {
    case .dew: return "Dew"
    case .luna: return "Luna"
    case .nebula: return "Nebula"
    case .neptune: return "Neptune"
    case .mars: return "Mars"
    }
  }

  public var detail: String {
    switch self {
    case .dew: return "Default"
    case .luna: return "Paper moon"
    case .nebula: return "Hexflame sun"
    case .neptune: return "Deep Sky sun"
    case .mars: return "Persimmon sun"
    }
  }
}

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
