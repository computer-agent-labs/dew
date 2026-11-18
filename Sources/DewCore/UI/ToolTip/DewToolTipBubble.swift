import AppKit
import SwiftUI

/// The tooltip in its window: the body on its bubble, with the room around it for the emboss's shadow.
struct DewToolTipBubble: View {
  let rows: [DewToolTip]
  let lines: Int

  var body: some View {
    DewToolTipBody(rows: rows, lines: lines)
      .background { DewToolTipBackground() }
      .padding(DewToolTipMetrics.pad)
  }
}

/// The bubble (no tip): the toasts' and the update card's look. On the glass frame, the frame's glass with the page
/// rows' emboss (the thin light along the top and right side, the soft shadow down and right, outside the bubble only).
/// Where the frame is solid (full screen, before macOS 26), the frame colour with the same emboss and the toasts'
/// hairline: a tooltip floats over pages, so it is never see-through there, and a page of the frame's own colour still
/// shows its edge.
/// A page's preview card (`PageHoverCard`) is the same bubble at a floating card's corner.
public struct DewToolTipBackground: View {
  @Environment(Palette.self) private var palette: Palette?
  private let radius: CGFloat

  public init(cornerRadius: CGFloat = DewToolTipMetrics.cornerRadius) {
    radius = cornerRadius
  }

  public var body: some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    Group {
      if let palette {
        if palette.glassFrame {
          FrameGlass(fill: palette.background, shape: shape, fillOpacity: palette.incognito ? InkGlass.glassFillOpacity : nil)
            .maxGlassRim(shape)
        } else {
          solid(palette.background, in: shape)
        }
      } else if #available(macOS 26, *) {
        // No palette: a panel outside Dew's windows (the permission guide over System Settings).
        FrameGlass(fill: Color(nsColor: .windowBackgroundColor), shape: shape)
          .maxGlassRim(shape)
      } else {
        solid(Color(nsColor: .windowBackgroundColor), in: shape)
      }
    }
    .embossed(cornerRadius: radius)
  }

  private func solid(_ fill: Color, in shape: RoundedRectangle) -> some View {
    shape.fill(fill)
      .overlay(shape.strokeBorder(Color.primary.opacity(0.3), lineWidth: 0.5))
  }
}

/// Tooltip body: rows of an icon, a title and key caps, sharing the widest row's width; padding 10, min height 35. A
/// title wraps past `DewToolTipMetrics.maxTextWidth` (a "?" icon's explanation, a long page title), up to `lines`
/// lines; next to key caps up to 3 (a workspace's name, the title an extension gives its button).
struct DewToolTipBody: View {
  let rows: [DewToolTip]
  var lines = 8

  var body: some View {
    let showSpacer = rows.contains { !$0.shortcut.isEmpty }
    VStack(alignment: .center, spacing: 0) {
      ForEach(Array(rows.enumerated()), id: \.offset) { _, tip in
        HStack(spacing: 0) {
          if let icon = tip.icon {
            Image(systemName: icon)
              .foregroundStyle(Color.primary)
              .frame(width: 20)
              .padding(.trailing, 5)
          }
          if Self.wraps(tip.title, markdown: tip.markdown) {
            title(tip)
              .lineLimit(tip.shortcut.isEmpty ? lines : min(lines, 3))
              .multilineTextAlignment(.leading)
              .frame(width: DewToolTipMetrics.maxTextWidth, alignment: .leading)
              .fixedSize(horizontal: false, vertical: true)
          } else {
            title(tip)
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: true)
          }
          if showSpacer {
            Spacer()
          }
          ForEach(Array(ShortcutModifiers.menuOrdered(tip.shortcut).enumerated()), id: \.offset) { _, key in
            DewKeyCap(key: key, size: 20, style: tip.keyCapStyle)
          }
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, minHeight: showSpacer ? 26 : nil)
      }
    }
    .fixedSize()
    .padding(.horizontal, 10)
    // A wrapped text gets the room above and below that one line has in the 35 pt bubble.
    .padding(.vertical, showSpacer ? 2 : 6)
    .frame(minHeight: 35)
  }

  private func title(_ tip: DewToolTip) -> Text {
    (tip.markdown ? Text(LocalizedStringKey(tip.title)) : Text(verbatim: tip.title))
      .font(.system(size: Self.fontSize))
      .foregroundStyle(Color.primary)
  }

  private static let fontSize: CGFloat = 13

  /// The title is wider than a tooltip's text gets on one line (measured as AppKit draws the same font; a markdown
  /// title without its marks).
  static func wraps(_ title: String, markdown: Bool = false) -> Bool {
    let text = markdown ? title.filter { !"*_`".contains($0) } : title
    return text.contains("\n")
      || (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize)]).width > DewToolTipMetrics.maxTextWidth
  }
}
