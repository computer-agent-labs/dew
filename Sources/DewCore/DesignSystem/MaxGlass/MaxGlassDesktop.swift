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
    return resolve(store: loadStore(), display: display, space: display.flatMap { currentSpace(of: $0) },
                   workspaceURL: NSWorkspace.shared.desktopImageURL(for: screen),
                   fileExists: { FileManager.default.fileExists(atPath: $0) }, imageCount: imageCount)
  }

  /// The decision, from the settings file, the screen's display and Space ids and what `NSWorkspace` says; pure, for
  /// tests. Every setting that applies (one for every screen and Space, this Space on this screen, this Space, this
  /// screen, the system's) keeps the date it was made, and the newest is what the desktop shows: a colour picked for
  /// the screen in 2025 shows over a Space's own colour from 2024, which macOS keeps but no longer draws (on one
  /// Mac). Equal dates go to the most specific. "Newest wins" is read from that one Mac, not from Apple: so the pick is
  /// checked against `NSWorkspace`, which names the real file for a picture (and only the stock picture for a colour
  /// or a system-drawn wallpaper), and any disagreement is unreadable. A setting shared with the screen saver
  /// ("linked", a guess at the test Mac's shape until its file is read) counts as the desktop's; one only for the
  /// screen saver doesn't count; a missing one is `$null`; anything else is unreadable.
  public static func resolve(store: [String: Any]?, display: String?, space: String?, workspaceURL: URL?,
                             fileExists: (String) -> Bool, imageCount: (URL) -> Int) -> Source {
    // The system names a real, still picture: that's what the desktop shows, whatever the settings file holds (macOS can
    // leave an older or "default" entry newer in it: seen on a test machine). The file is needed only when the
    // system names its stock stand-in (a colour, a system-drawn wallpaper).
    if let named = workspaceURL?.standardizedFileURL, named.path != stockPicture, imageCount(named) == 1 {
      return named.path.hasPrefix(solidColours + "/") ? .swatch(named) : .file(named)
    }
    let source = pick(store: store, display: display, space: space, workspaceURL: workspaceURL, fileExists: fileExists,
                      imageCount: imageCount)
    // What the system says it shows: a real picture file, or nothing it names (the stock stand-in, or none).
    guard let shown = workspaceURL?.standardizedFileURL, shown.path != stockPicture else { return source }
    switch source {
    case let .file(url) where url.standardizedFileURL.path != shown.path:
      return .unreadable("the system shows \(shown.lastPathComponent)")
    case .swatch, .colour:
      // A colour shows as the stock stand-in or its own swatch, never as another picture.
      if !shown.path.hasPrefix(solidColours) { return .unreadable("the system shows \(shown.lastPathComponent)") }
      return source
    default:
      return source
    }
  }

  private static func pick(store: [String: Any]?, display: String?, space: String?, workspaceURL: URL?,
                           fileExists: (String) -> Bool, imageCount: (URL) -> Int) -> Source {
    guard let store else {
      // No settings to read (another macOS's format): only a real, still picture file.
      if let url = workspaceURL, url.path != stockPicture, imageCount(url) == 1 { return .file(url) }
      return .unreadable("no wallpaper settings")
    }
    let present: [String: Any]
    switch choose(store: store, display: display, space: space) {
    case let .chosen(part, _): present = part
    case let .none(why): return .unreadable(why)
    }
    guard let content = present["Content"] as? [String: Any],
          let choices = content["Choices"] as? [[String: Any]], let first = choices.first,
          let provider = first["Provider"] as? String else {
      return .unreadable("unknown entry \(present.keys.sorted().joined(separator: ","))")
    }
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
      // The file is in the choice's files, or in its configuration's `url` (a stock picture set through System Events).
      guard let url = files.first.flatMap(fileURL) ?? config["url"].flatMap(fileURL)
              ?? workspaceURL.flatMap({ $0.path == stockPicture ? nil : $0 })
      else { return .unreadable("picture with no file") }
      // A dynamic or light/dark picture holds several images that macOS picks between: not drawn exactly.
      return imageCount(url) == 1 ? .file(url) : .unreadable("dynamic picture \(url.lastPathComponent)")
    default:
      return .unreadable(provider)
    }
  }

  // MARK: The settings file

  private enum Choice {
    /// The desktop's part of the winning setting, and which setting it was (for the proof line).
    case chosen([String: Any], String)
    case none(String)
  }

  /// Which setting the desktop shows. Each one that's there, as the desktop's part of it; a shape it doesn't know makes
  /// the screen unreadable (never a guess). The system's default counts only when nothing else applies (a macOS update
  /// may re-date it). Among the rest, the newest; the most specific of equal dates. Dates on some but not all is
  /// unreadable, never a silent fall back to "most specific".
  private static func choose(store: [String: Any], display: String?, space: String?) -> Choice {
    let spaceEntry = space.flatMap { (store["Spaces"] as? [String: Any])?[$0] as? [String: Any] }
    let candidates: [(name: String, value: Any?)] = [
      ("AllSpacesAndDisplays", store["AllSpacesAndDisplays"]),
      ("Spaces/Displays", display.flatMap { (spaceEntry?["Displays"] as? [String: Any])?[$0] }),
      ("Spaces/Default", spaceEntry?["Default"]),
      ("Displays", display.flatMap { (store["Displays"] as? [String: Any])?[$0] }),
      ("SystemDefault", store["SystemDefault"]),
    ]
    var settings: [(name: String, set: Date?, part: [String: Any])] = []
    for (name, value) in candidates {
      guard let value, (value as? String) != "$null" else { continue }   // no setting at this level
      guard let entry = value as? [String: Any] else { return .none("unknown entry \(type(of: value))") }
      if let raw = entry["Desktop"] ?? entry["Linked"] {
        guard let part = raw as? [String: Any] else { return .none("unknown entry \(type(of: raw))") }
        settings.append((name, part["LastSet"] as? Date, part))
      } else if entry["Idle"] == nil {
        return .none("unknown entry \(entry.keys.sorted().joined(separator: ","))")
      }   // else the screen saver's alone
    }
    let contest = settings.count > 1 ? settings.filter { $0.name != "SystemDefault" } : settings
    guard !contest.isEmpty else { return .none("no desktop choice") }
    let dated = contest.filter { $0.set != nil }
    if !dated.isEmpty, dated.count != contest.count { return .none("setting dates missing") }
    let order = contest.enumerated().sorted { a, b in
      (a.element.set ?? .distantPast) != (b.element.set ?? .distantPast)
        ? (a.element.set ?? .distantPast) > (b.element.set ?? .distantPast) : a.offset < b.offset
    }.map(\.element)
    func label(_ s: (name: String, set: Date?, part: [String: Any])) -> String {
      s.name + (s.set.map { " " + $0.formatted(.iso8601.year().month().day()) } ?? "")
    }
    var setting = label(order[0]) + (dated.isEmpty ? " (no dates)" : "")
    if order.count > 1 { setting += " over " + label(order[1]) }
    return .chosen(order[0].part, setting)
  }

  /// Which wallpaper setting `screen`'s desktop was read from, for the proof line (`Displays 2025-08-21 over
  /// Spaces/Displays 2024-11-18`); empty when there's none.
  @MainActor public static func setting(for screen: NSScreen) -> String {
    if let named = NSWorkspace.shared.desktopImageURL(for: screen)?.standardizedFileURL, named.path != stockPicture,
       imageCount(named) == 1 { return "named by the system" }
    let display = displayUUID(screen)
    guard let store = loadStore(), case let .chosen(_, setting) = choose(store: store, display: display, space: display.flatMap { currentSpace(of: $0) })
    else { return "" }
    return setting
  }

  /// The settings file, read again only when it changes (by size and date): it runs to hundreds of KB on a Mac with
  /// many Spaces (one seen: 328 KB), and a window redraws its backdrop on every appearance or screen change.
  @MainActor private static var storeCache: (stamp: String, store: [String: Any]?)?

  @MainActor static func loadStore() -> [String: Any]? {
    let attributes = try? FileManager.default.attributesOfItem(atPath: storeURL.path)
    let date = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    let stamp = "\(attributes?[.size] ?? 0) \(date)"
    if let storeCache, storeCache.stamp == stamp { return storeCache.store }
    let store = (try? Data(contentsOf: storeURL))
      .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
    storeCache = (stamp, store)
    return store
  }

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
