import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of ImportSystem (ImportSystem.swift): kept apart so the AppKit twin compiles the
// rest without SwiftUI.

extension ImportSystem {
  /// Key colour of the browser's icon, for the "Import from" button.
  func accent(for browser: ImportBrowser) -> Color? {
    guard case .image(let url, _) = icon(for: browser) else { return nil }
    return commands.imageCache.accentColor(for: url)
  }
}
