#if DEW_MAX_GLASS
import AppKit

/// What a screen's desktop really shows, for the twin's wallpaper glass (`MaxGlassWallpaper`). `NSWorkspace`'s
/// `desktopImageURL` only knows picture files: for a solid-colour wallpaper (System Settings › Wallpaper › Colors), and
/// for wallpapers macOS draws itself (dynamic, Aerials, Sequoia…), it hands back the stock
/// `/System/Library/CoreServices/DefaultDesktop.heic` instead (an Electric Blue desktop came
/// out as the stock coast photo). So the choice is read from the wallpaper's own settings file first
/// (`~/Library/Application Support/com.apple.wallpaper/Store/Index.plist`, the format macOS 27 writes; private, read
/// only): a named colour is its swatch in `/System/Library/Desktop Pictures/Solid Colors`, a custom colour its
/// components, a picture its file. Whatever can't be read that way is `unreadable`, and the window falls back to live
/// glass, which shows the real desktop.
@MainActor
enum MaxGlassDesktop {
  enum Source: Equatable {
    case file(URL)
    case colour(CGColor)
    case unreadable(String)
  }

  static let stockPicture = "/System/Library/CoreServices/DefaultDesktop.heic"

  static func source(for screen: NSScreen) -> Source {
    let workspaceURL = NSWorkspace.shared.desktopImageURL(for: screen)
    guard let choice = choice(for: screen) else {
      // No settings to read (another macOS's format): trust a real file, not the stock stand-in.
      if let url = workspaceURL, url.path != stockPicture { return .file(url) }
      return workspaceURL.map { .file($0) } ?? .unreadable("no desktop picture")
    }
    let provider = choice.provider
    if provider.hasSuffix(".color") {
      if let name = choice.config["systemColor"].flatMap({ ($0 as? [String: Any])?.keys.first }) {
        let file = URL(fileURLWithPath: "/System/Library/Desktop Pictures/Solid Colors/\(title(name)).png")
        return FileManager.default.fileExists(atPath: file.path) ? .file(file) : .unreadable("colour \(name)")
      }
      if let colour = customColour(choice.options) { return .colour(colour) }
      return .unreadable("custom colour")
    }
    if let file = choice.files.first, let url = fileURL(file) { return .file(url) }
    if let url = workspaceURL, url.path != stockPicture { return .file(url) }
    return .unreadable(provider)
  }

  // MARK: The settings file

  private struct Choice {
    let provider: String
    let config: [String: Any]
    let options: [String: Any]
    let files: [Any]
  }

  /// The screen's desktop choice: one for every screen and Space if set, else the screen's own, else the system's.
  private static func choice(for screen: NSScreen) -> Choice? {
    let url = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
    guard let data = try? Data(contentsOf: url),
          let store = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
    var entries: [Any?] = [store["AllSpacesAndDisplays"]]
    if let uuid = displayUUID(screen) { entries.append((store["Displays"] as? [String: Any])?[uuid]) }
    entries.append(store["SystemDefault"])
    for case let entry as [String: Any] in entries.compactMap({ $0 }) {
      guard let content = (entry["Desktop"] as? [String: Any])?["Content"] as? [String: Any],
            let first = (content["Choices"] as? [[String: Any]])?.first,
            let provider = first["Provider"] as? String else { continue }
      return Choice(provider: provider, config: plist(first["Configuration"]), options: plist(content["EncodedOptionValues"]),
                    files: first["Files"] as? [Any] ?? [])
    }
    return nil
  }

  private static func plist(_ value: Any?) -> [String: Any] {
    guard let data = value as? Data, !data.isEmpty,
          let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [:] }
    return dict
  }

  /// `values.customColor.color._0.color.components` (generic RGB).
  private static func customColour(_ options: [String: Any]) -> CGColor? {
    let path = ["values", "customColor", "color", "_0", "color"]
    var node: Any? = options
    for key in path { node = (node as? [String: Any])?[key] }
    guard let components = ((node as? [String: Any])?["components"] as? [NSNumber])?.map({ CGFloat(truncating: $0) }),
          components.count >= 3, let space = NSColorSpace.genericRGB.cgColorSpace else { return nil }
    return CGColor(colorSpace: space, components: components.count == 4 ? components : components + [1])
  }

  /// A picture choice's file: a URL string under `relative` (or the entry itself).
  private static func fileURL(_ file: Any) -> URL? {
    let string = (file as? [String: Any])?["relative"] as? String ?? file as? String
    guard let string, let url = URL(string: string) else { return nil }
    return url.isFileURL ? url : URL(fileURLWithPath: string)
  }

  /// "electricBlue" → "Electric Blue".
  private static func title(_ name: String) -> String {
    var words: [String] = []
    var word = ""
    for ch in name {
      if ch.isUppercase, !word.isEmpty { words.append(word); word = "" }
      word.append(ch)
    }
    if !word.isEmpty { words.append(word) }
    return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
  }

  private static func displayUUID(_ screen: NSScreen) -> String? {
    guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
          let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
    return CFUUIDCreateString(nil, uuid) as String
  }
}
#endif
