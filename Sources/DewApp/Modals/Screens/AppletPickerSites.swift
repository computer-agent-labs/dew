import Foundation
import DewCore

// The applet picker's ranked sites (moved out of AppletPickerModalView.swift): SwiftUI-free, so the AppKit twin
// (docs/app-ui.md) shares it.

/// The user's sites for the picker, ranked once per history state: SwiftUI re-creates the view (and runs its `init`) on
/// every update of the modal layer, and ranking scans every history item.
@MainActor
enum AppletPickerSites {
  private static var cache: (key: Key, value: [AppletChoice])?
  /// Another account's data opens in this process: sites ranked from the last one's history go.
  static func forget() { cache = nil }
  private struct Key: Equatable {
    var count: Int
    var first: UUID?
    var last: UUID?
    var pinned: [URL]
  }

  static func ranked(history: [HistoryEntry], pinnedURLs: [URL]) -> [AppletChoice] {
    let key = Key(count: history.count, first: history.first?.id, last: history.last?.id, pinned: pinnedURLs)
    if let cache, cache.key == key { return cache.value }
    let value = AppletPicker.mostVisited(history: history, pinnedURLs: pinnedURLs, limit: AppletPicker.searchedSitesLimit)
    cache = (key, value)
    return value
  }
}
