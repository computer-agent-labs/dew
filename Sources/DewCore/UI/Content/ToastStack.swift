import SwiftUI

/// Bottom toast stack chrome: the "Clear all" capsule above the cards, the depth stack
/// (`ToastDepthStack`), and the stack's clip and shadows.
///
/// The clip keeps a card that slides in (`.move(edge: .bottom)`) hidden below the stack's bottom edge. The three
/// shadows come AFTER it, as in the old view: SwiftUI draws a shadow applied to a group once per card (per leaf), and
/// outside the clip. The first port put the shadows on each card, inside the clip, so the clip cut the 20 pt shadow
/// into a grey rectangle with hard edges behind the stack (wider than the older, scaled-down cards, and 20 pt above).
///
/// Glass cards (`glass`, on the glass frame) cast their own shadow, outside their shape only (the emboss's): glass shows
/// what's under it, so the stack's shadows would darken each card from beneath. The clip then leaves `glassShadowRoom`
/// below the stack for it. For the same reason an older glass card at rest shows only its strip above the next card
/// (`ToastPeekMask`): the rest of it, under the next card, would show through it.
public struct ToastStack<Item: Identifiable, Card: View>: View {
  public static var width: CGFloat { 350 }
  /// Floats the toast stack cleanly above the page card's bottom edge (`APP_MARGIN` + 18 pt).
  public static var bottomMargin: CGFloat { ToastStackLayout.margin + 18 }
  /// Transparent margin inside the clip above and beside the cards (old `.padding([.top, .horizontal], 20)`).
  public static var clipMargin: CGFloat { 20 }
  /// Room the clip leaves below glass cards for their own shadow (the emboss's, 5 pt down and right).
  public static var glassShadowRoom: CGFloat { 8 }

  public let items: [Item]
  public let hovered: Bool
  public let showsClearAll: Bool
  public let glass: Bool
  public let onHover: (Bool) -> Void
  public let onClearAll: () -> Void
  public let card: (Item) -> Card

  public init(items: [Item], hovered: Bool, showsClearAll: Bool, glass: Bool = false, onHover: @escaping (Bool) -> Void,
              onClearAll: @escaping () -> Void, @ViewBuilder card: @escaping (Item) -> Card) {
    self.items = items
    self.hovered = hovered
    self.showsClearAll = showsClearAll
    self.glass = glass
    self.onHover = onHover
    self.onClearAll = onClearAll
    self.card = card
  }

  public var body: some View {
    VStack(spacing: 5) {
      HStack {
        Spacer(minLength: 0)
        if showsClearAll {
          ToastClearAllButton(glass: glass, action: onClearAll)
            .toastHitArea()
            .transition(.opacity)
        }
      }
      ToastDepthStack(hovered: hovered) {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
          let position = ToastStackLayout.position(index: index, count: items.count)
          let scale = ToastStackLayout.scale(position: position, hovered: hovered)
          card(item)
            .toastHitArea()
            .modifier(ToastPeekMaskModifier(enabled: glass,
                                            peek: ToastStackLayout.peekAmount(position: position) + Metrics.tabRowCornerRadius,
                                            room: Self.glassShadowRoom,
                                            revealed: glass && position > 0 && !hovered ? 0 : 1))
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .scaleEffect(x: scale, y: scale, anchor: .top)
            .opacity(ToastStackLayout.opacity(position: position, hovered: hovered))
        }
      }
    }
    .frame(width: Self.width)
    .padding([.top, .horizontal], Self.clipMargin)
    .clipShape(ToastStackClip(roomBelow: glass ? Self.glassShadowRoom : 0))
    .padding(.bottom, Self.bottomMargin)
    // Pointer action: toast-hover
    .onHover(perform: onHover)
    .modifier(ToastSolidShadows(enabled: !glass))
    .animationWrapper(.interactiveSpring(response: 0.5, dampingFraction: 0.55), value: hovered)
    .animationWrapper(.easeInOut(duration: 0.1), value: showsClearAll)
    .animationWrapper(.spring(dampingFraction: items.count <= 1 ? 0.55 : 0.8), value: items.count)
  }
}

/// Skips the offscreen `.mask` pass on solid frames (`!glass`); kept unconditional across `position` changes on glass
/// frames so a card moving from front (`position == 0`) to stacked (`position > 0`) preserves its view identity and
/// animates `revealed` smoothly without tearing down its glass backdrop view.
private struct ToastPeekMaskModifier: ViewModifier {
  let enabled: Bool
  let peek: CGFloat
  let room: CGFloat
  let revealed: CGFloat

  func body(content: Content) -> some View {
    if enabled {
      content.mask {
        ToastPeekMask(peek: peek, room: room, revealed: revealed)
      }
    } else {
      content
    }
  }
}

/// The solid-frame stack shadows: kept in one unconditional chain so toggling `palette.glassFrame` (fullscreen,
/// `⌃⌥⌘G`) preserves `ToastStack` identity, while collapsing inactive glass-mode shadow radii to `0` so no blur runs.
private struct ToastSolidShadows: ViewModifier {
  let enabled: Bool

  func body(content: Content) -> some View {
    content
      .shadow(color: enabled ? .black.opacity(0.05) : .clear, radius: enabled ? 20 : 0)
      .shadow(color: enabled ? .black.opacity(0.06) : .clear, radius: enabled ? 10 : 0)
      .shadow(color: enabled ? .black.opacity(0.18) : .clear, radius: enabled ? 2 : 0)
  }
}

/// The stack's clip: its frame, and `roomBelow` more under it (a glass card's own shadow).
struct ToastStackClip: Shape {
  var roomBelow: CGFloat

  func path(in rect: CGRect) -> Path {
    Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + roomBelow))
  }
}

/// What shows of a toast card (before its scale): at rest under a glass stack (`revealed` 0) its strip above the next
/// card, `peek` down from its top (the peek plus the cards' corner radius, so the next card's rounded top corners show
/// it, not a cut); all of it at 1 (the newest card, hovered, or solid). `room` around it is left for its shadow.
struct ToastPeekMask: Shape {
  var peek: CGFloat
  var room: CGFloat
  var revealed: CGFloat

  var animatableData: CGFloat {
    get { revealed }
    set { revealed = newValue }
  }

  func path(in rect: CGRect) -> Path {
    let full = rect.height + room
    let height = max(0, min(full, peek + (full - peek) * revealed))
    return Path(CGRect(x: rect.minX - room, y: rect.minY - room, width: rect.width + 2 * room, height: room + height))
  }
}

/// Old `NotificationViewDepthLayout` as a layout: cards top to bottom, oldest first, the newest on top. At rest each
/// older card peeks `peekAmount · scale` above the next one (the cards are scaled down from their top edge by the
/// caller); hovered, they fan out with 10 pt gaps (`ToastStackLayout`).
///
/// Heights come from the cards themselves in the same layout pass. The old modifier (and the first port) measured
/// each card through a preference into `@State` and applied the overlap as negative bottom padding one update later:
/// while a card's stored height was still 0, it sat below the previous card with a gap instead of overlapping it.
public struct ToastDepthStack: Layout {
  public var hovered: Bool

  public init(hovered: Bool) { self.hovered = hovered }

  public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
    return CGSize(width: width, height: Self.frames(heights: heights(width: width, subviews: subviews), hovered: hovered).height)
  }

  public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let heights = heights(width: bounds.width, subviews: subviews)
    let frames = Self.frames(heights: heights, hovered: hovered)
    for (index, subview) in subviews.enumerated() {
      subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + frames.tops[index]), anchor: .topLeading,
                    proposal: ProposedViewSize(width: bounds.width, height: heights[index]))
    }
  }

  private func heights(width: CGFloat, subviews: Subviews) -> [CGFloat] {
    subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
  }

  /// Top of each card and the stack's height. A card's slot is its height plus `ToastStackLayout.bottomPadding`,
  /// never negative (a padded frame can't shrink below zero, so the old VStack never moved a card above the previous).
  public static func frames(heights: [CGFloat], hovered: Bool) -> (tops: [CGFloat], height: CGFloat) {
    var tops: [CGFloat] = []
    var y: CGFloat = 0
    for (index, height) in heights.enumerated() {
      tops.append(y)
      y += max(0, height + ToastStackLayout.bottomPadding(index: index, count: heights.count, hovered: hovered, height: height))
    }
    return (tops, y)
  }
}

/// Where a toast stack takes clicks and hover: each card's and the "Clear all" capsule's frame, in the
/// `ToastHitArea.coordinateSpace` of the layer the stack is drawn in. In a hosting view of its own (the main window's
/// toast layer, `ToastHostingView`), SwiftUI's hosting view would take every click over the whole window; it takes only
/// those inside these frames, as the root's hit test did (the stack's spacer and margins have no content shape).
public enum ToastHitArea {
  public static let coordinateSpace = "dew.toastLayer"

  public struct Key: PreferenceKey {
    public static let defaultValue: [CGRect] = []
    public static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value.append(contentsOf: nextValue()) }
  }
}

extension View {
  /// Reports this view's frame as part of the toast stack's hit area (`ToastHitArea`). Measured inside the card's
  /// scale, so an older card's smaller size counts.
  func toastHitArea() -> some View {
    background {
      GeometryReader { proxy in
        Color.clear.preference(key: ToastHitArea.Key.self, value: [proxy.frame(in: .named(ToastHitArea.coordinateSpace))])
      }
    }
  }
}

/// "Clear all" capsule shown after hovering the stack for 0.4 s. On the glass frame, glass
/// filled like the frame's, with the floating sidebar's faint outline.
public struct ToastClearAllButton: View {
  public var glass = false
  public let action: () -> Void
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme
  @State private var hovering = false

  public init(glass: Bool = false, action: @escaping () -> Void) {
    self.glass = glass
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      Text("Clear all")
        .font(.system(size: 12))
        .foregroundStyle(Color.secondary.opacity(hovering ? 0.9 : 0.7))
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background {
          if glass {
            Capsule().fill(palette.background.opacity(palette.frameGlassFillOpacity(dark: colorScheme == .dark)))
              .liquidGlass(in: Capsule())
          } else {
            Capsule().fill(palette.background)
          }
        }
        .overlay(Capsule().strokeBorder(Color.primary.opacity(glass ? 0.05 : 0.3), lineWidth: glass ? 1 : 0.5))
    }
    .buttonStyle(.dewPlain)
    .scaleEffect(hovering ? 1.02 : 1)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .animationWrapper(.interactiveSpring(), value: hovering)
    .allowsHitTesting(true)
    .accessibilityIdentifier("toastStack.clearAll")
    .e2eFrame("toastStack.clearAll")
  }
}
