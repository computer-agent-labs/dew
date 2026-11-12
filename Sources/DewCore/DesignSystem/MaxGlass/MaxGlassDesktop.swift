#if DEW_MAX_GLASS
import AppKit
import ImageIO

/// What a screen's desktop really shows, for the twin's wallpaper glass (`MaxGlassWallpaper`). `NSWorkspace`'s
/// `desktopImageURL` only knows picture files: for a solid-colour wallpaper (System Settings › Wallpaper › Colors) and
/// for wallpapers macOS draws itself (dynamic, Aerials, Sequoia…) it hands back the stock
/// `/System/Library/CoreServices/DefaultDesktop.heic` instead (an Electric Blue desktop came out as the stock
/// coast photo). So the choice is read from the wallpaper's own settings file
/// (`~/Library/Application Support/com.apple.wallpaper/Store/Index.plist`, as macOS 27 writes it; private, read only),
/// for the screen's current Space. Only what can be drawn exactly becomes wallpaper glass: a solid colour (a named one is
/// its swatch in `Solid Colors`) or one still picture. Everything else (a dynamic or light/dark picture, Aerials, any
/// other system-drawn wallpaper, a file it can't read) is `unreadable`, and that window falls back to live glass, which
/// shows the real desktop: never a wrong picture.
public enum MaxGlassDesktop {
  public enum Source: Equatable, CustomStringConvertible, Sendable {
    /// One still picture, laid out as the desktop lays it out.
    case file(URL)
    /// A named solid colour: its swatch file's colour fills the screen.
    case swatch(URL)
    /// A custom solid colour (generic RGB components), filling the screen.
    case colour(red: Double, green: Double, blue: Double)
    case unreadable(String)

    public var description: String {
      switch self {
      case let .file(url): "picture \(url.path)"
      case let .swatch(url): "colour \(url.deletingPathExtension().lastPathComponent)"
      case let .colour(r, g, b): String(format: "colour %.6f %.6f %.6f", r, g, b)
      case let .unreadable(why): "unreadable: \(why)"
      }
    }

    /// Short, for a toast: the picture's file name, the colour's name.
    public var brief: String {
      switch self {
      case let .file(url): url.lastPathComponent
      case let .swatch(url): url.deletingPathExtension().lastPathComponent
      case .colour: "a custom colour"
      case let .unreadable(why): why
      }
    }
  }

  public static let stockPicture = "/System/Library/CoreServices/DefaultDesktop.heic"
  public static let solidColours = "/System/Library/Desktop Pictures/Solid Colors"
  public static let storeURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")

  /// The source for `screen` now.
  @MainActor public static func source(for screen: NSScreen) -> Source {
    let display = displayUUID(screen)
    let store = (try? Data(contentsOf: storeURL)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) }
    return resolve(store: store as? [String: Any], display: display, space: display.flatMap { currentSpace(of: $0) },
                   workspaceURL: NSWorkspace.shared.desktopImageURL(for: screen),
                   fileExists: { FileManager.default.fileExists(atPath: $0) }, imageCount: imageCount)
  }

  /// The decision, from the settings file, the screen's display and Space ids and what `NSWorkspace` says; pure, for
  /// tests. The most specific setting wins: one for every screen and Space, then this Space on this screen, this
  /// Space, this screen, the system's.
  public static func resolve(store: [String: Any]?, display: String?, space: String?, workspaceURL: URL?,
                             fileExists: (String) -> Bool, imageCount: (URL) -> Int) -> Source {
    guard let store else {
      // No settings to read (another macOS's format): only a real, still picture file.
      if let url = workspaceURL, url.path != stockPicture, imageCount(url) == 1 { return .file(url) }
      return .unreadable("no wallpaper settings")
    }
    let spaceEntry = space.flatMap { (store["Spaces"] as? [String: Any])?[$0] as? [String: Any] }
    let candidates: [Any?] = [
      store["AllSpacesAndDisplays"],
      display.flatMap { (spaceEntry?["Displays"] as? [String: Any])?[$0] },
      spaceEntry?["Default"],
      display.flatMap { (store["Displays"] as? [String: Any])?[$0] },
      store["SystemDefault"],
    ]
    // The first entry that's there decides: one it can't read is unreadable, never a fall-through to an older setting.
    guard let present = candidates.lazy.compactMap({ $0 as? [String: Any] }).first else {
      return .unreadable("no desktop choice")
    }
    guard let content = (present["Desktop"] as? [String: Any])?["Content"] as? [String: Any],
          let choices = content["Choices"] as? [[String: Any]], let first = choices.first,
          let provider = first["Provider"] as? String else { return .unreadable("unknown entry") }
    // A rotating wallpaper changes by itself: no fixed picture is right for long.
    if choices.count != 1 { return .unreadable("several choices") }
    if let shuffle = content["Shuffle"], (shuffle as? String) != "$null" { return .unreadable("shuffle") }
    let config = plist(first["Configuration"]), options = plist(content["EncodedOptionValues"])
    let files = first["Files"] as? [Any] ?? []
    switch provider {
    case "com.apple.wallpaper.choice.color":
      if let name = (config["systemColor"] as? [String: Any])?.keys.first {
        let path = "\(solidColours)/\(title(name)).png"
        return fileExists(path) ? .swatch(URL(fileURLWithPath: path)) : .unreadable("colour \(name)")
      }
      if let rgb = customColour(options) { return .colour(red: rgb.0, green: rgb.1, blue: rgb.2) }
      return .unreadable("custom colour")
    case "com.apple.wallpaper.choice.image":
      if files.count > 1 { return .unreadable("several pictures") }
      guard let url = files.first.flatMap(fileURL) ?? workspaceURL.flatMap({ $0.path == stockPicture ? nil : $0 })
      else { return .unreadable("picture with no file") }
      // A dynamic or light/dark picture holds several images that macOS picks between: not drawn exactly.
      return imageCount(url) == 1 ? .file(url) : .unreadable("dynamic picture \(url.lastPathComponent)")
    default:
      return .unreadable(provider)
    }
  }

  // MARK: The settings file

  private static func plist(_ value: Any?) -> [String: Any] {
    guard let data = value as? Data, !data.isEmpty,
          let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [:] }
    return dict
  }

  /// `values.customColor.color._0.color.components`: red, green, blue (generic RGB).
  private static func customColour(_ options: [String: Any]) -> (Double, Double, Double)? {
    var node: Any? = options
    for key in ["values", "customColor", "color", "_0", "color"] { node = (node as? [String: Any])?[key] }
    guard let c = ((node as? [String: Any])?["components"] as? [NSNumber])?.map(\.doubleValue), c.count >= 3 else { return nil }
    return (c[0], c[1], c[2])
  }

  /// A picture choice's file: a URL string under `relative`, or the entry itself.
  private static func fileURL(_ file: Any) -> URL? {
    guard let string = (file as? [String: Any])?["relative"] as? String ?? file as? String,
          let url = URL(string: string) else { return nil }
    return url.isFileURL ? url : URL(fileURLWithPath: string)
  }

  /// "electricBlue" → "Electric Blue".
  public static func title(_ name: String) -> String {
    var words: [String] = []
    var word = ""
    for ch in name {
      if ch.isUppercase, !word.isEmpty { words.append(word); word = "" }
      word.append(ch)
    }
    if !word.isEmpty { words.append(word) }
    return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
  }

  // MARK: The Mac

  static func imageCount(_ url: URL) -> Int {
    CGImageSourceCreateWithURL(url as CFURL, nil).map(CGImageSourceGetCount) ?? 0
  }

  @MainActor static func displayUUID(_ screen: NSScreen) -> String? {
    guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
          let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
    return CFUUIDCreateString(nil, uuid) as String
  }

  private typealias ConnectionFn = @convention(c) () -> Int32
  private typealias SpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?

  /// The id of the Space showing on `display` now (private SkyLight `CGSCopyManagedDisplaySpaces`; nil if it's
  /// missing, and then the screen's own setting decides).
  static func currentSpace(of display: String) -> String? {
    let handle = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
    guard let c = dlsym(handle, "CGSMainConnectionID"), let s = dlsym(handle, "CGSCopyManagedDisplaySpaces"),
          let displays = unsafeBitCast(s, to: SpacesFn.self)(unsafeBitCast(c, to: ConnectionFn.self)())?.takeRetainedValue()
            as? [[String: Any]] else { return nil }
    let entry = displays.first { ($0["Display Identifier"] as? String) == display }
      ?? displays.first { ($0["Display Identifier"] as? String) == "Main" }
    return (entry?["Current Space"] as? [String: Any])?["uuid"] as? String
  }
}
#endif
