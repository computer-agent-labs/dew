#if DEW_MAX_GLASS
import AppKit
import ImageIO

/// What a screen's desktop really shows, for the twin's wallpaper glass (`MaxGlassWallpaper`). `NSWorkspace`'s
/// `desktopImageURL` only knows picture files: for a solid-colour wallpaper (System Settings › Wallpaper › Colors) and
/// for wallpapers macOS draws itself (dynamic, Aerials, Sequoia…) it hands back the stock
/// `/System/Library/CoreServices/DefaultDesktop.heic` instead (an Electric Blue desktop came out as the stock
/// coast photo). So the choice is read from the wallpaper's own settings file
/// (`~/Library/Application Support/com.apple.wallpaper/Store/Index.plist`, as macOS 27 writes it; private, read only),
/// for the Space the window is on. Only what can be drawn exactly becomes wallpaper glass:
/// - a solid colour (a named one is its swatch in `Solid Colors`) or one still picture;
/// - one image of a dynamic or light/dark picture: the one macOS shows now (by the Mac's appearance, or by the time of
///   day for a picture that changes through the day), drawn again when that changes;
/// - an Aerial, including the macOS default (Golden Gate): the video's first frame, the still the desktop rests on when
///   it isn't moving (the wallpaper agent's own cached still of the video is that frame, pixel for pixel: checked
///   2026-11-16 against a screen capture of the bare desktop on a test Mac).
/// Everything else (shuffle, several choices, a picture that follows the sun, an Aerial not downloaded, any other
/// system-drawn wallpaper, a file it can't read) is `unreadable`, and that window falls back to live glass, which shows
/// the real desktop: never a wrong picture.
public enum MaxGlassDesktop {
  public enum Source: Equatable, CustomStringConvertible, Sendable {
    /// One still picture, laid out as the desktop lays it out.
    case file(URL)
    /// One image of a dynamic or light/dark picture: the one macOS shows now (`look`: `dark`, `light`, `13:30`).
    case image(URL, index: Int, look: String)
    /// An Aerial: its video's first frame, the still the desktop rests on. `name`: the Aerial's, for the toast.
    case aerial(URL, name: String)
    /// A named solid colour: its swatch file's colour fills the screen.
    case swatch(URL)
    /// A custom solid colour (generic RGB components), filling the screen.
    case colour(red: Double, green: Double, blue: Double)
    case unreadable(String)

    public var description: String {
      switch self {
      case let .file(url): "picture \(url.path)"
      case let .image(url, index, look): "picture \(url.path) image \(index) (\(look))"
      case let .aerial(url, name): "aerial \(name) \(url.path) first frame"
      case let .swatch(url): "colour \(url.deletingPathExtension().lastPathComponent)"
      case let .colour(r, g, b): String(format: "colour %.6f %.6f %.6f", r, g, b)
      case let .unreadable(why): "unreadable: \(why)"
      }
    }

    /// Short, for a toast: what it's drawn from (`Mac Purple`, `Sonoma, dark`, `the Golden Gate Aerial`), or for an
    /// unreadable desktop why, in plain words (`MaxGlassToast`).
    public var brief: String {
      switch self {
      case let .file(url): url.deletingPathExtension().lastPathComponent
      case let .image(url, _, look): "\(url.deletingPathExtension().lastPathComponent), \(look)"
      case let .aerial(_, name): "the \(name) Aerial"
      case let .swatch(url): url.deletingPathExtension().lastPathComponent
      case .colour: "a custom colour"
      case let .unreadable(why): MaxGlassDesktop.plainReason(why)
      }
    }

    /// The file a picture is made from (nil for a colour or an unreadable desktop).
    public var file: URL? {
      switch self {
      case let .file(url), let .image(url, _, _), let .aerial(url, _), let .swatch(url): url
      case .colour, .unreadable: nil
      }
    }
  }

  /// Why a desktop can't be drawn, in words for the toast ("your desktop …").
  public static func plainReason(_ why: String) -> String {
    if why == "shuffle" || why == "several choices" || why == "several pictures" {
      return "your desktop changes by itself (shuffle)"
    }
    if why.hasPrefix("unreadable file: aerial") { return "Dew couldn't read the Aerial's video" }
    if why.hasPrefix("unreadable file") { return "Dew couldn't read your desktop picture" }
    if why.hasPrefix("unreadable colour") || why.hasPrefix("colour") || why == "custom colour" {
      return "Dew couldn't read your desktop colour"
    }
    if why.hasPrefix("aerial follows light and dark") { return "your desktop is an Aerial that changes with light and dark" }
    if why.hasPrefix("aerial not downloaded") { return "your desktop is an Aerial macOS hasn't downloaded yet" }
    if why.hasPrefix("aerial") || why.contains("aerials") || why == "default" {
      return "your desktop is a moving Aerial that can't be drawn as a picture"
    }
    if why.hasPrefix("dynamic picture") && why.hasSuffix("follows the sun") { return "your desktop picture follows the sun" }
    if why.hasPrefix("dynamic picture") { return "your desktop picture changes by itself" }
    if why.hasPrefix("the system shows") { return "macOS shows another picture than its settings say" }
    if why.contains("wallpaper.choice.") { return "your desktop is one macOS draws itself" }
    return "Dew can't read your desktop (\(why))"
  }

  public static let stockPicture = "/System/Library/CoreServices/DefaultDesktop.heic"
  public static let solidColours = "/System/Library/Desktop Pictures/Solid Colors"
  public static let storeURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
  /// Where macOS 27 keeps the Aerials: the user's downloads and list, then the system's shared idle assets.
  public static let aerialFolders = [
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.wallpaper/aerials/videos").path,
    "/Library/Application Support/com.apple.idleassetsd/Customer/4KSDR240FPS",
  ]
  public static let aerialManifests = [
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.wallpaper/aerials/manifest/entries.json").path,
    "/Library/Application Support/com.apple.idleassetsd/Customer/entries.json",
  ]

  /// One Aerial in macOS's list (`entries.json`).
  public struct Aerial: Equatable, Sendable {
    public let id: String
    public let name: String
    /// `light` or `dark` for one of a dynamic Aerial's pair (the macOS default), else nil.
    public let appearance: String?
    public let orientation: String?
    /// The pair it belongs to (one name, orientation and category), for a dynamic Aerial.
    public let group: String
    public init(id: String, name: String, appearance: String? = nil, orientation: String? = nil, group: String = "") {
      self.id = id; self.name = name; self.appearance = appearance; self.orientation = orientation; self.group = group
    }
  }

  /// A dynamic or light/dark picture's own list of which image shows when (its `apple_desktop` metadata).
  public struct Dynamic: Equatable, Sendable {
    /// The images for a light and a dark Mac (`apr`, or a time or sun picture's `ap`).
    public var light: Int?
    public var dark: Int?
    /// A picture that changes through the day (`h24`): from each time of day (0…1 of a day), its image.
    public var times: [Double]
    public var timeImages: [Int]
    /// A picture that follows the sun (`solar`): its image needs the Mac's place, never guessed.
    public var solar: Bool
    public init(light: Int? = nil, dark: Int? = nil, times: [Double] = [], timeImages: [Int] = [], solar: Bool = false) {
      self.light = light; self.dark = dark; self.times = times; self.timeImages = timeImages; self.solar = solar
    }
  }

  /// What `resolve` reads from the Mac besides the settings file; fakes in tests.
  public struct Mac {
    public var fileExists: (String) -> Bool
    public var imageCount: (URL) -> Int
    public var dynamic: (URL) -> Dynamic?
    public var aerials: () -> [Aerial]
    /// The Mac's appearance (the desktop's light or dark picture follows it, not Dew's theme).
    public var dark: Bool
    public var now: Date
    /// Where the stock picture (`stockPicture`, a link) points: macOS 27's is the default Aerial's still.
    public var stockTarget: String?
    /// A picture file's primary image (what macOS shows when no look is set).
    public var primaryImage: (URL) -> Int = { _ in 0 }
    public init(fileExists: @escaping (String) -> Bool, imageCount: @escaping (URL) -> Int,
                dynamic: @escaping (URL) -> Dynamic? = { _ in nil }, aerials: @escaping () -> [Aerial] = { [] },
                dark: Bool = false, now: Date = Date(), stockTarget: String? = nil) {
      self.fileExists = fileExists; self.imageCount = imageCount; self.dynamic = dynamic; self.aerials = aerials
      self.dark = dark; self.now = now; self.stockTarget = stockTarget
    }

    @MainActor public static var live: Mac {
      Mac(fileExists: { FileManager.default.fileExists(atPath: $0) }, imageCount: MaxGlassDesktop.imageCount,
          dynamic: MaxGlassDesktop.dynamic, aerials: MaxGlassDesktop.loadAerials, dark: macIsDark,
          stockTarget: try? FileManager.default.destinationOfSymbolicLink(atPath: stockPicture))
        .with { $0.primaryImage = { url in CGImageSourceCreateWithURL(url as CFURL, nil).map(CGImageSourceGetPrimaryImageIndex) ?? 0 } }
    }

    func with(_ change: (inout Mac) -> Void) -> Mac { var copy = self; change(&copy); return copy }
  }

  /// The Mac's own appearance (the global `AppleInterfaceStyle`), whatever Dew's theme.
  public static var macIsDark: Bool { UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" }

  /// The source for `screen` now, for the Space window `window` (a window number) is on; nil: the screen's current Space.
  /// A window on another Space than the one showing keeps its own Space's desktop (it shows again as that Space
  /// slides in, so it must already have that picture: no stale picture from the Space it was left on).
  @MainActor public static func source(for screen: NSScreen, window: Int? = nil) -> Source {
    let display = displayUUID(screen)
    let current = display.flatMap { currentSpace(of: $0) }
    let space = display.flatMap { d in window.flatMap { spaceOf(window: $0, display: d) } } ?? current
    // NSWorkspace names only the Space showing now.
    let named = space == current ? NSWorkspace.shared.desktopImageURL(for: screen) : nil
    return resolve(store: loadStore(), display: display, space: space, workspaceURL: named, mac: .live)
  }

  /// The Space window `number` is on (nil: it's on several or none, and the one showing decides), else the one showing.
  @MainActor public static func windowSpace(_ number: Int, screen: NSScreen) -> String? {
    guard let display = displayUUID(screen) else { return nil }
    return spaceOf(window: number, display: display) ?? currentSpace(of: display)
  }

  /// `screen`'s Spaces, as one string (for noticing a Space added or removed).
  @MainActor public static func spaceList(_ screen: NSScreen) -> String {
    displayUUID(screen).map { spaces(of: $0).joined(separator: ",") } ?? ""
  }

  /// The settings file's size and date (what `loadStore` reads again on).
  public static func storeStamp() -> String {
    let attributes = try? FileManager.default.attributesOfItem(atPath: storeURL.path)
    return "\(attributes?[.size] ?? 0) \((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
  }

  /// Every other Space's desktop on `screen` (by Space id), for glazing ahead: the window's picture is then made before
  /// it moves there. Unchecked against `NSWorkspace` (it names only the Space showing).
  @MainActor public static func otherSpaces(of screen: NSScreen, besides space: String?) -> [String: Source] {
    guard let display = displayUUID(screen) else { return [:] }
    let store = loadStore(), mac = Mac.live
    var found: [String: Source] = [:]
    for other in spaces(of: display) where other != space {
      found[other] = resolve(store: store, display: display, space: other, workspaceURL: nil, mac: mac)
    }
    return found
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
                             fileExists: @escaping (String) -> Bool, imageCount: @escaping (URL) -> Int) -> Source {
    resolve(store: store, display: display, space: space, workspaceURL: workspaceURL,
            mac: Mac(fileExists: fileExists, imageCount: imageCount))
  }

  public static func resolve(store: [String: Any]?, display: String?, space: String?, workspaceURL: URL?, mac: Mac) -> Source {
    // The system names a real, still picture: that's what the desktop shows, whatever the settings file holds (macOS can
    // leave an older or "default" entry newer in it: seen on a test machine). The file is needed only when the
    // system names its stock stand-in (a colour, a system-drawn wallpaper).
    if let named = workspaceURL?.standardizedFileURL, named.path != stockPicture, mac.imageCount(named) == 1 {
      return named.path.hasPrefix(solidColours + "/") ? .swatch(named) : .file(named)
    }
    let source = pick(store: store, display: display, space: space, workspaceURL: workspaceURL, mac: mac)
    // What the system says it shows: a real picture file, or nothing it names (the stock stand-in, or none).
    guard let shown = workspaceURL?.standardizedFileURL, shown.path != stockPicture else { return source }
    switch source {
    case let .file(url) where url.standardizedFileURL.path != shown.path,
         let .image(url, _, _) where url.standardizedFileURL.path != shown.path:
      return .unreadable("the system shows \(shown.lastPathComponent)")
    case .swatch, .colour:
      // A colour shows as the stock stand-in or its own swatch, never as another picture.
      if !shown.path.hasPrefix(solidColours) { return .unreadable("the system shows \(shown.lastPathComponent)") }
      return source
    case .aerial:
      // An Aerial shows as the stock stand-in; a real picture named means the settings are behind.
      return .unreadable("the system shows \(shown.lastPathComponent)")
    default:
      return source
    }
  }

  private static func pick(store: [String: Any]?, display: String?, space: String?, workspaceURL: URL?, mac: Mac) -> Source {
    guard let store else {
      // No settings to read (another macOS's format): only a real, still picture file.
      if let url = workspaceURL, url.path != stockPicture, mac.imageCount(url) == 1 { return .file(url) }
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
        return mac.fileExists(path) ? .swatch(URL(fileURLWithPath: path)) : .unreadable("colour \(name)")
      }
      if let rgb = customColour(options) { return .colour(red: rgb.0, green: rgb.1, blue: rgb.2) }
      return .unreadable("custom colour")
    case "com.apple.wallpaper.choice.image":
      if files.count > 1 { return .unreadable("several pictures") }
      // The file is in the choice's files, or in its configuration's `url` (a stock picture set through System Events).
      guard let url = files.first.flatMap(fileURL) ?? config["url"].flatMap(fileURL)
              ?? workspaceURL.flatMap({ $0.path == stockPicture ? nil : $0 })
      else { return .unreadable("picture with no file") }
      let count = mac.imageCount(url)
      if count == 1 { return .file(url) }
      // A dynamic or light/dark picture holds several images that macOS picks between: the one it shows now.
      return dynamicImage(url, count: count, mode: appearanceMode(options), mac: mac)
    case "com.apple.wallpaper.choice.aerials":
      return aerial(choice: first, config: config, options: options, mac: mac) ?? .unreadable(provider)
    case "default":
      // macOS's own default desktop: an Aerial on macOS 27 (Golden Gate), named by the entry's `SystemWallpaperURL`
      // when there is one, else the system's own default Aerial.
      return aerial(choice: first, config: config, options: options, mac: mac) ?? defaultAerial(mac) ?? .unreadable("default")
    default:
      return .unreadable(provider)
    }
  }

  // MARK: Dynamic pictures

  /// How a dynamic picture is set to show (System Settings › Wallpaper's menu): `automatic` (light or dark with the
  /// Mac), `light`, `dark` (each one still image) or `dynamic` (through the day). Not stated: `primary`: macOS shows the
  /// file's primary image whatever the Mac's look (a test Mac, 2026-11-16: Sonoma.heic, no option, Dark: image 0, mean
  /// difference 0.26 of 255; image 1 57.2).
  static func appearanceMode(_ options: [String: Any]) -> String {
    for value in strings(in: options, under: "appearance") {
      let word = value.lowercased()
      if ["automatic", "light", "dark", "dynamic"].contains(word) { return word }
    }
    return "primary"
  }

  /// The image of `url` (`count` images) macOS shows now: by appearance, by time of day, or unreadable (the sun).
  static func dynamicImage(_ url: URL, count: Int, mode: String, mac: Mac) -> Source {
    let name = url.lastPathComponent
    guard count > 1, let info = mac.dynamic(url) else { return .unreadable("dynamic picture \(name)") }
    if mode == "primary" {
      // Proven only for a light/dark picture (no times, no sun): its primary image. Anything else: never a guess.
      let i = mac.primaryImage(url)
      guard info.times.isEmpty, !info.solar, (0..<count).contains(i) else {
        return .unreadable("dynamic picture \(name)" + (info.solar ? " follows the sun" : ""))
      }
      return .image(url, index: i, look: "as set")
    }
    func valid(_ i: Int?) -> Int? { i.flatMap { (0..<count).contains($0) ? $0 : nil } }
    let byLook: (Int, String)? = mac.dark ? valid(info.dark).map { ($0, "dark") } : valid(info.light).map { ($0, "light") }
    switch mode {
    case "light": if let i = valid(info.light) { return .image(url, index: i, look: "light") }
    case "dark": if let i = valid(info.dark) { return .image(url, index: i, look: "dark") }
    case "dynamic":
      if let (i, time) = timeImage(info, at: mac.now), let i = valid(i) { return .image(url, index: i, look: time) }
      if info.solar { return .unreadable("dynamic picture \(name) follows the sun") }
      if let (i, look) = byLook { return .image(url, index: i, look: look) }
    default:
      if let (i, look) = byLook { return .image(url, index: i, look: look) }
      if let (i, time) = timeImage(info, at: mac.now), let i = valid(i) { return .image(url, index: i, look: time) }
      if info.solar { return .unreadable("dynamic picture \(name) follows the sun") }
    }
    return .unreadable("dynamic picture \(name)")
  }

  /// A time-of-day picture's image now: the last whose time has come (the day's last before the first), and that time.
  static func timeImage(_ info: Dynamic, at date: Date) -> (Int, String)? {
    guard !info.times.isEmpty, info.times.count == info.timeImages.count else { return nil }
    let parts = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
    let day = (Double(parts.hour ?? 0) * 3600 + Double(parts.minute ?? 0) * 60 + Double(parts.second ?? 0)) / 86400
    let order = zip(info.times, info.timeImages).sorted { $0.0 < $1.0 }
    let now = order.last { $0.0 <= day } ?? order[order.count - 1]
    let minutes = Int((now.0 * 1440).rounded())
    return (now.1, String(format: "from %02d:%02d", minutes / 60 % 24, minutes % 60))
  }

  /// When a time-of-day picture next changes image (nil for any other desktop): the window draws again then.
  public static func nextChange(_ source: Source, after date: Date = Date(), dynamic: (URL) -> Dynamic? = MaxGlassDesktop.dynamic) -> Date? {
    guard case let .image(url, _, look) = source, look.hasPrefix("from "), let info = dynamic(url), !info.times.isEmpty
    else { return nil }
    let start = Calendar.current.startOfDay(for: date)
    let seconds = date.timeIntervalSince(start) / 86400
    let next = info.times.sorted().first { $0 > seconds + 1e-6 } ?? (info.times.min()! + 1)
    return start.addingTimeInterval(next * 86400 + 1)
  }

  /// A picture's `apple_desktop` metadata (`apr`, `h24`, `solar`: base64 property lists). nil when it has none.
  nonisolated public static func dynamic(_ url: URL) -> Dynamic? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let meta = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else { return nil }
    func tag(_ name: String) -> [String: Any]? {
      guard let value = CGImageMetadataCopyStringValueWithPath(meta, nil, "apple_desktop:\(name)" as CFString) as String?,
            let data = Data(base64Encoded: value) else { return nil }
      return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
    return dynamic(apr: tag("apr"), h24: tag("h24"), solar: tag("solar"))
  }

  /// The metadata's property lists read (tests): `apr` {l, d}; `h24` {ti: [{t, i}], ap: {l, d}}; `solar` {si, ap}.
  public static func dynamic(apr: [String: Any]?, h24: [String: Any]?, solar: [String: Any]?) -> Dynamic? {
    guard apr != nil || h24 != nil || solar != nil else { return nil }
    let ap = apr ?? (h24?["ap"] as? [String: Any]) ?? (solar?["ap"] as? [String: Any])
    var info = Dynamic(light: (ap?["l"] as? NSNumber)?.intValue, dark: (ap?["d"] as? NSNumber)?.intValue)
    for item in h24?["ti"] as? [[String: Any]] ?? [] {
      guard let t = (item["t"] as? NSNumber)?.doubleValue, let i = (item["i"] as? NSNumber)?.intValue else { continue }
      info.times.append(t); info.timeImages.append(i)
    }
    info.solar = solar != nil
    return info
  }

  // MARK: Aerials

  /// An Aerial choice's still: its video named by the entry (`SystemWallpaperURL`, any `.mov` URL) or by its asset id
  /// (`entries.json`), the pair's light or dark one for the Mac's appearance. nil when the entry names none (the caller
  /// says why); `unreadable` when it names one that isn't on this Mac.
  static func aerial(choice: [String: Any], config: [String: Any], options: [String: Any], mac: Mac) -> Source? {
    let everything: [String: Any] = ["choice": choice, "config": config, "options": options]
    let list = mac.aerials()
    // The video file it names, else the asset it names.
    var asset: Aerial?
    var video: String?
    for value in strings(in: everything, under: nil) {
      if let url = URL(string: value), url.isFileURL || value.hasPrefix("/"), url.pathExtension.lowercased() == "mov" {
        video = url.isFileURL ? url.path : value
        asset = list.first { $0.id == url.deletingPathExtension().lastPathComponent }
        break
      }
      if asset == nil, let found = list.first(where: { $0.id.caseInsensitiveCompare(value) == .orderedSame }) { asset = found }
    }
    // A light/dark Aerial pair ("macOS"), picked by its asset id: which of the two macOS draws for a look isn't proven
    // (a test Mac, 2026-11-16, never downloaded the pair and kept drawing Golden Gate Sunset): live glass. Named by its
    // video file (`SystemWallpaperURL`, the one the system draws now), that file.
    if video == nil, let chosen = asset, chosen.appearance != nil { return .unreadable("aerial follows light and dark \(chosen.name)") }
    if video == nil, let asset {
      video = aerialFolders.map { "\($0)/\(asset.id).mov" }.first(where: mac.fileExists)
      if video == nil { return .unreadable("aerial not downloaded \(asset.name)") }
    }
    guard let video else { return nil }
    guard mac.fileExists(video) else { return .unreadable("aerial not downloaded \(asset?.name ?? video)") }
    let url = URL(fileURLWithPath: video)
    let name = asset?.name ?? url.deletingPathExtension().lastPathComponent
    return .aerial(url, name: name == "macOS" ? "Golden Gate" : name)
  }

  /// The system's default Aerial (macOS 27): the stock picture points at `.default/DefaultAerial.heic`, and the video
  /// beside it is what a "default" desktop draws. On a test Mac (a bare "default" entry, light
  /// and dark alike) the bare desktop was its first frame: mean difference 0.22 of 255, 0 % of pixels off by more than
  /// 24 (the frame one second in: 4.69). The downloaded Golden Gate Sunset Aerial starts on the same frame.
  public static let defaultAerialVideo = "/System/Library/Wallpapers/.default/Golden Gate.mov"

  static func defaultAerial(_ mac: Mac) -> Source? {
    guard let target = mac.stockTarget, target.hasSuffix("DefaultAerial.heic"), mac.fileExists(defaultAerialVideo)
    else { return nil }
    return .aerial(URL(fileURLWithPath: defaultAerialVideo), name: "Golden Gate")
  }

  /// macOS's list of Aerials (`entries.json`), read again only when it changes.
  nonisolated(unsafe) private static var aerialCache: (stamp: String, list: [Aerial])?
  private static let aerialLock = NSLock()

  public static func loadAerials() -> [Aerial] {
    aerialLock.lock(); defer { aerialLock.unlock() }
    var stamp = ""
    for path in aerialManifests {
      let attributes = try? FileManager.default.attributesOfItem(atPath: path)
      stamp += "\(attributes?[.size] ?? 0) \((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0);"
    }
    if let aerialCache, aerialCache.stamp == stamp { return aerialCache.list }
    var list: [Aerial] = []
    for path in aerialManifests {
      guard let data = FileManager.default.contents(atPath: path) else { continue }
      list += aerials(json: data).filter { new in !list.contains { $0.id == new.id } }
    }
    aerialCache = (stamp, list)
    return list
  }

  /// `entries.json`'s assets.
  public static func aerials(json: Data) -> [Aerial] {
    guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
          let assets = root["assets"] as? [[String: Any]] else { return [] }
    return assets.compactMap { a in
      guard let id = a["id"] as? String else { return nil }
      let name = a["accessibilityLabel"] as? String ?? id
      let variant = a["variant"] as? [String: Any]
      let categories = (a["categories"] as? [String] ?? []).joined(separator: ",")
      return Aerial(id: id, name: name, appearance: variant?["appearance"] as? String,
                    orientation: variant?["orientation"] as? String, group: "\(name)|\(categories)")
    }
  }

  /// Every string in a property list, depth first; with `under`, only those below a key containing it.
  static func strings(in value: Any, under key: String?) -> [String] {
    var found: [String] = []
    func walk(_ value: Any, _ inside: Bool) {
      switch value {
      case let string as String: if inside { found.append(string) }
      case let data as Data:
        if let nested = try? PropertyListSerialization.propertyList(from: data, format: nil) { walk(nested, inside) }
      case let dict as [String: Any]:
        for k in dict.keys.sorted() {
          walk(dict[k]!, inside || key.map { k.lowercased().contains($0) } ?? true)
        }
      case let array as [Any]: for item in array { walk(item, inside) }
      default: break
      }
    }
    walk(value, key == nil)
    return found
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

  /// Which wallpaper setting `screen`'s desktop was read from, for the window `window`'s Space, for the proof line
  /// (`Displays 2025-08-21 over Spaces/Displays 2024-11-18`); empty when there's none.
  @MainActor public static func setting(for screen: NSScreen, window: Int? = nil) -> String {
    let display = displayUUID(screen)
    let current = display.flatMap { currentSpace(of: $0) }
    let space = display.flatMap { d in window.flatMap { spaceOf(window: $0, display: d) } } ?? current
    if space == current, let named = NSWorkspace.shared.desktopImageURL(for: screen)?.standardizedFileURL,
       named.path != stockPicture, imageCount(named) == 1 { return "named by the system" }
    guard let store = loadStore(), case let .chosen(_, setting) = choose(store: store, display: display, space: space)
    else { return "" }
    return setting + (space == current ? "" : " (the window's Space, not showing)")
  }

  /// The settings file, read again only when it changes (by size and date): it runs to hundreds of KB on a Mac with
  /// many Spaces (one seen: 328 KB), and a window redraws its backdrop on every appearance or screen change.
  @MainActor private static var storeCache: (stamp: String, store: [String: Any]?)?

  @MainActor static func loadStore() -> [String: Any]? {
    let stamp = storeStamp()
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

  nonisolated static func imageCount(_ url: URL) -> Int {
    CGImageSourceCreateWithURL(url as CFURL, nil).map(CGImageSourceGetCount) ?? 0
  }

  @MainActor static func displayUUID(_ screen: NSScreen) -> String? {
    guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
          let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
    return CFUUIDCreateString(nil, uuid) as String
  }

  /// The id of the Space showing on `display` now (private SkyLight `CGSCopyManagedDisplaySpaces`; nil if it's
  /// missing, and then the screen's own setting decides).
  static func currentSpace(of display: String) -> String? {
    guard let entry = displaySpaces(display) else { return nil }
    return (entry["Current Space"] as? [String: Any])?["uuid"] as? String
  }

  /// Every Space's id on `display` (the first, main Space's is "", as the settings file keys it).
  static func spaces(of display: String) -> [String] {
    ((displaySpaces(display)?["Spaces"] as? [[String: Any]]) ?? []).compactMap { $0["uuid"] as? String }
  }

  /// The Space window `number` is on, on `display`: nil when it's on none, on several (all Spaces) or SkyLight is
  /// missing, and then the Space showing decides. A window's Space can differ from the one showing: a window left on
  /// another Space keeps that Space's desktop under it.
  static func spaceOf(window number: Int, display: String) -> String? {
    let handle = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
    guard number > 0, let c = dlsym(handle, "CGSMainConnectionID"), let f = dlsym(handle, "CGSCopySpacesForWindows"),
          let entry = displaySpaces(display) else { return nil }
    let connection = unsafeBitCast(c, to: ConnectionFn.self)()
    let ids = unsafeBitCast(f, to: WindowSpacesFn.self)(connection, 0x7, [NSNumber(value: number)] as CFArray)?
      .takeRetainedValue() as? [NSNumber] ?? []
    guard ids.count == 1 else { return nil }
    let spaces = entry["Spaces"] as? [[String: Any]] ?? []
    let match = spaces.first { (($0["ManagedSpaceID"] ?? $0["id64"]) as? NSNumber)?.int64Value == ids[0].int64Value }
    return match?["uuid"] as? String
  }

  private typealias ConnectionFn = @convention(c) () -> Int32
  private typealias SpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
  private typealias WindowSpacesFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

  /// `display`'s entry in SkyLight's list of Spaces (or the main display's, for a screen with no Spaces of its own).
  private static func displaySpaces(_ display: String) -> [String: Any]? {
    let handle = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
    guard let c = dlsym(handle, "CGSMainConnectionID"), let s = dlsym(handle, "CGSCopyManagedDisplaySpaces"),
          let displays = unsafeBitCast(s, to: SpacesFn.self)(unsafeBitCast(c, to: ConnectionFn.self)())?.takeRetainedValue()
            as? [[String: Any]] else { return nil }
    return displays.first { ($0["Display Identifier"] as? String) == display }
      ?? displays.first { ($0["Display Identifier"] as? String) == "Main" }
  }
}
#endif
