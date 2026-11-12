import AppKit
import DewCore

// The workspace icon picker's emoji catalogue and custom-icon store (moved out of WorkspaceViews.swift): SwiftUI-free, so
// the AppKit twin shares them.

extension AppState {
  /// A custom workspace icon: the image is copied into this launch's data folder, the open account's
  /// (`WorkspaceIconFiles`).
  func storeWorkspaceIcon(from url: URL, for workspace: Workspace) {
    let dir = WorkspaceIconFiles.directory(in: dataDirectory)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    // A name of its own each time: the icon cache keeps an image by its URL, so a new picture saved under the last one's
    // name kept showing the last one until a relaunch.
    let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
    let dest = dir.appendingPathComponent("\(workspace.id.uuidString)-\(UUID().uuidString.prefix(8)).\(ext)")
    guard (try? FileManager.default.copyItem(at: url, to: dest)) != nil else { return }
    let previous = workspace.iconURL
    actions.editWorkspace(workspace, iconURL: .some(dest))
    // The last picture this workspace saved here goes (not a file it was pointed at elsewhere).
    if let previous, previous.isFileURL, previous != dest,
       previous.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path,
       previous.lastPathComponent.hasPrefix(workspace.id.uuidString) {
      try? FileManager.default.removeItem(at: previous)
    }
  }
}


enum EmojiCatalog {
  struct Section { let title: String; let items: [String] }
  static let favorites = ["🐵", "💼", "📖", "💻", "💬", "📆", "🧬", "❤️", "✉️", "🧭", "🦄", "🎲", "📈", "✅", "📝", "👀", "🥑", "🧠", "🚀", "😇"]
  static let groupNames = ["Smileys & Emotion", "People & Body", "Component", "Animals & Nature", "Food & Drink",
                           "Travel & Places", "Activities", "Objects", "Symbols", "Flags"]
  nonisolated(unsafe) private static var cache: [(emoji: String, group: Int, keywords: String)]?

  static var all: [(emoji: String, group: Int, keywords: String)] {
    if let cache { return cache }
    guard let url = Bundle.main.url(forResource: "SidebarEmojis", withExtension: "tsv"),
          let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    let rows = text.split(separator: "\n").compactMap { line -> (String, Int, String)? in
      let parts = line.split(separator: "\t", maxSplits: 2).map(String.init)
      guard parts.count >= 2, let g = Int(parts[1]) else { return nil }
      return (parts[0], g, parts.count > 2 ? parts[2].lowercased() : "")
    }
    cache = rows
    return rows
  }

  /// Every emoji of `sections(matching:)` in one list, each once (the Favorites lead and aren't repeated in their groups).
  static func uniqueItems(matching query: String) -> [String] {
    var seen = Set<String>()
    return sections(matching: query).flatMap(\.items).filter { seen.insert($0).inserted }
  }

  static func sections(matching query: String) -> [Section] {
    let q = query.lowercased().trimmingCharacters(in: .whitespaces)
    if !q.isEmpty {
      return [Section(title: "Results", items: all.filter { $0.keywords.contains(q) }.map(\.emoji))]
    }
    var out = [Section(title: "Favorites", items: favorites)]
    let grouped = Dictionary(grouping: all, by: \.group)
    for (i, name) in groupNames.enumerated() where i != 2 {
      if let items = grouped[i] { out.append(Section(title: name, items: items.map(\.emoji))) }
    }
    return out
  }
}

