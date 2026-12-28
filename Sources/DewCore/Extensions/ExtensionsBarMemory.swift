import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The installed extensions as the engine last listed them, kept so the top bar can draw the puzzle and the pins from a
/// launch's first frame: the engine lists them only a second or more after the window shows (`ExtensionsModel.shown`).
/// Only what the bar draws (id, name, whether it's on), and each icon as a small copy (`ExtensionsBarIcons/`), read with it.
/// Not part of `ExtensionSettings`: nothing here is synced or the person's choice, and writing it saves nothing else.
public struct ExtensionsBarMemory: Codable, Equatable, Sendable {
  public struct Entry: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var isEnabled: Bool
    public var needsPermissionApproval: Bool
    /// Its icon's small copy in `ExtensionsBarIcons/` (`save(in:icons:)`), by file name; nil without one (its copy
    /// couldn't be made, or the engine gave no icon): then `ExtensionIcons/<id>.png`, as the engine gave it, if there is one.
    public var icon: String?

    public init(id: String, name: String, isEnabled: Bool, needsPermissionApproval: Bool, icon: String? = nil) {
      self.id = id; self.name = name; self.isEnabled = isEnabled
      self.needsPermissionApproval = needsPermissionApproval; self.icon = icon
    }
  }

  public var extensions: [Entry]

  public init(extensions: [Entry]) { self.extensions = extensions }

  public init(installed: [ExtensionInfo]) {
    extensions = installed.map {
      Entry(id: $0.id, name: $0.name, isEnabled: $0.isEnabled, needsPermissionApproval: $0.needsPermissionApproval)
    }
  }

  /// The bar's stand-ins until the engine lists the real ones: each entry as an `ExtensionInfo` with its saved icon
  /// (`icons`, by id). Nothing else of theirs is known, so nothing else is shown or acted on from them.
  public func infos(icons: [String: Data] = [:]) -> [ExtensionInfo] {
    extensions.map {
      ExtensionInfo(id: $0.id, name: $0.name, version: "", description: "", isEnabled: $0.isEnabled, iconPNG: icons[$0.id],
                    hasPopup: false, optionsURL: nil, homepageURL: nil, isUnpacked: false, permissions: [],
                    newPermissions: $0.needsPermissionApproval ? [] : nil, permissionsKnown: false)
    }
  }

  /// `<user-data-dir>/extensions-bar.json`, and its icons in `ExtensionIcons/` beside it.
  public static func url(in dataDirectory: URL) -> URL { dataDirectory.appendingPathComponent("extensions-bar.json") }
  public static func iconDirectory(in dataDirectory: URL) -> URL {
    dataDirectory.appendingPathComponent("ExtensionIcons", isDirectory: true)
  }
  public static func smallIconDirectory(in dataDirectory: URL) -> URL {
    dataDirectory.appendingPathComponent("ExtensionsBarIcons", isDirectory: true)
  }

  /// The small copies' side, in pixels: the puzzle's list draws them at 18 pt and the bar at 16, on a 2x screen. The engine
  /// gives the largest manifest icon (128 px for most), whose decode on the main thread before the first frame costs a
  /// few milliseconds for a few pins; a copy this size costs a fraction of that.
  public static let smallIconPixels = 36

  /// `png` at most `smallIconPixels` on a side, as PNG (as it is when it's already that small); nil when it isn't a picture.
  public static func smallIcon(_ png: Data) -> Data? {
    guard let source = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
    if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
       let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
       max(width, height) <= smallIconPixels {
      return png
    }
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceThumbnailMaxPixelSize: smallIconPixels]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    let out = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return out as Data
  }

  /// The kept list and its icons, or nil when there's none or it can't be read (a first launch, the first of a Dew that
  /// keeps it among them: the bar then waits for the engine's list, as it always did). A few small files, read off the
  /// main thread at launch (`LaunchPrefetch`).
  public static func load(from dataDirectory: URL) -> (memory: ExtensionsBarMemory, icons: [String: Data])? {
    guard let data = try? Data(contentsOf: url(in: dataDirectory)),
          let memory = try? JSONDecoder().decode(ExtensionsBarMemory.self, from: data) else { return nil }
    let folder = Self.iconDirectory(in: dataDirectory)
    let small = Self.smallIconDirectory(in: dataDirectory)
    var icons: [String: Data] = [:]
    for entry in memory.extensions {
      icons[entry.id] = entry.icon.flatMap { try? Data(contentsOf: small.appendingPathComponent($0)) }
        ?? (try? Data(contentsOf: folder.appendingPathComponent("\(entry.id).png")))
    }
    return (memory, icons)
  }

  /// The list, with each icon in `icons` (by id, as the engine gives it) kept as a small copy (`smallIcon`) named by its
  /// digest, so one unchanged since the last save isn't made again. Copies are written before the list that names them,
  /// and those it no longer names are deleted after it.
  public func save(in dataDirectory: URL, icons: [String: Data]) {
    let folder = Self.smallIconDirectory(in: dataDirectory)
    let files = FileManager.default
    var kept = self
    var names: Set<String> = []
    for index in kept.extensions.indices {
      let id = kept.extensions[index].id
      guard let source = icons[id] else { continue }
      let digest = SHA256.hash(data: source).prefix(8).map { String(format: "%02x", $0) }.joined()
      let name = "\(id)-\(digest).png"
      let url = folder.appendingPathComponent(name)
      if !files.fileExists(atPath: url.path) {
        guard let copy = Self.smallIcon(source) else { continue }
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? copy.write(to: url, options: .atomic)) != nil else { continue }
      }
      kept.extensions[index].icon = name
      names.insert(name)
    }
    kept.save(in: dataDirectory)
    for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where !names.contains(name) {
      try? files.removeItem(at: folder.appendingPathComponent(name))
    }
  }

  public func save(in dataDirectory: URL) {
    guard let data = try? JSONEncoder().encode(self) else { return }
    try? data.write(to: Self.url(in: dataDirectory), options: .atomic)
  }
}

/// Where the model reads and keeps `ExtensionsBarMemory`.
public protocol ExtensionsBarMemoryStore: Sendable {
  /// The kept list's stand-ins (`ExtensionsBarMemory.infos`), nil when none is kept.
  func load() -> [ExtensionInfo]?
  /// `icons`: each extension's icon as the engine gives it, by id.
  func save(_ memory: ExtensionsBarMemory, icons: [String: Data])
}

/// `<user-data-dir>/extensions-bar.json`: read once at launch (taken from `LaunchPrefetch` when it read it), written off
/// the main thread, in order, whenever the engine's list changes what it holds.
public final class FileExtensionsBarMemoryStore: ExtensionsBarMemoryStore, @unchecked Sendable {
  private let dataDirectory: URL
  private let preloaded: [ExtensionInfo]??
  private let queue = DispatchQueue(label: "com.dewbrowser.extensions-bar-memory", qos: .utility)

  /// `preloaded`: what an early read found (`.some(nil)`: no file), or nil to read it here.
  public init(dataDirectory: URL, preloaded: [ExtensionInfo]?? = nil) {
    self.dataDirectory = dataDirectory
    self.preloaded = preloaded
  }

  public func load() -> [ExtensionInfo]? {
    if let preloaded { return preloaded }
    return ExtensionsBarMemory.load(from: dataDirectory).map { $0.memory.infos(icons: $0.icons) }
  }

  public func save(_ memory: ExtensionsBarMemory, icons: [String: Data]) {
    let dataDirectory = dataDirectory
    queue.async { memory.save(in: dataDirectory, icons: icons) }
  }
}

public final class InMemoryExtensionsBarMemoryStore: ExtensionsBarMemoryStore, @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [ExtensionInfo]?
  public private(set) var saved: ExtensionsBarMemory?
  public init(_ infos: [ExtensionInfo]? = nil) { stored = infos }
  public func load() -> [ExtensionInfo]? { lock.lock(); defer { lock.unlock() }; return stored }
  public func save(_ memory: ExtensionsBarMemory, icons: [String: Data]) {
    lock.lock(); saved = memory; stored = memory.infos(icons: icons); lock.unlock()
  }
}
