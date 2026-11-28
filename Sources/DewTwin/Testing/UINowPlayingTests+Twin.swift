#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The AppKit app's side of UINowPlayingTests' opening check (today's is in UISidebarFolderTests+SwiftUI.swift): the card's
// moves run in Core Animation (`TwinLayerMotion`), so a view stands at its end frame from the motion's first turn and
// what's on screen is its layers' presentation.
extension UISuites {
  /// This app reads the title's lines as shown (`nowPlayingTitleShown`).
  static let nowPlayingTitleSampled = true

  /// The player card's title lines as shown now: how far they are from where they'd sit under the card's top edge as
  /// shown (window points: 0 while they ride the top edge), their opacity, and how far what shows of them reaches past
  /// the row's top edge (0 or less: never over the row), and how many points of them show (0 closed). Nil with no card.
  @MainActor
  static func nowPlayingTitleShown(in window: NSWindow) -> (offFromTop: CGFloat, opacity: CGFloat, overRow: CGFloat, showing: CGFloat)? {
    func find(_ view: NSView) -> TwinNowPlayingCard.TitleButton? {
      if let title = view as? TwinNowPlayingCard.TitleButton { return title }
      for sub in view.subviews { if let title = find(sub) { return title } }
      return nil
    }
    guard let content = window.contentView, let title = find(content), let root = content.layer, let shownRoot = root.presentation()
    else { return nil }
    var cardView: NSView? = title.superview
    while let v = cardView, !(v is TwinNowPlayingCard) { cardView = v.superview }
    guard let card = cardView?.layer, let titleLayer = title.layer, let shownCard = card.presentation(),
          let shownTitle = titleLayer.presentation() else { return nil }
    // The gap between the card's top edge and the title's, as laid out and as shown.
    let topDown = root.contentsAreFlipped()
    func gap(_ c: CALayer, _ t: CALayer, _ r: CALayer) -> CGFloat {
      let cardRect = c.convert(c.bounds, to: r), titleRect = t.convert(t.bounds, to: r)
      return topDown ? titleRect.minY - cardRect.minY : cardRect.maxY - titleRect.maxY
    }
    // Opacity as seen: the title's and every layer's above it, to the card.
    var opacity = CGFloat(shownTitle.opacity)
    var holder = titleLayer.superlayer
    while let l = holder, l !== card { opacity *= CGFloat((l.presentation() ?? l).opacity); holder = l.superlayer }
    // What shows of the lines: the top `mask height` points of their holder, against the row's top (the card's bottom
    // less its 6 pt margin and the 26 pt row).
    guard let lines = title.superview?.layer, let shownLines = lines.presentation(), let mask = lines.mask else { return nil }
    let linesRect = shownLines.convert(shownLines.bounds, to: shownRoot), cardRect = shownCard.convert(shownCard.bounds, to: shownRoot)
    let showing = (mask.presentation() ?? mask).frame.height
    let rowSpan = 6 + TwinNowPlayingCard.controlsRowHeight
    let overRow = topDown ? (linesRect.minY + showing) - (cardRect.maxY - rowSpan) : (cardRect.minY + rowSpan) - (linesRect.maxY - showing)
    return (gap(shownCard, shownTitle, shownRoot) - gap(card, titleLayer, root), opacity, overRow,
            showing - TwinNowPlayingCard.TitleLines.ringRoom)
  }
}
