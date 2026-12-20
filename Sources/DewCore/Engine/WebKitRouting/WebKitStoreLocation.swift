import Foundation

/// Where a persistent profile's WebKit store lives.
///
/// WebKit keeps an identifier store (`WKWebsiteDataStore(forIdentifier:)`) in
/// `~/Library/WebKit/<bundle id>/WebsiteDataStore/<id>`, where any app the person runs can read its cookies. An app
/// group's container is a folder macOS keeps other apps out of (macOS 15 and later: refused, or asked first on 15),
/// and only for an app whose signature claims the group with its own team's prefix. So when the app claims a group
/// named for its bundle id, each store is made from a folder in that container instead (WebKit's
/// `initWithDirectory:`, macOS 15.2 and later), and an existing store moves there once, by a rename, before its first
/// use in a run. Otherwise (an ad hoc build, WebKit without the call, a container it can't write) stores stay where
/// WebKit keeps them.
public struct WebKitStoreLocation: Equatable, Sendable {
  /// The folder each store is made in (`<root>/<id>`), or nil: identifier stores, in WebKit's own place.
  public let root: URL?
  /// WebKit's own place for identifier stores: `~/Library/WebKit/<bundle id>/WebsiteDataStore`.
  public let identifierRoot: URL

  public init(root: URL?, identifierRoot: URL) {
    self.root = root
    self.identifierRoot = identifierRoot
  }

  /// WebKit's place for an app's identifier stores, in the user's `library` folder.
  public static func identifierRoot(library: URL, bundleID: String) -> URL {
    library.appendingPathComponent("WebKit/\(bundleID)/WebsiteDataStore", isDirectory: true)
  }

  /// Why the stores are where they are, for the log.
  public enum Choice: Equatable, Sendable {
    case group(String)
    /// This WebKit has no folder stores (macOS 15.0 and 15.1).
    case noFolderStores
    /// The app's signature claims no group named for it (ad hoc and outside builds).
    case noGroup
    /// macOS gave no folder for the group.
    case noContainer(String)
    /// The container can't be written (a claim macOS doesn't accept leaves WebKit's store in memory only, silently).
    case notWritable(String)
  }

  /// The group of `claimedGroups` the stores go in: the one named for the app (`<team>.<bundle id>`).
  public static func group(claimedGroups: [String], bundleID: String) -> String? {
    claimedGroups.first { $0.hasSuffix("." + bundleID) && $0.count > bundleID.count + 1 }
  }

  /// Picks the folder: the claimed group's container's `WebKit` folder when this WebKit makes folder stores and a
  /// write there works, else nil (identifier stores).
  public static func chooseRoot(folderStores: Bool, group: String?, container: (String) -> URL?,
                                canWrite: (URL) -> Bool) -> (root: URL?, choice: Choice) {
    guard folderStores else { return (nil, .noFolderStores) }
    guard let group else { return (nil, .noGroup) }
    guard let container = container(group) else { return (nil, .noContainer(group)) }
    let root = container.appendingPathComponent("WebKit", isDirectory: true)
    guard canWrite(root) else { return (nil, .notWritable(group)) }
    return (root, .group(group))
  }

  /// Whether a file can be made, read back and removed in `folder` (made if missing).
  public static func canWrite(_ folder: URL, fileManager: FileManager = .default) -> Bool {
    let probe = folder.appendingPathComponent(".dew-write-test-\(UUID().uuidString)")
    let bytes = Data("dew".utf8)
    do {
      try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
      try bytes.write(to: probe)
      defer { try? fileManager.removeItem(at: probe) }
      return try Data(contentsOf: probe) == bytes
    } catch {
      return false
    }
  }

  /// A store's folder in `root`. WebKit names an identifier store's folder by its lowercased id: the same name here.
  public func folder(for id: UUID) -> URL? { root?.appendingPathComponent(Self.folderName(id), isDirectory: true) }

  /// An identifier store's folder, where WebKit keeps it.
  public func identifierFolder(for id: UUID) -> URL { identifierRoot.appendingPathComponent(Self.folderName(id), isDirectory: true) }

  static func folderName(_ id: UUID) -> String { id.uuidString.lowercased() }

  /// Where a store is made this run.
  public enum Place: Equatable, Sendable {
    /// Made from this folder.
    case folder(URL)
    /// `WKWebsiteDataStore(forIdentifier:)`, in WebKit's place.
    case identifier(UUID)
  }

  /// What happened to a store's old folder.
  public enum Move: Equatable, Sendable {
    /// No old folder (a new store, or one already moved), or identifier stores are used.
    case none
    /// The old folder was renamed into `root`.
    case moved
    /// Both folders exist: the one in `root` is used and the old one is left as it is.
    case keptBoth
    /// The rename failed: the old place is used this run, and the next launch tries again.
    case failed(String)
  }

  /// What deleting a profile's store clears: its folder in `root` when there is one (unless this run made it as an
  /// identifier store), and WebKit's identifier store when stores are kept there, this run made one, or an old one
  /// is still there (never moved).
  public func deletion(for id: UUID, made: Place?, fileManager: FileManager = .default) -> (folder: URL?, identifierStore: Bool) {
    guard let folder = folder(for: id) else { return (nil, true) }
    var madeAsIdentifier = false
    if case .identifier = made { madeAsIdentifier = true }
    let clearFolder = !madeAsIdentifier && fileManager.fileExists(atPath: folder.path)
    let identifierStore = madeAsIdentifier || fileManager.fileExists(atPath: identifierFolder(for: id).path)
    return (clearFolder ? folder : nil, identifierStore)
  }

  /// A store's place this run, moving its old folder into `root` first. Called once per store and run, before WebKit
  /// has opened it.
  public func place(for id: UUID, fileManager: FileManager = .default) -> (place: Place, move: Move) {
    guard let root, let folder = folder(for: id) else { return (.identifier(id), .none) }
    let old = identifierFolder(for: id)
    guard fileManager.fileExists(atPath: old.path) else { return (.folder(folder), .none) }
    if fileManager.fileExists(atPath: folder.path) { return (.folder(folder), .keptBoth) }
    do {
      try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
      try fileManager.moveItem(at: old, to: folder)
      return (.folder(folder), .moved)
    } catch {
      return (.identifier(id), .failed(Self.describe(error)))
    }
  }

  static func describe(_ error: Error) -> String {
    let error = error as NSError
    return "\(error.domain) \(error.code)"
  }

  // MARK: Deleted stores

  /// The mark on a folder store Delete Profile cleared while WebKit still had it open: the next launch removes the
  /// folder (`sweepDeleted`) before any store is opened, unless the profile was used again in the meantime.
  static let deletedMark = ".dew-deleted"

  public static func markDeleted(_ folder: URL, fileManager: FileManager = .default) {
    fileManager.createFile(atPath: folder.appendingPathComponent(deletedMark).path, contents: nil)
  }

  public static func unmarkDeleted(_ folder: URL, fileManager: FileManager = .default) {
    try? fileManager.removeItem(at: folder.appendingPathComponent(deletedMark))
  }

  static func isMarkedDeleted(_ folder: URL, _ fileManager: FileManager) -> Bool {
    fileManager.fileExists(atPath: folder.appendingPathComponent(deletedMark).path)
  }

  /// Removes the marked store folders from the group's folder; how many.
  @discardableResult public func sweepDeleted(fileManager: FileManager = .default) -> Int {
    guard let folder = root, let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return 0 }
    var removed = 0
    for name in names where !name.hasPrefix(".") {
      let store = folder.appendingPathComponent(name, isDirectory: true)
      if Self.isMarkedDeleted(store, fileManager), (try? fileManager.removeItem(at: store)) != nil { removed += 1 }
    }
    return removed
  }
}
