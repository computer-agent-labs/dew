import DewCore
import SwiftUI

/// The favicon cache views read (`FaviconLoader`, DewCore): memory, the profile's disk cache, the network.
private struct FaviconLoaderKey: EnvironmentKey {
  static let defaultValue = FaviconLoader.shared
}

extension EnvironmentValues {
  var faviconLoader: FaviconLoader {
    get { self[FaviconLoaderKey.self] }
    set { self[FaviconLoaderKey.self] = newValue }
  }
}
