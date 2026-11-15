import SwiftUI

/// The Workspaces sheet's scrolling parts (a card's page list, the strip of cards) fade out at an edge while more lies
/// past it, as the sidebar's workspace grid does (`WorkspaceRowView.updateEdgeFades`): a mask on the content, opaque to
/// clear, not a gradient in a colour (the sheet and the cards are glass, and a colour band shows as a strip). An edge
/// with nothing past it (a short list, the strip at its end) doesn't fade, and an edge's fade grows with the first
/// points scrolled past it rather than popping in.
enum WorkspaceOverviewEdgeFade {
  /// How far each edge fades now: the fade's length, or less within that much of the end (0: nothing past it).
  struct Insets: Equatable {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
  }

  /// The insets for content whose frame is `content` in a scroll view `viewport` long along `axis`.
  static func insets(content: CGRect, viewport: CGFloat, axis: Axis, leading: CGFloat, trailing: CGFloat) -> Insets {
    let start = axis == .vertical ? content.minY : content.minX
    let end = axis == .vertical ? content.maxY : content.maxX
    // Whole points: the mask changes only while an edge is within its fade, and not at every fraction there.
    let before = min(leading, max(0, -start).rounded(.down))
    let after = viewport > 0 ? min(trailing, max(0, end - viewport).rounded(.down)) : 0
    return Insets(leading: before, trailing: after)
  }

  /// The anchor `proxy.scrollTo` takes to bring an item `item` long to `inset` from the leading edge (`toEnd` false) or
  /// the trailing edge (true) of a viewport `viewport` long: clear of that edge's fade. `scrollTo` aligns the item's point
  /// at the anchor's fraction with the viewport's point at the same fraction. Nil when the item doesn't fit.
  static func anchor(item: CGFloat, viewport: CGFloat, inset: CGFloat, toEnd: Bool) -> CGFloat? {
    let room = viewport - item
    guard room > 1 else { return nil }
    let fraction = toEnd ? (viewport - inset - item) / room : inset / room
    return min(1, max(0, fraction))
  }
}

extension View {
  /// Masks the content to fade out over `insets` at the leading and trailing ends along `axis`.
  func workspaceOverviewEdgeFade(_ axis: Axis, _ insets: WorkspaceOverviewEdgeFade.Insets) -> some View {
    mask {
      let layout = axis == .vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
      let start: UnitPoint = axis == .vertical ? .top : .leading, end: UnitPoint = axis == .vertical ? .bottom : .trailing
      layout {
        LinearGradient(colors: [.clear, .black], startPoint: start, endPoint: end)
          .frame(width: axis == .horizontal ? insets.leading : nil, height: axis == .vertical ? insets.leading : nil)
        Color.black
        LinearGradient(colors: [.black, .clear], startPoint: start, endPoint: end)
          .frame(width: axis == .horizontal ? insets.trailing : nil, height: axis == .vertical ? insets.trailing : nil)
      }
    }
  }
}

/// A scroll view along `axis`, without indicators, whose content fades out at an edge while more lies past it
/// (`WorkspaceOverviewEdgeFade`). It keeps the fade's state itself, so scrolling past an edge redraws only it, not the
/// sheet or the card around it. Put a `ScrollViewReader` around it to scroll it.
struct WorkspaceOverviewFadingScroll<Content: View>: View {
  let axis: Axis
  /// The fades' lengths at the leading (top or left) and trailing (bottom or right) ends.
  let leading: CGFloat
  let trailing: CGFloat
  @ViewBuilder let content: Content
  @State private var insets = WorkspaceOverviewEdgeFade.Insets()
  /// The scroll view's coordinate space, its own (a card's list sits inside the strip's).
  @State private var space = UUID()

  private struct Measure: Equatable {
    var content: CGRect
    var viewport: CGFloat
  }

  var body: some View {
    ScrollView(axis == .vertical ? .vertical : .horizontal, showsIndicators: false) {
      content
        .onGeometryChange(for: Measure.self) { geometry in
          let viewport = geometry.bounds(of: .named(space))?.size ?? .zero
          return Measure(content: geometry.frame(in: .named(space)), viewport: axis == .vertical ? viewport.height : viewport.width)
        } action: { measure in
          let next = WorkspaceOverviewEdgeFade.insets(content: measure.content, viewport: measure.viewport, axis: axis,
                                                      leading: leading, trailing: trailing)
          if next != insets { insets = next }
        }
    }
    .coordinateSpace(.named(space))
    .workspaceOverviewEdgeFade(axis, insets)
  }
}
