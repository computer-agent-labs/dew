import Foundation

/// When to check again after a background update check failed (the Mac fell asleep mid-download, the network
/// dropped): 5 minutes, then twice as long each time, never longer than Sparkle's own hourly check.
public struct UpdateRetry: Sendable {
  public private(set) var failures = 0

  public init() {}

  /// Records a failure; returns the wait before the next try.
  public mutating func failed() -> Duration {
    failures += 1
    return .seconds(min(5 * 60 * (1 << min(failures - 1, 4)), 60 * 60))
  }

  public mutating func succeeded() { failures = 0 }
}

/// The newest release in the update feed (Sparkle appcast) that Sparkle would install on this Mac: the highest
/// `sparkle:version` (`CFBundleVersion`) among items that aren't informational, need no newer macOS
/// (`sparkle:minimumSystemVersion`) and, when they need `arm64` (`sparkle:hardwareRequirements`, the only requirement
/// Sparkle knows), run on Apple silicon. An item Sparkle would turn down would otherwise replace the waiting update with
/// nothing, every hour. Used only to notice a newer build while a downloaded one waits for the restart; Sparkle reads
/// (and verifies) the feed again before anything downloads.
public enum AppcastFeed {
  public struct Release: Equatable, Sendable {
    public var build: Int
    /// `sparkle:shortVersionString` ("0.0.4"), or the build when the item has none.
    public var version: String
  }

  public static func newestRelease(in data: Data,
                                   systemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                                   appleSilicon: Bool = isAppleSilicon) -> Release? {
    let reader = Reader()
    let parser = XMLParser(data: data)
    parser.delegate = reader
    guard parser.parse() else { return nil }
    return reader.items
      .filter { item in
        !item.informational && (appleSilicon || !item.needsARM64)
          && (item.minimumSystemVersion.map { !isNewer($0, than: systemVersion) } ?? true)
      }
      .compactMap { item in item.build.map { Release(build: $0, version: item.version ?? String($0)) } }
      .max { $0.build < $1.build }
  }

  /// Apple silicon, even for a process under Rosetta (Sparkle asks the same way).
  public static var isAppleSilicon: Bool {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
  }

  /// "15.0" against the running macOS.
  static func isNewer(_ version: String, than system: OperatingSystemVersion) -> Bool {
    let parts = version.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
    let mine = [system.majorVersion, system.minorVersion, system.patchVersion]
    for (theirs, ours) in zip(parts.prefix(3), mine) where theirs != ours { return theirs > ours }
    return false
  }

  private struct Item {
    var build: Int?
    var version: String?
    var minimumSystemVersion: String?
    var needsARM64 = false
    var informational = false
  }

  private final class Reader: NSObject, XMLParserDelegate {
    var items: [Item] = []
    private var item: Item?
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
      text = ""
      if name == "item" { item = Item() }
      // Older feeds put the version on the enclosure.
      if name == "enclosure", var enclosing = item, enclosing.build == nil, let build = attributes["sparkle:version"] {
        enclosing.build = Int(build)
        enclosing.version = enclosing.version ?? attributes["sparkle:shortVersionString"]
        item = enclosing
      }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
      let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
      switch name {
      case "sparkle:version": item?.build = Int(value)
      case "sparkle:shortVersionString": item?.version = value
      case "sparkle:minimumSystemVersion": item?.minimumSystemVersion = value
      case "sparkle:hardwareRequirements":
        item?.needsARM64 = value.lowercased().split(whereSeparator: { $0 == "," || $0.isWhitespace }).contains("arm64")
      case "sparkle:informationalUpdate": item?.informational = true
      case "item":
        if let item { items.append(item) }
        item = nil
      default: break
      }
      text = ""
    }
  }
}
