import SwiftUI

/// Geometry of the floating tab-drag preview.
///
/// The panel leaves room for everything the preview draws past its cards: the row card's shadow, the stacked card
/// behind a multi-drag and the count badge centred on the card's right edge. The first port clipped the row to the
/// card's own rectangle and made the panel exactly as wide as the card, so the badge was cut to a sliver, the stacked
/// card disappeared and the shadow only showed in the card's corners (a light box behind the rounded card).
public enum TabDragPreviewLayout {
  public static let rowHeight: CGFloat = Metrics.tabPillHeight
  public static let rowCornerRadius: CGFloat = 10
  /// Stacked card behind a multi-drag row (old `offset = 5`).
  public static let rowStackOffset: CGFloat = 5
  public static let badgeDiameter: CGFloat = 20
  /// Room beside the row card (old row frame `tabPreviewWidth + 20`): the badge, centred on the card's right edge and
  /// top-aligned with it, overhangs by half its diameter; 2 pt more keep its antialiased edge off the panel's edge.
  public static let rowSideInset: CGFloat = badgeDiameter / 2 + 2
  /// Room above the row card for its shadow (the old panel started at the card's top edge and cut it off).
  public static let rowTopInset: CGFloat = 8
  /// Mini-window mock shown once the pointer leaves the window (old 170 × (175 − 10), r `APP_CORNER_RADIUS − 3`).
  public static let miniWindowSize = CGSize(width: 170, height: 165)
  public static let miniWindowCornerRadius: CGFloat = 5
  /// Stacked mini-window behind a multi-drag (old `offset = 8`).
  public static let miniWindowStackOffset: CGFloat = 8
  /// Badge inset from the mini window's top-right corner (old: 7 pt inside the 180 pt frame around the 170 pt window).
  public static let miniWindowBadgeInset: CGFloat = 2
  /// The old panel put the mini window 10 pt below the row's top.
  public static let miniWindowTop: CGFloat = rowTopInset + 10
  /// Room past the cards for their `radius: 3` shadows (they fade out within ~5.5 pt).
  public static let shadowMargin: CGFloat = 8

  /// Row card width: `min(250, sidebar − 58)`, at least 120.
  public static func rowWidth(sidebarWidth: CGFloat) -> CGFloat {
    min(250, max(120, sidebarWidth - 58))
  }

  /// Panel size for a row card `rowWidth` wide (the mini window and its stacked copy fit as well).
  public static func panelSize(rowWidth: CGFloat) -> CGSize {
    let miniWidth = miniWindowSize.width + 2 * (miniWindowStackOffset + shadowMargin)
    return CGSize(width: max(rowWidth + 2 * rowSideInset, miniWidth),
                  height: miniWindowTop + miniWindowSize.height + miniWindowStackOffset + shadowMargin)
  }

  /// Distance from the panel's top edge down to the cursor: the row card's vertical midpoint (old panel origin
  /// `mouse − (w/2, h − 18)` with the card at the panel's top).
  public static let cursorOffsetFromTop: CGFloat = rowTopInset + rowHeight / 2

  /// Row card frame in panel coordinates (top-left origin); the row is centred horizontally.
  public static func rowCardFrame(rowWidth: CGFloat) -> CGRect {
    let panel = panelSize(rowWidth: rowWidth)
    return CGRect(x: (panel.width - rowWidth) / 2, y: rowTopInset, width: rowWidth, height: rowHeight)
  }

  /// Count badge frame in panel coordinates: centred on the row card's right edge, top-aligned with the card.
  public static func rowBadgeFrame(rowWidth: CGFloat) -> CGRect {
    let card = rowCardFrame(rowWidth: rowWidth)
    return CGRect(x: card.maxX - badgeDiameter / 2, y: card.minY, width: badgeDiameter, height: badgeDiameter)
  }

  /// Mini-window frame in panel coordinates (centred horizontally).
  public static func miniWindowFrame(rowWidth: CGFloat) -> CGRect {
    let panel = panelSize(rowWidth: rowWidth)
    return CGRect(x: (panel.width - miniWindowSize.width) / 2, y: miniWindowTop,
                  width: miniWindowSize.width, height: miniWindowSize.height)
  }
}

/// Multi-drag count: a 20 pt accent circle with the number in 14 pt background colour.
public struct DragCountBadge: View {
  public let count: Int
  @Environment(Palette.self) private var palette

  public init(count: Int) { self.count = count }

  public var body: some View {
    Text(String(count))
      .font(.system(size: 14))
      .foregroundStyle(palette.background)
      .frame(width: TabDragPreviewLayout.badgeDiameter, height: TabDragPreviewLayout.badgeDiameter)
      .background(palette.accent)
      .clipShape(Circle())
  }
}

/// The floating tab-drag preview, sized to `TabDragPreviewLayout.panelSize`.
///
/// Inside the window: the row card (36 pt, `rowWidth` wide, palette background, r10 continuous, shadow primary@0.2 r3).
/// A multi-drag (`count > 1`) adds a plain card behind it offset (5, 5) and the count badge on the card's top-right
/// corner. Outside the window it morphs (`.spring()`) into a mini-window mock with a stacked copy offset (8, 8) and the
/// badge inside its top-right corner. `showsStack` slides the stacked card out and fades the badge in; the caller sets
/// it one run loop after the preview appears so both animate in.
public struct TabDragPreview<Icon: View>: View {
  public let title: String
  public let rowWidth: CGFloat
  /// Pages being dragged (the dragged page, its children and the multi-selection).
  public let count: Int
  public let isOutsideWindow: Bool
  public let showsStack: Bool
  /// Favicon at the given point size.
  public let icon: (CGFloat) -> Icon
  @Environment(Palette.self) private var palette

  public init(title: String, rowWidth: CGFloat, count: Int, isOutsideWindow: Bool, showsStack: Bool,
              @ViewBuilder icon: @escaping (CGFloat) -> Icon) {
    self.title = title
    self.rowWidth = rowWidth
    self.count = count
    self.isOutsideWindow = isOutsideWindow
    self.showsStack = showsStack
    self.icon = icon
  }

  private typealias L = TabDragPreviewLayout
  private var isMulti: Bool { count > 1 }

  public var body: some View {
    let panel = L.panelSize(rowWidth: rowWidth)
    ZStack(alignment: .top) {
      if !isOutsideWindow {
        row
          .padding(.top, L.rowTopInset)
          .transition(.maskedScaleY(anchor: .top).combined(with: .opacity))
      } else {
        miniWindowStack
          .padding(.top, L.miniWindowTop)
          .transition(.scale(scale: 0.3, anchor: .top).combined(with: .opacity))
      }
    }
    .frame(width: panel.width, height: panel.height, alignment: .top)
    .animationWrapper(.spring(), value: isOutsideWindow)
  }

  // MARK: Row (inside the window)

  private var row: some View {
    ZStack(alignment: .topLeading) {
      if isMulti {
        RoundedRectangle(cornerRadius: L.rowCornerRadius, style: .continuous)
          .fill(palette.background)
          .shadow(color: .primary.opacity(0.2), radius: 3)
          .frame(width: rowWidth, height: L.rowHeight)
          .offset(x: showsStack ? L.rowStackOffset : 0, y: showsStack ? L.rowStackOffset : 0)
      }
      rowCard
      if isMulti {
        DragCountBadge(count: count)
          .offset(x: rowWidth - L.badgeDiameter / 2)
          .opacity(showsStack ? 1 : 0)
          .animationWrapper(.spring(response: 0.1, blendDuration: 0.2), value: showsStack)
      }
    }
    .padding(.horizontal, L.rowSideInset)
    .frame(width: rowWidth + 2 * L.rowSideInset, height: L.rowHeight, alignment: .topLeading)
  }

  private var rowCard: some View {
    HStack(spacing: 5) {
      icon(Metrics.faviconSize)
        .frame(width: Metrics.leftIconWidth)
      Text(title)
        .font(.body)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 0)
    }
    .padding(.leading, 5)
    .padding(.trailing, 10)
    .frame(width: rowWidth, height: L.rowHeight)
    .background(
      RoundedRectangle(cornerRadius: L.rowCornerRadius, style: .continuous)
        .fill(palette.background)
        .shadow(color: .primary.opacity(0.2), radius: 3)
    )
  }

  // MARK: Mini window (outside the window)

  private var miniWindowStack: some View {
    ZStack(alignment: .topTrailing) {
      if isMulti {
        RoundedRectangle(cornerRadius: L.miniWindowCornerRadius)
          .fill(palette.background)
          .shadow(color: .primary.opacity(0.3), radius: 3)
          .frame(width: L.miniWindowSize.width, height: L.miniWindowSize.height)
          .offset(x: showsStack ? L.miniWindowStackOffset : 0, y: showsStack ? L.miniWindowStackOffset : 0)
      }
      miniWindow
      if isMulti {
        DragCountBadge(count: count)
          .padding([.top, .trailing], L.miniWindowBadgeInset)
          .opacity(showsStack ? 1 : 0)
          .animationWrapper(.spring(response: 0.1, blendDuration: 0.2), value: showsStack)
      }
    }
  }

  private var miniWindow: some View {
    VStack(spacing: 10) {
      HStack(spacing: 4) {
        Circle().fill(Color.accentComplement).frame(width: 7, height: 7)
        Circle().fill(Color.accentMain).frame(width: 7, height: 7)
        Circle().fill(Color.accentSide).frame(width: 7, height: 7)
        Spacer()
      }
      .padding(8)
      Spacer(minLength: 0)
      icon(30)
      Text(title)
        .font(.caption)
        .lineLimit(2)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 10)
      Spacer(minLength: 0)
    }
    .frame(width: L.miniWindowSize.width, height: L.miniWindowSize.height)
    .background(RoundedRectangle(cornerRadius: L.miniWindowCornerRadius).fill(Color.staticBackground.darken(by: 0.2)))
    .shadow(color: .primary.opacity(0.2), radius: 3)
  }
}

// MARK: - Masked scale transition

extension AnyTransition {
  /// Old `maskedScale(x:y:anchor:)`: the view is revealed / hidden by a mask that scales from `anchor`.
  static func maskedScaleY(anchor: UnitPoint) -> AnyTransition {
    .modifier(active: MaskedScaleY(scale: 0.0001, anchor: anchor), identity: MaskedScaleY(scale: 1, anchor: anchor))
  }
}

/// The mask reaches `bleed` past the view's bounds: the identity state stays applied while the view is shown, and a
/// mask (or clip) the size of the view would cut off whatever overhangs it (shadow, stacked card, count badge).
struct MaskedScaleY: ViewModifier {
  static let bleed: CGFloat = 40
  let scale: CGFloat
  let anchor: UnitPoint

  func body(content: Content) -> some View {
    content.mask {
      Rectangle()
        .padding(-Self.bleed)
        .scaleEffect(x: 1, y: max(scale, 0.0001), anchor: anchor)
    }
  }
}
