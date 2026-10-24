import Foundation
import Observation

/// A folder of pages in a workspace's Main section. One level only: a folder inside a folder is a divider
/// (`PageDivider`), which splits the folder into sections without another indent.
///
/// A folder holds no pages itself: a page names its folder (`BrowserTab.folderID`), and the folder's pages stay in
/// `Workspace.tabs`, kept together there (`FolderLayout.normalize`). The folder shows where its first page is; an empty
/// one shows where it was last (`anchor`).
@MainActor
@Observable
public final class PageFolder: Identifiable, Hashable, CustomStringConvertible {
  public nonisolated let id: UUID

  public var name: String { didSet { if oldValue != name { touch() } } }
  /// An emoji or an SF Symbol name; nil: the folder symbol.
  public var icon: String? { didSet { if oldValue != icon { touch() } } }
  public var isCollapsed: Bool = false { didSet { if oldValue != isCollapsed { touch() } } }
  /// Top to bottom. Mutate through `insertDivider` / `removeDivider`.
  public private(set) var dividers: [PageDivider] = []
  /// Where the folder shows while it has no pages: before the page `anchor.before` (a Main page, or the first page of
  /// the folder it's in), else after `anchor.after`, else at the top of Main when it has only a `before` (nothing was
  /// above it), else at the end of Main. Kept up to date where it shows (`FolderLayout.normalize`), so a folder emptied
  /// by any means stays in its place.
  @ObservationIgnored public internal(set) var anchor = FolderAnchor() { didSet { if oldValue != anchor { touch() } } }

  @ObservationIgnored public internal(set) weak var workspace: Workspace?

  public nonisolated static let defaultName = "New Folder"
  public nonisolated static let defaultSymbol = "folder"

  public init(id: UUID = UUID(), name: String = PageFolder.defaultName, icon: String? = nil, isCollapsed: Bool = false) {
    self.id = id
    self.name = name
    self.icon = icon
    self.isCollapsed = isCollapsed
  }

  public nonisolated static func == (lhs: PageFolder, rhs: PageFolder) -> Bool { lhs === rhs }
  public nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
  public nonisolated var description: String { "Folder(\(id.uuidString.prefix(8)))" }

  func touch() { workspace?.library?.changeLog.touch(self) }

  /// The folder and each of its dividers (their order is written with them).
  func touchAll() {
    touch()
    for divider in dividers { divider.touch() }
  }

  public var displayName: String { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Self.defaultName : name }

  public func divider(withID id: UUID) -> PageDivider? { dividers.first { $0.id == id } }

  /// Inserts `divider` at `index` (clamped), or moves it there when it's already the folder's.
  public func insertDivider(_ divider: PageDivider, at index: Int) {
    if let existing = dividers.firstIndex(of: divider) { dividers.remove(at: existing) }
    dividers.insert(divider, at: min(max(0, index), dividers.count))
    divider.folder = self
    touchAll()
  }

  public func removeDivider(_ divider: PageDivider) {
    guard let index = dividers.firstIndex(of: divider) else { return }
    divider.touch()
    dividers.remove(at: index)
    if divider.folder === self { divider.folder = nil }
    touchAll()
  }

  /// Replaces the dividers without recording a change (session restore, a cloud session).
  public func restoreDividers(_ restored: [PageDivider]) {
    dividers = restored
    for divider in restored { divider.folder = self }
  }

  func setAnchor(_ new: FolderAnchor) { if anchor != new { anchor = new } }
}

/// A divider in a folder. The pages under it name it (`BrowserTab.dividerID`); it shows a dash, its icon and its name,
/// and collapses like a folder.
@MainActor
@Observable
public final class PageDivider: Identifiable, Hashable, CustomStringConvertible {
  public nonisolated let id: UUID

  /// May be empty: the divider then shows its icon and dashes only.
  public var name: String { didSet { if oldValue != name { touch() } } }
  /// An emoji or an SF Symbol name; nil: the divider symbol.
  public var icon: String? { didSet { if oldValue != icon { touch() } } }
  public var isCollapsed: Bool = false { didSet { if oldValue != isCollapsed { touch() } } }

  @ObservationIgnored public internal(set) weak var folder: PageFolder?

  public nonisolated static let defaultSymbol = "square.dashed"

  public init(id: UUID = UUID(), name: String = "", icon: String? = nil, isCollapsed: Bool = false) {
    self.id = id
    self.name = name
    self.icon = icon
    self.isCollapsed = isCollapsed
  }

  public nonisolated static func == (lhs: PageDivider, rhs: PageDivider) -> Bool { lhs === rhs }
  public nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
  public nonisolated var description: String { "Divider(\(id.uuidString.prefix(8)))" }

  func touch() { folder?.touch() }
}

/// Where a page sits among its workspace's folders: in folder `folderID`, under its divider `dividerID` (nil: the
/// folder's own pages, above its dividers).
public struct FolderMembership: Hashable, Sendable, CustomStringConvertible {
  public var folderID: UUID
  public var dividerID: UUID?

  public init(folderID: UUID, dividerID: UUID? = nil) {
    self.folderID = folderID
    self.dividerID = dividerID
  }

  public var description: String {
    "in \(folderID.uuidString.prefix(8))" + (dividerID.map { "/\($0.uuidString.prefix(8))" } ?? "")
  }
}

/// An empty folder's place (`PageFolder.anchor`): before page `before`, else after page `after`.
public struct FolderAnchor: Hashable, Sendable {
  public var before: UUID?
  public var after: UUID?
  public init(before: UUID? = nil, after: UUID? = nil) {
    self.before = before
    self.after = after
  }
}
