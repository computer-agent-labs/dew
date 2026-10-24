import AppKit
import Foundation

/// Arc's `StorableSidebar.json` → workspaces: the profile's
/// Favorites become a "Favorites (Arc)" ⭐️ workspace of locked pages; each space becomes a workspace with its pinned
/// tabs locked and its unpinned tabs after them; folders keep their path (`BrowserImportApplier` makes the top one a
/// folder and the ones in it dividers); the last tab of a split view goes to the side; easels become their share URL.
///
/// Arc encodes Swift enums and dictionaries as alternating arrays (`[id, item, id, item…]`,
/// `{"custom": {"_0": {"directoryBasename": "Profile 1"}}}`); this parser walks the JSON loosely instead of decoding
/// into strict types so unknown item kinds are skipped rather than failing the whole import.
public enum ArcSidebarParser {
  struct Item {
    var id: String
    var title: String?
    var childrenIDs: [String]
    var data: [String: Any]
  }

  public static func workspaces(from data: Data, profileDirectoryName: String) -> [ImportedSessionWorkspace]? {
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let containers = (root["sidebar"] as? [String: Any])?["containers"] as? [Any],
          let container = containers.compactMap({ $0 as? [String: Any] }).first(where: { $0["spaces"] != nil && $0["items"] != nil })
    else { return nil }

    var items: [String: Item] = [:]
    for case let object as [String: Any] in container["items"] as? [Any] ?? [] {
      guard let id = object["id"] as? String else { continue }
      items[id] = Item(id: id, title: object["title"] as? String, childrenIDs: object["childrenIds"] as? [String] ?? [],
                       data: object["data"] as? [String: Any] ?? [:])
    }

    let topApps = container["topAppsContainerIDs"] as? [Any] ?? []
    var favoritesID: String?
    for index in stride(from: 0, to: topApps.count - 1, by: 2) where profileName(topApps[index]) == profileDirectoryName {
      favoritesID = topApps[index + 1] as? String
    }

    var result: [ImportedSessionWorkspace] = []
    if let favoritesID, let favorites = items[favoritesID] {
      let tabs = self.tabs(favorites, items: items, locked: true, prefix: nil)
      result.append(ImportedSessionWorkspace(title: "Favorites (Arc)", icon: "⭐️", tabs: tabs))
    }

    var spaceIndex = 0
    for case let space as [String: Any] in container["spaces"] as? [Any] ?? [] {
      guard profileName(space["profile"]) == profileDirectoryName else { continue }
      let containerIDs = space["containerIDs"] as? [Any] ?? []
      var pinnedID: String?, unpinnedID: String?
      for index in stride(from: 0, to: containerIDs.count - 1, by: 2) {
        switch containerIDs[index] as? String {
        case "pinned": pinnedID = containerIDs[index + 1] as? String
        case "unpinned": unpinnedID = containerIDs[index + 1] as? String
        default: break
        }
      }
      guard let pinned = pinnedID.flatMap({ items[$0] }), let unpinned = unpinnedID.flatMap({ items[$0] }) else { continue }
      spaceIndex += 1
      let tabs = self.tabs(pinned, items: items, locked: true, prefix: nil) + self.tabs(unpinned, items: items, locked: false, prefix: nil)
      let title = (space["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
      result.append(ImportedSessionWorkspace(title: title ?? "Arc Space \(spaceIndex)", icon: icon(space) ?? "\(spaceIndex).circle.fill", tabs: tabs))
    }
    return result
  }

  /// `{"default": {}}` → "Default"; `{"custom": {"_0": {"directoryBasename": "Profile 1"}}}` → "Profile 1".
  static func profileName(_ value: Any?) -> String? {
    guard let object = value as? [String: Any] else { return nil }
    if object["default"] != nil { return "Default" }
    guard let custom = object["custom"] as? [String: Any] else { return nil }
    let data = custom["_0"] as? [String: Any] ?? custom
    return data["directoryBasename"] as? String
  }

  /// A single emoji or an SF Symbol name (`customInfo.iconType.icon` / `emoji_v2`), else nil.
  static func icon(_ space: [String: Any]) -> String? {
    guard let iconType = (space["customInfo"] as? [String: Any])?["iconType"] as? [String: Any] else { return nil }
    let candidate = (iconType["icon"] as? String) ?? (iconType["emoji_v2"] as? String) ?? (iconType["emoji"] as? String)
    guard let candidate, !candidate.isEmpty else { return nil }
    if candidate.count == 1, candidate.unicodeScalars.contains(where: { $0.properties.isEmoji && ($0.properties.isEmojiPresentation || $0.value > 0x238C) }) {
      return candidate
    }
    return NSImage(systemSymbolName: candidate, accessibilityDescription: nil) != nil ? candidate : nil
  }

  static func tabs(_ item: Item, items: [String: Item], locked: Bool, prefix: String?) -> [ImportedSessionTab] {
    if let tab = item.data["tab"] as? [String: Any] {
      guard let urlString = tab["savedURL"] as? String, let url = URL(string: urlString) else { return [] }
      let savedTitle = tab["savedTitle"] as? String
      let overridden = item.title.flatMap { $0.isEmpty || $0 == savedTitle ? nil : $0 }
      return [ImportedSessionTab(url: url, title: savedTitle, overriddenTitle: overridden, locked: locked, folderPath: prefix)]
    }
    if let easel = item.data["easel"] as? [String: Any] {
      guard let easelID = easel["easelID"] as? String, let url = URL(string: "https://arc.net/e/\(easelID)") else { return [] }
      return [ImportedSessionTab(url: url, title: item.title ?? "Arc easel", overriddenTitle: item.title, locked: false, folderPath: prefix)]
    }
    let isContainer = item.data["itemContainer"] != nil
    let isSplit = item.data["splitView"] != nil
    guard isContainer || isSplit || item.data["list"] != nil else { return [] }
    // Containers (pinned/unpinned/favorites) don't add a level; folders (lists) and split views do when titled.
    let nextPrefix: String?
    if isContainer {
      nextPrefix = prefix
    } else {
      let components = [prefix, item.title].compactMap { $0?.isEmpty == false ? $0 : nil }
      nextPrefix = components.isEmpty ? nil : components.joined(separator: "/")
    }
    var children = item.childrenIDs.compactMap { items[$0] }.flatMap { tabs($0, items: items, locked: locked, prefix: nextPrefix) }
    // Tabs directly in this folder come before those of its sub-folders (one level of nesting in Dew).
    let direct = children.filter { $0.folderPath == nextPrefix }
    let nested = children.filter { $0.folderPath != nextPrefix }
    children = direct + nested
    if isSplit, children.count > 1 { children[children.count - 1].displayInSideView = true }
    return children
  }
}
