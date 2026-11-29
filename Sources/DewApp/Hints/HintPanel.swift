import AppKit
import DewCore
import SwiftUI

// The Tips cards' window, shape and place. The hint card and the tour card float
// over the main window in a panel of their own: a card must never take the keyboard from the page, and its first click
// has to act. The panel starts from the tooltip's bubble window (`DewToolTipWindow`): borderless, see-through, never
// key or main, a child of the main window so it moves with it. Unlike the bubble it takes clicks, but only on the card:
// the panel is the card's size plus the little clear room its entrance needs, and a press that lands on what's clear
// is handed on to the main window (`HintPanel.sendEvent`).
// It casts no shadow of its own: the card's shadow, the ring and the line are drawn in the main window, under it
// (`HintSpotlight.swift`), where they take no clicks and sit under modals.

/// Card measurements. Corners follow the formula (a floating card: 11, continuous); the tip is the tooltip bubble's
/// soft tip at the tooltip's own size (one tip everywhere).
/// The card keeps its soft pointer even though main's tooltips no longer use one.
enum HintCardTip: Equatable {
  case centered(CGFloat)
  case corner(atEnd: Bool)
}

enum HintCardMetrics {
  static let cornerRadius: CGFloat = 14
  /// A continuous corner has barely bent this far from its end (the card’s continuous corner): a tip's foot can
  /// stand there.
  static var cornerFlat: CGFloat { cornerRadius * 0.8 }
  /// From the card's edge to the tip's point; half the tip's base, its soft feet included; and along the edge, from
  /// where a corner tail leaves it to the corner: the tooltip bubble's.
  static let tipLength: CGFloat = 7
  static let tipHalfWidth: CGFloat = 9
  static let tailLength: CGFloat = 22
  /// Between the tip's point and the control: under a top-bar control, and beside a row (enough to clear the sidebar
  /// edge and shadow cleanly).
  static let tipGap: CGFloat = 5
  static let rowTipGap: CGFloat = 8
  /// Under a top-bar control the tip stands this far from the card's left edge, so the card runs right, over the
  /// page's top, and leaves the sidebar under the control in sight.
  static let tipInset: CGFloat = 32
  /// Between a card with no tip and its control's ring.
  static let plainGap: CGFloat = 10
  /// How much larger than itself a card starts its entrance (`HintStageEffect`), and how far it comes up when it rises.
  static let settleScale: CGFloat = 1.04
  static let rise: CGFloat = 6
  /// Closest a card comes to the window's or the screen's edge.
  static let margin: CGFloat = 8
  /// A card's width, and the room inside its edge (300 pt sits beside a row and still holds two
  /// lines of words).
  static var width: CGFloat { HintLook.width }
  static var padding: CGFloat { HintLook.padding }
  /// A card's text column.
  static var textWidth: CGFloat { width - 2 * padding }
  /// A card's text column where the card has to fit the sidebar (the tour's Workspaces, under the row).
  static var narrowTextWidth: CGFloat { min(width, 300) - 2 * padding }
  /// A card with a line keeps 40 pt from what it points at.
  static let apart: CGFloat = 40
  /// The line: straight when the card and the control are nearly level, else two rounded corners of this radius.
  static let lineCorner: CGFloat = 20
  /// A line leaving a ring sideways turns this far from it, with corners this round (not halfway to the card,
  /// where the page's own controls are).
  static let lineBend: CGFloat = 10
  /// How far inside the page card a line's upright run turns when it would otherwise run along the card's edge: the
  /// 2 pt line is then 8 pt clear of the edge as drawn (the card's own edge is a point inside its frame).
  static let lineClear: CGFloat = 10
  static let lineBendCorner: CGFloat = 8
  /// The ring stands this far outside its control.
  static let ringOutset: CGFloat = 3
  /// A card beside a row hangs from it: its tip points at the row from the title's first line.
  static let titleLine: CGFloat = 29
  /// The tour card's title, from the card's top to the title's middle: the line points at the title, so it
  /// enters the card there (the padding, the step dots over the title and their gap, half the title's line).
  static let tourTitleLine: CGFloat = padding + 6 + 10 + 16
}

/// The line from the card to the ring: along `horizontal` from the card's edge, to the ring's.
struct HintLine: Equatable {
  var start: CGPoint
  var end: CGPoint
  var horizontal: Bool
  /// Where a line with two corners turns (across its way: an x for a `horizontal` line); nil: halfway. A line from a
  /// control at the sidebar's edge turns right beside its ring, clear of the page's own controls next to it.
  var bend: CGFloat?
}

/// Clear room round a card in its panel: what its entrance needs and no more, since the panel takes the pointer there
/// (a press is handed on to the main window, but nothing under it hovers).
struct HintRoom: Equatable {
  var top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0

  /// The room a card of `size` needs growing out of `home` (in its unit square): the entrance starts it
  /// `settleScale` larger from there, so next to nothing on the side its control is on. A hair more right and down
  /// for the emboss's shadow; `rises`: the entrance that comes up from below.
  static func around(_ size: CGSize, home: UnitPoint, rises: Bool, extra: CGFloat = 0) -> HintRoom {
    let grow = HintCardMetrics.settleScale - 1
    return HintRoom(top: ceil(grow * home.y * size.height) + 2 + extra, left: ceil(grow * home.x * size.width) + 2 + extra,
                    bottom: ceil(grow * (1 - home.y) * size.height) + 4 + (rises ? HintCardMetrics.rise : 0) + extra,
                    right: ceil(grow * (1 - home.x) * size.width) + 4 + extra)
  }
}

/// Where a card goes and what ties it to its control, in the window's coordinates from its top left.
struct HintPlacement: Equatable {
  /// The card, its tip included.
  var card: CGRect
  /// The card's edge facing the control, and where its tip sits on it; nil: no tip.
  var side: Edge?
  var tip: HintCardTip?
  /// The ring round the control, and its corner radius; nil: none.
  var target: CGRect?
  var targetRadius: CGFloat = 0
  /// The control is lit with the rows' tint instead of ringed, this much of it (`HintLook.targetCue`); nil: ringed.
  var plate: Double?
  var line: HintLine?
  /// Where the card is tied to its control, in the card's unit square: its tip's point, or where its line leaves it
  /// (the middle of a card with neither). The card grows out of there, and a mastered hint shrinks back to it.
  var home: UnitPoint = .center
}

/// Places a card. The tooltip's rules (kept by HintCardLayout): below a top-bar control, beside a sidebar one on its
/// trailing side, flipped when there's no room, never past `bounds`; a soft tip on the flat part of the edge facing the
/// control, the nearer corner as the tip when the edge pushes it off that part.
enum HintCardLayout {
  /// Which side of its control a card wants: vertical (below, flipping above for bottom-bar controls) or trailing.
  enum Preference { case vertical, trailing }

  /// Right by the control, with the bubble's tip (`tip`) or without. `minTrailingX`: ensures a trailing card clears
  /// neighboring sidebar controls and aligns consistently with the sidebar edge. `verticalTipInset`: overrides how far
  /// from the card's left edge a vertical card's pointer stands (default `HintCardMetrics.tipInset`).
  static func beside(body: CGSize, anchor a: CGRect, bounds b: CGRect, prefers: Preference, tip hasTip: Bool,
                     minTrailingX: CGFloat? = nil,
                     verticalTipInset: CGFloat = HintCardMetrics.tipInset) -> HintPlacement {
    let m = HintCardMetrics.self
    let length = hasTip ? m.tipLength : 0
    // Keep all four card corners continuously rounded by clamping the centered tip inside the flat part of the edge.
    func tipAt(_ offset: CGFloat, along edge: CGFloat) -> HintCardTip {
      let inset = m.cornerFlat + m.tipHalfWidth
      guard edge >= inset * 2 else { return .centered(edge / 2) }
      return .centered(min(max(offset, inset), edge - inset))
    }
    func reach(_ gap: CGFloat) -> CGFloat { (hasTip ? gap : m.plainGap) + length }
    let fitsBelow = a.maxY + reach(m.tipGap) + body.height <= b.maxY
    let fitsAbove = a.minY - reach(m.rowTipGap) - body.height >= b.minY
    let trailingOriginX = max(a.maxX + reach(m.rowTipGap), (minTrailingX ?? 0) + length)
    let fitsTrailing = trailingOriginX + body.width <= b.maxX
    let fitsLeading = a.minX - reach(m.rowTipGap) - body.width >= b.minX
    // Beside a sidebar control unless neither side has room (a narrow window): then under or over it.
    let vertical = prefers == .vertical || !(fitsTrailing || fitsLeading)
    var placement: HintPlacement
    if vertical {
      let below = fitsBelow || !fitsAbove
      let gap = hasTip ? (below ? m.tipGap : m.rowTipGap) : m.plainGap
      // The control over the card's left part: the card runs right from it.
      let x = max(min(a.midX - verticalTipInset, b.maxX - body.width), b.minX)
      let y = below ? a.maxY + gap : a.minY - gap - length - body.height
      placement = HintPlacement(card: CGRect(x: x, y: y, width: body.width, height: body.height + length))
      let along = min(max(a.midX - x, 0), body.width)
      if hasTip {
        placement.side = below ? .top : .bottom
        placement.tip = tipAt(a.midX - x, along: body.width)
      }
      placement.home = UnitPoint(x: along / body.width, y: below ? 0 : 1)
    } else {
      let trailing = fitsTrailing || !fitsLeading
      let gap = hasTip ? m.rowTipGap : m.plainGap
      let y = max(min(a.midY - m.titleLine, b.maxY - body.height), b.minY)
      let x = trailing ? max(a.maxX + gap, minTrailingX ?? 0) : a.minX - gap - length - body.width
      placement = HintPlacement(card: CGRect(x: x, y: y, width: body.width + length, height: body.height))
      let along = min(max(a.midY - y, 0), body.height)
      if hasTip {
        placement.side = trailing ? .leading : .trailing
        placement.tip = tipAt(a.midY - y, along: body.height)
      }
      placement.home = UnitPoint(x: trailing ? 0 : 1, y: along / body.height)
    }
    return placement
  }

  /// The place for a card with a line: over the page (`page`), `apart` from the
  /// sidebar's edge and from the ring, its title level with the control when it can be. The line leaves the card at
  /// its title's middle (`enter` from the card's top: the line points at the title) and meets the ring at its
  /// middle, or at `meet` (a height in the window) on a tall ring's flat side. A `meet` the ring doesn't reach (one
  /// workspace's tile, and the clear room is lower): the line goes across at that height and turns beside the ring,
  /// `bendOut` from it, to meet it.
  /// `gap`: how far the card keeps from the sidebar's edge and the ring (40 pt; less for the workspaces, whose line
  /// crosses the whole sidebar, so the bridge is short).
  static func apart(body: CGSize, anchor a: CGRect, radius: CGFloat, bounds b: CGRect, page: CGRect, prefers: Preference,
                    line hasLine: Bool, enter: CGFloat, meet: CGFloat? = nil, gap baseGap: CGFloat = HintCardMetrics.apart,
                    bendOut: CGFloat = HintCardMetrics.lineBend, extra: CGFloat = 0, drop: CGFloat = 0,
                    keepsToPage: Bool = true) -> HintPlacement {
    let m = HintCardMetrics.self
    // `extra`: more room between the card and its control for the line to travel (the marker's); half of it above or
    // below, where the card is closer to its control's own width. `drop`: a card beside its control sits this much
    // lower than level, so the marker's line swooshes down into it instead of running flat. `keepsToPage` false: the
    // card may go over the sidebar (Hop's, right under the open workspace row).
    var gap = baseGap + extra
    let vgap = m.apart + extra / 2
    let target = a.insetBy(dx: -m.ringOutset, dy: -m.ringOutset)
    let ringRadius = radius + m.ringOutset
    // The card keeps inside the page's card when that has the room.
    let area = page.insetBy(dx: 24, dy: 24).intersection(b)
    let onPage = keepsToPage && area.width >= body.width && area.height >= body.height
    let inside = onPage ? area : b
    // Beside it with a shorter bridge before above or below it (a window at its smallest, where the vertical fallback
    // would lay the 340 pt card over its control): 24 pt, the Workspaces card's, which still has
    // room for the marker's arrowhead outside the card.
    func sideFits(_ gap: CGFloat) -> Bool {
      max(target.maxX + gap, onPage ? page.minX + gap : b.minX) + body.width <= b.maxX || target.minX - gap - body.width >= b.minX
    }
    let shortBridge: CGFloat = 24
    if prefers != .vertical, gap > shortBridge, !sideFits(gap), sideFits(shortBridge) { gap = shortBridge }
    let trailingX = max(target.maxX + gap, onPage ? page.minX + gap : b.minX)
    let fitsTrailing = trailingX + body.width <= b.maxX
    let fitsLeading = target.minX - gap - body.width >= b.minX
    let fitsBelow = target.maxY + vgap + body.height <= b.maxY
    let fitsAbove = target.minY - vgap - body.height >= b.minY
    let vertical = prefers == .vertical ? fitsBelow || fitsAbove || !(fitsTrailing || fitsLeading) : !(fitsTrailing || fitsLeading)
    var placement: HintPlacement
    if vertical {
      let below = fitsBelow || !fitsAbove
      // Inside the page's card when it has the room (Dew Agent's button is at the bar's far end: its card would hang flush
      // with the window's edge otherwise).
      let x = max(min(target.midX - body.width / 2, inside.maxX - body.width), inside.minX)
      // Inside the window when it fits neither way (a short window: review of the 340 pt card, 2026-11-22).
      let y = min(max(below ? target.maxY + vgap : target.minY - vgap - body.height, inside.minY), max(inside.minY, inside.maxY - body.height))
      // Nearly under the control: the line leaves from right over it, on the flat part of the card's edge, so it is
      // one stroke.
      var startX = x + body.width / 2
      if abs(startX - target.midX) < 2 * m.lineCorner {
        startX = min(max(target.midX, x + m.cornerRadius + 8), x + body.width - m.cornerRadius - 8)
      }
      placement = HintPlacement(card: CGRect(x: x, y: y, width: body.width, height: body.height))
      if hasLine {
        placement.line = HintLine(start: CGPoint(x: startX, y: below ? y : y + body.height),
                                  end: CGPoint(x: target.midX, y: below ? target.maxY : target.minY), horizontal: false)
      }
      placement.home = UnitPoint(x: (startX - x) / body.width, y: below ? 0 : 1)
    } else {
      let trailing = fitsTrailing || !fitsLeading
      var x = trailing ? trailingX : target.minX - gap - body.width
      // A control past the page's right edge (Dew Agent's New chat, at the panel's far end): the card keeps over the page
      // when it has the room, clear of the panel's own controls, and its line runs on to the control (it sat over the
      // panel's Back and title).
      if !trailing, onPage, target.minX >= page.maxX - 4 { x = min(x, inside.maxX - body.width) }
      // Where the line meets the ring: on the flat part of its side.
      let flat = min(ringRadius, target.height / 2)
      let endY = min(max(meet ?? target.midY, target.minY + flat), target.maxY - flat)
      // The height the line goes across at: the ring's, or `meet` where the ring doesn't reach it.
      let across = meet.flatMap { abs($0 - endY) >= 1 ? $0 : nil }
      let y = max(min((across ?? endY) - enter + drop, inside.maxY - body.height), inside.minY)
      // From the title's middle. Nearly level with the control: from level with it, on the flat part of the card's
      // edge, so the line is one stroke.
      var startY = y + min(enter, body.height / 2)
      if let across {
        startY = min(max(across, y + m.cornerRadius + 8), y + body.height - m.cornerRadius - 8)
      } else if abs(startY - endY) < 2 * m.lineCorner {
        startY = min(max(endY, y + m.cornerRadius + 8), y + body.height - m.cornerRadius - 8)
      }
      placement = HintPlacement(card: CGRect(x: x, y: y, width: body.width, height: body.height))
      if hasLine {
        // A line that has to turn turns right beside the ring: its upright run keeps clear of what's by the page's edge.
        let ringEdge = trailing ? target.maxX : target.minX
        let cardEdge = trailing ? x : x + body.width
        var bend = ringEdge + (trailing ? bendOut : -bendOut)
        // And clear of the page's edge itself: an upright run a few points from it read as the edge drawn twice
        // (Lazy Search's button sits right by the page). It turns `lineClear` inside the page instead: 8 pt of clear
        // page between the edge and the line, and 7 pt between the line and the page's own first control (the
        // reader's glyph starts 18 pt in).
        for edge in [page.minX, page.maxX] where abs(bend - edge) < m.lineClear {
          let inside = edge + (trailing ? m.lineClear : -m.lineClear)
          if abs(inside - ringEdge) >= 2, abs(cardEdge - inside) >= 2, (inside - ringEdge) * (cardEdge - inside) > 0 { bend = inside }
        }
        placement.line = HintLine(start: CGPoint(x: cardEdge, y: startY), end: CGPoint(x: ringEdge, y: endY), horizontal: true, bend: bend)
      }
      placement.home = UnitPoint(x: trailing ? 0 : 1, y: (startY - y) / body.height)
    }
    placement.target = target
    placement.targetRadius = ringRadius
    return placement
  }

  /// No control to point at (the tour's last card): centred low over the page.
  /// The walkthrough's last card: in the middle of the page (its payoff, `TourFinale.swift`), inside `b`.
  static func centred(body: CGSize, bounds b: CGRect, page: CGRect) -> HintPlacement {
    let area = page.width >= body.width && page.height >= body.height ? page : b
    let x = max(min(area.midX - body.width / 2, b.maxX - body.width), b.minX)
    let y = max(min(area.midY - body.height / 2, b.maxY - body.height), b.minY)
    return HintPlacement(card: CGRect(x: x, y: y, width: body.width, height: body.height))
  }

  /// Ask Dew's card with AI off while Ask Dew lives in the sidebar's row (its default place since 2026-11-26): under
  /// the top bar at the page's near end, beside the row where its key comes once AI is on.
  static func underSidebarRow(body: CGSize, bounds b: CGRect, page: CGRect) -> HintPlacement {
    let area = page.width >= body.width ? page : b
    let x = max(min(area.minX + 16, b.maxX - body.width), b.minX)
    let y = max(min(area.minY + Metrics.topBarButtonHeight + 28, b.maxY - body.height), b.minY)
    return HintPlacement(card: CGRect(x: x, y: y, width: body.width, height: body.height))
  }

  /// Ask Dew's card with AI off: under the top bar's far end, where Dew Agent's button comes once AI is on, so it doesn't
  /// jump across the window then.
  static func underTopBarEnd(body: CGSize, bounds b: CGRect, page: CGRect) -> HintPlacement {
    let area = page.width >= body.width ? page : b
    let x = max(min(area.maxX - 16 - body.width, b.maxX - body.width), b.minX)
    // (Under the top bar, not over its buttons.)
    let y = max(min(area.minY + Metrics.topBarButtonHeight + 28, b.maxY - body.height), b.minY)
    return HintPlacement(card: CGRect(x: x, y: y, width: body.width, height: body.height))
  }

  /// Lazy Search's step done: in the middle of the page, just under the practice page's words (they end within its top
  /// 120 pt), where the box's results were and the eye is when the box closes.
  static func underPageWords(body: CGSize, bounds b: CGRect, page: CGRect) -> HintPlacement {
    let area = page.width >= body.width ? page : b
    let x = max(min(area.midX - body.width / 2, b.maxX - body.width), b.minX)
    // (The page's frame has the top bar over its words; their 120 pt start under it.)
    let y = max(min(page.minY + Metrics.topBarHeight + 128, b.maxY - body.height), b.minY)
    return HintPlacement(card: CGRect(x: x, y: y, width: body.width, height: body.height))
  }

  static func centredLow(body: CGSize, bounds b: CGRect, page: CGRect) -> HintPlacement {
    let area = page.width >= body.width ? page : b
    let x = max(min(area.midX - body.width / 2, b.maxX - body.width), b.minX)
    let y = max(min(area.maxY - 56 - body.height, b.maxY - body.height), b.minY)
    return HintPlacement(card: CGRect(x: x, y: y, width: body.width, height: body.height))
  }
}

/// The card's outline: the tooltip bubble's (now local to Tips) with the cards' corners: a continuous rounded
/// rectangle with a soft tip merged into the edge facing the control, or that edge's corner squared off into a tail.
/// With no tip, the rounded rectangle alone.
struct HintCardShape: Shape {
  var side: Edge?
  var tip: HintCardTip?
  /// The outline this far outside the card's (inside it, when negative), tip and all.
  var outset: CGFloat = 0

  /// The card's body inside `rect`: what's left without the tip's length.
  static func body(in rect: CGRect, side: Edge?) -> CGRect {
    let t = HintCardMetrics.tipLength
    switch side {
    case .top: return CGRect(x: rect.minX, y: rect.minY + t, width: rect.width, height: rect.height - t)
    case .bottom: return CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - t)
    case .leading: return CGRect(x: rect.minX + t, y: rect.minY, width: rect.width - t, height: rect.height)
    case .trailing: return CGRect(x: rect.minX, y: rect.minY, width: rect.width - t, height: rect.height)
    case nil: return rect
    }
  }

  func path(in rect: CGRect) -> Path {
    let outline = outline(in: rect)
    guard outset != 0 else { return outline }
    // Grown or shrunk by a line of twice the distance along the outline.
    let band = outline.strokedPath(StrokeStyle(lineWidth: 2 * abs(outset), lineJoin: .round))
    return outset > 0 ? outline.union(band) : outline.subtracting(band)
  }

  private func outline(in rect: CGRect) -> Path {
    let m = HintCardMetrics.self
    let path = Path(roundedRect: Self.body(in: rect, side: side), cornerRadius: m.cornerRadius, style: .continuous)
    guard let side, let tip else { return path }
    let along = side == .top || side == .bottom ? rect.width : rect.height
    // Drawn as if the tip were on top (`u` along the edge, `v` down from the point), then mapped onto `side`.
    func p(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
      switch side {
      case .top: CGPoint(x: rect.minX + u, y: rect.minY + v)
      case .bottom: CGPoint(x: rect.minX + u, y: rect.maxY - v)
      case .leading: CGPoint(x: rect.minX + v, y: rect.minY + u)
      case .trailing: CGPoint(x: rect.maxX - v, y: rect.minY + u)
      }
    }
    let t = m.tipLength
    // The tip reaches 2 pt into the body so the two merge without a seam.
    var extra = Path()
    switch tip {
    case .centered(let c):
      let hw = m.tipHalfWidth
      extra.move(to: p(c - hw, t + 2))
      extra.addLine(to: p(c - hw, t))
      extra.addCurve(to: p(c, 0), control1: p(c - hw * 0.5, t), control2: p(c - hw * 0.35, 0))
      extra.addCurve(to: p(c + hw, t), control1: p(c + hw * 0.35, 0), control2: p(c + hw * 0.5, t))
      extra.addLine(to: p(c + hw, t + 2))
    case .corner(let atEnd):
      // Squares the corner off (past where it starts to bend) and runs the side edge straight up to the point.
      let u = { (x: CGFloat) in atEnd ? along - x : x }
      let tail = m.tailLength, square = m.cornerRadius * 2
      extra.move(to: p(u(tail), t))
      extra.addCurve(to: p(u(0), 0), control1: p(u(tail * 0.45), t), control2: p(u(1.5), t * 0.4))
      extra.addLine(to: p(u(0), t + square))
      extra.addLine(to: p(u(tail), t + square))
    }
    extra.closeSubpath()
    return path.union(extra)
  }
}

/// The cards' window: borderless, see-through, never key or main, so a card can't take the keyboard from the page; a
/// child of the main window, at its level. It takes clicks (the first one acts: `HintHostingView`), and only the card
/// keeps them.
///
/// A see-through window left to itself takes clicks only where the window server finds it opaque, and it doesn't count
/// what's drawn on glass: measured on the shown desktop (`hintchecks`), a click landed on "Got it!" but
/// fell through the rest of the card to the main window. So the panel says outright that it takes the pointer
/// (`takesPointer`), which makes all of it take clicks, its clear room too; a press there is handed to the main window.
final class HintPanel: NSPanel {
  /// Checks only (`HintChecks.enabled`: never in a published build): told each press handed on to the main window.
  static var onForward: ((NSEvent.EventType) -> Void)?
  /// A press that began off the card is the main window's until it's released.
  private var forwardsPress = false

  init() {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    isOpaque = false
    backgroundColor = .clear
    takesPointer()
    // The card's shadow is drawn in the main window (`HintCardShadow`): a window's own shadow follows what was last
    // drawn, so it lagged behind the card's entrance, and it showed through the glass.
    hasShadow = false
    isReleasedWhenClosed = false
    // Stays with its window when another app comes forward: the hints' own rules take a card down then
    // (`HintBusy.inactive`), and a panel that hides itself would never show in a background test run.
    hidesOnDeactivate = false
    becomesKeyOnlyIfNeeded = true
    isMovableByWindowBackground = false
    animationBehavior = .none
    collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  /// Says outright that the panel takes the pointer everywhere in its frame (see the type's note). Setting the flag
  /// to what it already is may be taken as nothing said, so it's set both ways; again each time the panel shows.
  func takesPointer() {
    ignoresMouseEvents = true
    ignoresMouseEvents = false
  }

  /// Presses off the card's outline go to the main window, as if the panel weren't there: the press, its drags and
  /// its release, at the same place on screen. (What's under the clear room doesn't hover, and a control there that
  /// follows the pointer in a loop of its own won't follow this press: the room is kept as small as the entrance
  /// allows, `HintRoom`.)
  // Pointer action: none — plumbing: presses off a tip card go on to the window under it
  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      let onCard = (contentView as? HintHostingView)?.isOnCard(event.locationInWindow) ?? true
      forwardsPress = !onCard
      if forwardsPress, handOn(event) { return }
    case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
      if forwardsPress, handOn(event) { return }
    case .leftMouseUp, .rightMouseUp, .otherMouseUp:
      if forwardsPress {
        forwardsPress = false
        if handOn(event) { return }
      }
    default:
      break
    }
    super.sendEvent(event)
  }

  private func handOn(_ event: NSEvent) -> Bool {
    guard let parent else { return false }
    let place = parent.convertPoint(fromScreen: convertPoint(toScreen: event.locationInWindow))
    guard let copy = NSEvent.mouseEvent(with: event.type, location: place, modifierFlags: event.modifierFlags, timestamp: event.timestamp,
                                        windowNumber: parent.windowNumber, context: nil, eventNumber: event.eventNumber,
                                        clickCount: event.clickCount, pressure: event.pressure) else { return false }
    if HintChecks.enabled { Self.onForward?(event.type) }
    parent.sendEvent(copy)
    return true
  }
}

/// The panel's content view: the first click on a panel that never becomes key acts; clicks and hover count only
/// inside the card's outline (`hitPath`, in this view's coordinates).
final class HintHostingView: NSHostingView<AnyView> {
  var hitPath: CGPath?
  /// The pointer came onto the card, or left it.
  var onHover: ((Bool) -> Void)?
  private var hovering = false
  private var tracking: NSTrackingArea?

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard contains(convert(point, from: superview)) else { return nil }
    return super.hitTest(point)
  }

  /// A point of the panel (its window's coordinates) is on the card.
  func isOnCard(_ point: NSPoint) -> Bool { contains(convert(point, from: nil)) }

  private func contains(_ point: NSPoint) -> Bool {
    guard let hitPath else { return false }
    // The outline is in top-left coordinates, as SwiftUI lays the card out.
    return hitPath.contains(isFlipped ? point : CGPoint(x: point.x, y: bounds.height - point.y))
  }

  // SwiftUI's hover isn't known to work in a window that is never key: an AppKit tracking area is.
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — a tip card knows the pointer is on it (it stays up while read)
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                              owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }

  // The hosting view gets them too: SwiftUI's own hover (the card's buttons lighting up, their pointer) is driven
  // through these, and a card that kept them to itself left "Later" and "Got it!" dead under the pointer. Whether the
  // pointer is on the card is settled first: a button's hover that ends inside `super` as the pointer leaves the card
  // then sets no pointer over the page.
  // Pointer action: none — a tip card knows the pointer is on it (it stays up while read)
  override func mouseEntered(with event: NSEvent) {
    hover(at: event)
    super.mouseEntered(with: event)
  }
  // Pointer action: none — the same
  override func mouseMoved(with event: NSEvent) {
    hover(at: event)
    super.mouseMoved(with: event)
  }
  // Pointer action: none — the same
  override func mouseExited(with event: NSEvent) {
    setHovering(false)
    super.mouseExited(with: event)
  }

  private func hover(at event: NSEvent) {
    let inside = contains(convert(event.locationInWindow, from: nil))
    setHovering(inside)
    // On the card, its own pointer each move: nothing under it sets one meanwhile (the page is shielded).
    if inside { HintPointer.show() }
  }

  private func setHovering(_ inside: Bool) {
    guard inside != hovering else { return }
    hovering = inside
    // Off the card is off its buttons too, whatever their hover says yet (a removed button may never say it ended).
    HintPointer.onCard = inside
    if !inside { HintPointer.reset() }
    onHover?(inside)
  }

  /// The card went away under a still pointer: no exit comes.
  func endHover() { setHovering(false) }
}

/// The card's pointer: the hand on its buttons, the arrow elsewhere on it. The panel is never key, and AppKit keeps
/// cursor rects for the key window only, so SwiftUI's pointer style (`dewButtonPointer`, every other Dew button's) never
/// shows on a card: it sets its own, as the sidebar's "+" does over a popover (`SidebarCreateMenu`).
@MainActor
enum HintPointer {
  /// A card's button is under the pointer (its hover: `HintButtonStyle`, `HintLinkStyle`).
  private static var onButton = false
  /// The pointer is on a card (`HintHostingView`). Only then is the pointer the card's to set: a button's hover can end
  /// after the pointer has left the card, and the arrow then would cover the page's own pointer until its next move.
  static var onCard = false

  static func button(_ hovering: Bool) {
    onButton = hovering
    show()
  }

  static func show() {
    guard onCard, !TestLaunch.isBackground else { return }
    (onButton ? NSCursor.pointingHand : NSCursor.arrow).set()
  }

  /// The pointer went off the card: no button of it is under the pointer.
  static func reset() { onButton = false }
}
