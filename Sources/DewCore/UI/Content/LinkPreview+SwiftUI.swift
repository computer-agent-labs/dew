import AppKit
import SwiftUI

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
        .truncationMode(truncation == .middle ? .middle : .tail)
        .frame(minWidth: segment.text.count > 4 ? 20 : nil)
        .layoutPriority(-segment.shrinkPriority)
    } else {
      styled.lineLimit(1)
    }
  }
}
