import Foundation

/// Dew's own pages besides New Page, drawn natively (`PaneCards`): never loaded in the engine, never sent to the network.
/// `dew://extensions` is something else: Chromium's own page under Dew's name (`EnginePages`).
public enum DewPage: String, CaseIterable, Sendable {
  /// The other browser's extensions from folders (developer mode's "Load unpacked"), to add one by one.
  case unpackedExtensions = "unpacked-extensions"
  /// The licences of what ships with Dew, and the currency rates' sources (`Acknowledgements`).
  case acknowledgements
  /// Find the Raccoon (`RaccoonGame`), the offline game the "No internet!" card opens: the whole page area in Main.
  case findTheRaccoon = "find-the-raccoon"

  public var url: URL { URL(string: "\(BrowserTab.internalScheme)://\(rawValue)")! }

  public var title: String {
    switch self {
    case .unpackedExtensions: return "From folders on your Mac"
    case .acknowledgements: return "Acknowledgements"
    case .findTheRaccoon: return "Find the Raccoon"
    }
  }

  /// The page `url` is (`dew://unpacked-extensions`, or SigmaOS's `sigma://` spelling); nil for any other address.
  public static func page(_ url: URL?) -> DewPage? {
    guard let url, BrowserTab.isInternal(url), let host = url.host()?.lowercased() else { return nil }
    return DewPage(rawValue: host)
  }
}
