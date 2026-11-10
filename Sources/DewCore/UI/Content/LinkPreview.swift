import AppKit
import SwiftUI

/// Preferences › Advanced "Preview URL": while a
/// link is hovered, a pill at the page's bottom-left shows where it goes. It moves to the right while the pointer is in
/// the bottom-left corner it would cover.
public enum LinkPreview {
  public struct Segment: Equatable, Sendable {
    public enum Style: Sendable { case secondary, emphasis, strong }
    public var text: String
    public var style: Style
    /// Shrinks first, with a minimum width of 20 pt when longer than 4
    /// characters.
    public var truncation: Text.TruncationMode?
    public var shrinkPriority: Double = 0

    public init(_ text: String, _ style: Style, truncation: Text.TruncationMode? = nil, shrinkPriority: Double = 0) {
      self.text = text
      self.style = style
      self.truncation = truncation
      self.shrinkPriority = shrinkPriority
    }
  }

  /// ⌘ opens the link as a subpage, ⇧ in the split screen.
  public static func suffix(_ modifiers: ShortcutModifiers) -> String {
    if modifiers.contains(.command) { return " as a subpage" }
    if modifiers.contains(.shift) { return " in your split screen" }
    return ""
  }

  /// The pill's text for `link` hovered on `page`.
  public static func segments(link: URL, page: URL?, modifiers: ShortcutModifiers = []) -> [Segment] {
    let suffix = suffix(modifiers)
    if link.scheme == "mailto", let address = link.absoluteString.split(separator: ":", maxSplits: 1).dropFirst().first {
      return [Segment("Send email to ", .secondary), Segment(String(address), .strong)]
    }
    // Same page: the two URLs match once their fragments (from the first "#") are dropped.
    if let page, let fragment = link.fragment?.removingPercentEncoding,
       link.absoluteString.prefix(while: { $0 != "#" }) == page.absoluteString.prefix(while: { $0 != "#" }) {
      return [Segment("Go to ", .secondary), Segment("#\(fragment)", .emphasis), Segment(" on this page", .secondary)]
        + (suffix.isEmpty ? [] : [Segment(suffix, .emphasis)])
    }
    guard var components = URLComponents(url: link, resolvingAgainstBaseURL: false) else { return [] }
    let query = components.query
    let fragment = components.fragment
    components.path = ""
    components.query = nil
    components.fragment = nil
    guard let origin = components.url?.absoluteString else { return [] }
    var result = [Segment(origin, .emphasis)]
    let path = link.path.isEmpty ? "/" : link.path
    if path != "/" {
      let directory = (path as NSString).deletingLastPathComponent
      if directory != "/" && !directory.isEmpty {
        result.append(Segment(directory, .secondary, truncation: .middle, shrinkPriority: 1))
      }
      result.append(Segment("/\((path as NSString).lastPathComponent)", .secondary))
    }
    if let query {
      result.append(Segment("?\(query)", .secondary, truncation: .tail, shrinkPriority: 2))
    }
    if let fragment {
      result.append(Segment("#\(fragment)", .secondary))
    }
    if !suffix.isEmpty { result.append(Segment(suffix, .emphasis)) }
    return result
  }

  /// The pill moves right while the pointer is in the bottom 40 pt of the left half of the page.
  public static func movesRight(pointer: CGPoint?, in size: CGSize) -> Bool {
    guard let pointer else { return false }
    return pointer.x >= 0 && pointer.x < size.width / 2 && pointer.y <= size.height && pointer.y > size.height - 40
  }
}

/// The pill: 12 pt text, the site's icon once loaded, palette background r6 with the three
/// shadows, 6 pt from the page's edges, at most 350 wide.
public struct LinkPreviewBubble: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  public let link: URL
  public let page: URL?
  public var modifiers: ShortcutModifiers
  public var icon: NSImage?
  public var movesRight: Bool
  /// Drawn behind the bubble instead of the theme colour (the app's glass from macOS 26).
  public var surface: AnyView?

  public init(link: URL, page: URL?, modifiers: ShortcutModifiers = [], icon: NSImage? = nil, movesRight: Bool = false,
              surface: AnyView? = nil) {
    self.link = link
    self.page = page
    self.modifiers = modifiers
    self.icon = icon
    self.movesRight = movesRight
    self.surface = surface
  }

  public var body: some View {
    HStack(spacing: 0) {
      if movesRight { Spacer(minLength: 0) }
      HStack(spacing: 5) {
        if let icon {
          Image(nsImage: icon)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(height: 14)
            .clipped()
        }
        HStack(spacing: 0) {
          ForEach(Array(LinkPreview.segments(link: link, page: page, modifiers: modifiers).enumerated()), id: \.offset) { _, segment in
            text(segment)
          }
        }
        .font(.system(size: 12))
        .multilineTextAlignment(.leading)
      }
      .padding(8)
      .background { if let surface { surface } else { theme.background } }
      .smoothCornerRadius(6)
      // A surface (glass) brings its own shadow: one under it showed through.
      .shadow(color: Color.heavyShadow.opacity(surface == nil ? 0.1 : 0), radius: 48, x: 0, y: 13)
      .shadow(color: Color.heavyShadow.opacity(surface == nil ? 0.2 : 0), radius: 15, x: 0, y: 8)
      .shadow(color: Color.heavyShadow.opacity(surface == nil ? 0.42 : 0), radius: 3, x: 0, y: 0)
      .padding(6)
      .e2eFrame("page.linkPreview")
      .frame(maxWidth: 350, alignment: .leading)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    .allowsHitTesting(false)
    .accessibilityIdentifier("page.linkPreview")
  }

  @ViewBuilder
  private func text(_ segment: LinkPreview.Segment) -> some View {
    let base = Text(segment.text)
    let styled: Text = {
      switch segment.style {
      case .secondary: return base.foregroundColor(.secondary)
      case .emphasis: return base.foregroundColor(.primary.opacity(0.7)).fontWeight(.medium)
      case .strong: return base.foregroundColor(.primary).fontWeight(.medium)
      }
    }()
    if let truncation = segment.truncation {
      styled
        .lineLimit(1)
        .truncationMode(truncation)
        .frame(minWidth: segment.text.count > 4 ? 20 : nil)
        .layoutPriority(-segment.shrinkPriority)
    } else {
      styled.lineLimit(1)
    }
  }
}
