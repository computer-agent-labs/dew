import AppKit
import DewCore

// What the setup flow's suite (Testing/Suites/SetupFlowTests.swift) names from today's SetupBasicsPages.swift, which
// imports SwiftUI so the twin leaves it out: Search your way's tile room and the AI step's lines, declared until the
// twin's port of the setup screens brings them with its own tiles and AI column.

/// One choice among a few on Search your way (`SetupWideTile`): two to a row, a name never shrunk or cut.
enum SetupWideTile {
  static let spacing: CGFloat = 10
  static let width: CGFloat = (TwinSetupMetrics.columnWidth - spacing) / 2
  static let fontSize: CGFloat = 13.5
  /// The room for a name: the tile less its 14 pt inset, the 22 pt icon and its 10 pt gap, and 10 pt at its end.
  static let nameWidth = width - 14 - 22 - 10 - 10

  /// `title` fits a tile at its full size.
  static func fits(_ title: String) -> Bool {
    (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)]).width <= nameWidth
  }
}

/// The AI step's lines (SetupBasicsPages.swift's `AIColumn.groups`): what each of Settings › AI's groups does, in a line.
enum AIColumn {
  static let groups: [(symbol: String, title: String, detail: String)] = [
    ("bubble.left.and.text.bubble.right", "Dew Agent", "Ask questions or run tasks"),
    ("text.magnifyingglass", "Reading", "Previews, summaries, rewording"),
    ("folder", "Organizing", "Names and tidies your pages"),
  ]
}
