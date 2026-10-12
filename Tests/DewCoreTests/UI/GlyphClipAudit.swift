import AppKit
import SwiftUI
@testable import DewCore

/// Measures glyphs (SF Symbols, emoji, letters, custom symbols) against the box a view draws them in and the clip
/// around that box, by rendering them off-screen (`ImageRenderer`, no window) and looking at their pixels.
///
/// A site configuration is "a glyph of this style in a box this big, with this clip around it". `measure` renders the
/// glyph unclipped in its box with a wide transparent margin, then counts the glyph's opaque pixels that fall outside
/// the clip shape: those are the pixels the app cuts off.
@MainActor
enum GlyphClipAudit {
  static let scale: CGFloat = 2
  /// Ink = pixels at least this opaque (anti-aliased fringes below it don't count as lost).
  static let inkAlpha = 0.35

  struct Style: Hashable {
    var pointSize: CGFloat
    var weight: Font.Weight = .regular
    var design: Font.Design = .default
    /// Resizable template image fitted into the box.
    var fitted = false
    var font: Font { .system(size: pointSize, weight: weight, design: design) }

    var label: String {
      let w: String
      switch weight {
      case .medium: w = " medium"
      case .semibold: w = " semibold"
      case .bold: w = " bold"
      default: w = ""
      }
      return "\(Self.number(pointSize)) pt\(w)\(fitted ? ", fitted" : "")"
    }

    static func number(_ v: CGFloat) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
  }

  enum ClipKind: Hashable {
    case rect
    case rounded(CGFloat)
    case circle
  }

  /// A clip in the glyph box's coordinates (origin = the box's top-left corner).
  struct Clip: Hashable {
    var rect: CGRect
    var kind: ClipKind = .rect

    static func box(_ size: CGSize, _ kind: ClipKind = .rect) -> Clip { Clip(rect: CGRect(origin: .zero, size: size), kind: kind) }

    /// A `size` clip centred on the box (button styles around a label).
    static func centered(_ size: CGSize, in box: CGSize, _ kind: ClipKind = .rect) -> Clip {
      Clip(rect: CGRect(x: (box.width - size.width) / 2, y: (box.height - size.height) / 2, width: size.width, height: size.height),
           kind: kind)
    }

    var path: Path {
      switch kind {
      case .rect: return Path(rect)
      case .rounded(let r): return Path(roundedRect: rect, cornerRadius: min(r, rect.width / 2, rect.height / 2), style: .circular)
      case .circle: return Path(ellipseIn: rect)
      }
    }

    var label: String {
      let size = "\(Style.number(rect.width)) × \(Style.number(rect.height))"
      switch kind {
      case .rect: return "rect \(size)"
      case .rounded(let r): return "r\(Style.number(r)) \(size)"
      case .circle: return "circle \(size)"
      }
    }

    func contains(_ p: CGPoint, path: Path) -> Bool {
      guard rect.contains(p) else { return false }
      switch kind {
      case .rect: return true
      case .rounded(let r):
        if rect.insetBy(dx: r, dy: 0).contains(p) || rect.insetBy(dx: 0, dy: r).contains(p) { return true }
        return path.contains(p)
      case .circle: return path.contains(p)
      }
    }
  }

  /// How a site draws a glyph.
  struct Config {
    var style: Style
    /// `nil`: the glyph's own layout size, or no frame.
    var box: CGSize?
    var alignment: Alignment = .center
    /// Scale inside the clip (the 1.2 hover scale of `TopBarButtonStyle`).
    var innerScale: CGFloat = 1
    /// Clip for the box actually used (the glyph's own size when `box` is nil); nil = nothing clips near the glyph.
    var clip: ((CGSize) -> Clip)?

    var description: String {
      let box = box.map { "\(Style.number($0.width)) × \(Style.number($0.height)) box" } ?? "own size"
      let scale = innerScale == 1 ? "" : ", ×\(Style.number(innerScale)) inside the clip"
      return "\(style.label), \(box)\(scale)"
    }
  }

  struct Measurement {
    var icon: String
    /// Layout box actually used.
    var box: CGSize
    /// Ink bounds in box coordinates (points).
    var ink: CGRect
    var clip: Clip?
    /// Opaque pixels outside the clip (at `scale`).
    var lostPixels: Int
    /// How far past the clip the ink reaches (points; 0 when nothing is lost).
    var overflow: CGFloat
    var clipped: Bool { lostPixels >= 2 && overflow >= 0.5 }
  }

  // MARK: Glyphs

  /// Custom asset symbols are written `custom:<name>`.
  static let customPrefix = "custom:"

  /// The glyph a string icon renders as (`IconTextKind`), as the app draws it.
  @ViewBuilder
  static func glyph(_ icon: String, style: Style) -> some View {
    if icon.hasPrefix(customPrefix) {
      DewImage.symbol(String(icon.dropFirst(customPrefix.count))).font(style.font)
    } else {
      switch IconTextKind.classify(icon) {
      case .emoji(let emoji):
        Text(emoji).font(style.font)
      case .custom(let symbol):
        DewImage.symbol(symbol).font(style.font)
      case .symbol(let symbol):
        if style.fitted {
          Image(systemName: symbol).renderingMode(.template).resizable().aspectRatio(contentMode: .fit).font(style.font)
        } else {
          Image(systemName: symbol).font(style.font)
        }
      }
    }
  }

  /// Layout size of the glyph on its own (no frame), at `scale` (layout snaps to the pixel grid: `puzzlepiece.fill` at
  /// 20 pt is 33 pt wide at 1×, 33.5 at 2×, as on a Retina screen).
  static func naturalSize(_ icon: String, style: Style) -> CGSize {
    var size = CGSize.zero
    let renderer = ImageRenderer(content: glyph(icon, style: style))
    renderer.scale = scale
    renderer.render { s, _ in size = s }
    return size
  }

  static func margin(for style: Style) -> CGFloat { max(24, style.pointSize * 1.5) }

  static func boxSize(_ icon: String, config: Config) -> CGSize {
    config.box ?? naturalSize(icon, style: config.style)
  }

  /// The glyph as `config` draws it, unclipped, `margin` of transparent room around its box.
  static func unclippedView(_ icon: String, config: Config, box: CGSize) -> some View {
    glyph(icon, style: config.style)
      .foregroundStyle(Color.black)
      .frame(width: box.width, height: box.height, alignment: config.alignment)
      .scaleEffect(config.innerScale)
      .padding(margin(for: config.style))
  }

  static func measure(_ icon: String, config: Config) -> Measurement? {
    let box = boxSize(icon, config: config)
    let margin = margin(for: config.style)
    guard let image = render(unclippedView(icon, config: config, box: box),
                             size: CGSize(width: box.width + 2 * margin, height: box.height + 2 * margin)) else { return nil }
    return measure(image, icon: icon, box: box, margin: margin, clip: config.clip?(box))
  }

  /// Bounds (points) of the pixels at least `inkAlpha` as opaque as the image's most opaque one: the glyph's ink,
  /// whatever the colour's own opacity (`IconGlyph` with no colour draws in `.primary`, which isn't opaque).
  static func inkBounds(_ image: RenderedImage) -> CGRect? {
    var peak = 0.0
    for y in 0..<image.height { for x in 0..<image.width { peak = max(peak, image.alpha(x: x, y: y)) } }
    guard peak > 0 else { return nil }
    return image.boundingBox { $0.alpha >= inkAlpha * peak }
  }

  /// Ink of `image` (the box at `margin` from its top-left) against `clip`.
  static func measure(_ image: RenderedImage, icon: String, box: CGSize, margin: CGFloat, clip: Clip?) -> Measurement? {
    guard let ink = inkBounds(image) else { return nil }
    var lost = 0
    var overflow: CGFloat = 0
    if let clip {
      let shifted = Clip(rect: clip.rect.offsetBy(dx: margin, dy: margin), kind: clip.kind)
      let path = shifted.path
      let x0 = Int((ink.minX * image.scale).rounded(.down)), x1 = Int((ink.maxX * image.scale).rounded(.up))
      let y0 = Int((ink.minY * image.scale).rounded(.down)), y1 = Int((ink.maxY * image.scale).rounded(.up))
      for y in max(0, y0)..<min(image.height, y1) {
        for x in max(0, x0)..<min(image.width, x1) where image.alpha(x: x, y: y) >= inkAlpha {
          let p = CGPoint(x: (CGFloat(x) + 0.5) / image.scale, y: (CGFloat(y) + 0.5) / image.scale)
          guard !shifted.contains(p, path: path) else { continue }
          lost += 1
          let r = shifted.rect
          let dx = max(r.minX - p.x, p.x - r.maxX, 0)
          let dy = max(r.minY - p.y, p.y - r.maxY, 0)
          overflow = max(overflow, max(dx, dy, 0.25) + 0.5 / image.scale)
        }
      }
    }
    return Measurement(icon: icon, box: box, ink: ink.offsetBy(dx: -margin, dy: -margin), clip: clip,
                       lostPixels: lost, overflow: overflow)
  }

  // MARK: Rendering

  static func render(_ view: some View, size: CGSize) -> RenderedImage? {
    let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height)
      .environment(\.colorScheme, .light))
    renderer.scale = scale
    renderer.isOpaque = false
    guard let image = renderer.cgImage else { return nil }
    return RenderedImage(image, scale: scale)
  }

  static func cgImage(_ view: some View, scale: CGFloat = 6) -> CGImage? {
    let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
    renderer.scale = scale
    renderer.isOpaque = false
    return renderer.cgImage
  }

  static func writePNG(_ image: CGImage, to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
  }

  // MARK: Symbol sets

  /// Repository root (this file is `Tests/DewCoreTests/UI/GlyphClipAudit.swift`).
  static var repositoryRoot: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  /// Every string literal passed as an icon in `Sources/` (`.symbol("…")`, `.custom("…")`, `systemName: "…"`,
  /// `icon: "…"`, `icon = "…"`, `emoji: "…"`), resolved like the app resolves them: SF Symbols that exist, emoji,
  /// letters.
  static func sourceLiteralIcons() -> [String] {
    let patterns = [#"\.symbol\("([^"\\]+)"\)"#, #"systemName: "([^"\\]+)""#, #"icon: "([^"\\]+)""#, #"icon = "([^"\\]+)""#,
                    #"\.icon\("([^"\\]+)""#, #"emoji: "([^"\\]+)""#, #"return "([^"\\ ]+)""#, #"case \.[a-zA-Z]+: "([^"\\ ]+)""#]
    let regexes = patterns.compactMap { try? NSRegularExpression(pattern: $0) }
    let custom = try? NSRegularExpression(pattern: #"\.custom\("([^"\\]+)"\)"#)
    var found = Set<String>()
    let sources = repositoryRoot.appendingPathComponent("Sources")
    let enumerator = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
    while let url = enumerator?.nextObject() as? URL {
      guard url.pathExtension == "swift", let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
      let range = NSRange(text.startIndex..., in: text)
      for regex in regexes {
        for match in regex.matches(in: text, range: range) {
          guard let r = Range(match.range(at: 1), in: text) else { continue }
          let value = String(text[r])
          if isSymbolOrEmoji(value) { found.insert(value) }
        }
      }
      for match in custom?.matches(in: text, range: range) ?? [] {
        guard let r = Range(match.range(at: 1), in: text) else { continue }
        found.insert(customPrefix + String(text[r]))
      }
    }
    return found.sorted()
  }

  /// SF Symbols that exist and emoji (not letters: a stray one-letter literal isn't an icon).
  static func isSymbolOrEmoji(_ icon: String) -> Bool {
    IconTextKind.isSingleEmoji(icon) || icon.count > 1 && IconText.isSFSymbol(icon)
  }

  /// Every SF Symbol on this Mac, in the order of the SF Symbols app (CoreGlyphs `symbol_order.plist`): what SigmaOS's
  /// workspace icon picker offered, so what imported workspaces can use.
  static func allSystemSymbols() -> [String] {
    _ = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
    guard let bundle = Bundle(identifier: "com.apple.CoreGlyphs"),
          let url = bundle.url(forResource: "symbol_order", withExtension: "plist"),
          let names = NSArray(contentsOf: url) as? [String] else { return [] }
    return names.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }
  }

  /// Emoji a workspace can use: the picker's (bundled `SidebarEmojis.tsv`, one per 12 to keep the run short, plus the
  /// Favorites row) and the "Surprise me" names.
  static func workspaceEmoji(every stride: Int = 12) -> [String] {
    let favorites = ["🐵", "💼", "📖", "💻", "💬", "📆", "🧬", "❤️", "✉️", "🧭", "🦄", "🎲", "📈", "✅", "📝", "👀", "🥑",
                     "🧠", "🚀", "😇"]
    var out = favorites
    let tsv = repositoryRoot.appendingPathComponent("Sources/DewApp/Sidebar/Rows/Resources/SidebarEmojis.tsv")
    if let text = try? String(contentsOf: tsv, encoding: .utf8) {
      let emoji = text.split(separator: "\n").compactMap { $0.split(separator: "\t").first.map(String.init) }
      out += emoji.enumerated().filter { $0.offset % stride == 0 }.map(\.element)
    }
    let names = repositoryRoot.appendingPathComponent("Sources/DewCore/Services/RandomWorkspaceNames.swift")
    if let text = try? String(contentsOf: names, encoding: .utf8) {
      out += text.map(String.init).filter { IconTextKind.isSingleEmoji($0) }
    }
    var seen = Set<String>()
    return out.filter { IconTextKind.isSingleEmoji($0) && seen.insert($0).inserted }
  }

  /// Letters/digits (drawn as `<x>.circle.fill`, the default workspace icon).
  static let letterIcons = (Array("abcdefghijklmnopqrstuvwxyz0123456789")).map(String.init)
}
