import XCTest
@testable import DewCore

/// The tab-drag preview's layout (`TabDragPreviewLayout`, which the AppKit app's drag preview lays itself out by): its
/// panel holds whatever the preview draws past its card (count badge, stacked card, shadows).
@MainActor
final class FloatingChromeRenderTests: XCTestCase {
  private typealias L = TabDragPreviewLayout

  override func tearDown() {
    DewType.apply(.default)
    DewSidebarSpacing.apply(.default)
    super.tearDown()
  }

  /// At every Sidebar spacing and Text size: the card picked up is a page row's pill at that size (32 pt in Default,
  /// 36 pt in Spacious at Default Text size), and the panel holds it.
  func testDragPanelHoldsTheWholePreview() {
    for spacing in SidebarSpacing.allCases {
      DewSidebarSpacing.apply(spacing)
      for stop in [TextSize.default, .largest] {
        DewType.apply(stop)
        let base = spacing.pillHeight
        XCTAssertEqual(L.rowCardFrame(rowWidth: 200).height, DewType.height(base), "\(spacing) \(stop)")
        if stop == .default { XCTAssertEqual(L.rowHeight, base) } else { XCTAssertGreaterThan(L.rowHeight, base) }
        checkPanel()
      }
    }
  }

  private func checkPanel() {
    for sidebarWidth in stride(from: CGFloat(150), through: 400, by: 25) {
      let rowWidth = L.rowWidth(sidebarWidth: sidebarWidth)
      let panel = CGRect(origin: .zero, size: L.panelSize(rowWidth: rowWidth))
      // Picked up at the row's size, carried shrunk: both fit, and the badge and cursor follow the carried card.
      let full = L.rowCardFrame(rowWidth: rowWidth)
      let card = L.carriedCardFrame(rowWidth: rowWidth)
      let badge = L.rowBadgeFrame(rowWidth: rowWidth)
      let shadowRoom = card.insetBy(dx: -3, dy: -3)
      let stacked = card.offsetBy(dx: L.rowStackOffset, dy: L.rowStackOffset).insetBy(dx: -3, dy: -3)
      let mini = L.miniWindowFrame(rowWidth: rowWidth)
      let miniStacked = mini.offsetBy(dx: L.miniWindowStackOffset, dy: L.miniWindowStackOffset).insetBy(dx: -3, dy: -3)
      // With ⌥ the mock grows its sidebar out of its left edge, its stack behind it.
      let window = CGRect(x: mini.minX - L.newWindowSidebarWidth, y: mini.minY, width: mini.width + L.newWindowSidebarWidth,
                          height: mini.height)
      let windowStacked = window.offsetBy(dx: L.miniWindowStackOffset, dy: L.miniWindowStackOffset).insetBy(dx: -3, dy: -3)
      for (name, rect) in [("badge", badge), ("card shadow", shadowRoom), ("picked-up card shadow", full.insetBy(dx: -3, dy: -3)),
                           ("stacked card", stacked), ("mini window", mini.insetBy(dx: -3, dy: -3)),
                           ("stacked mini window", miniStacked), ("⌥ window", window.insetBy(dx: -3, dy: -3)),
                           ("stacked ⌥ window", windowStacked)] {
        XCTAssertTrue(panel.contains(rect), "\(name) \(rect) outside panel \(panel) (sidebar \(sidebarWidth))")
      }
      // Badge: centered on the card's right edge, top-aligned with the card.
      XCTAssertEqual(badge.midX, card.maxX)
      XCTAssertEqual(badge.minY, card.minY)
      // The row's vertical midpoint stays on the cursor (old panel origin `mouse − (w/2, h − 18)`).
      XCTAssertEqual(L.cursorOffsetFromTop, card.midY)
      XCTAssertEqual(card.midX, panel.midX)
      XCTAssertEqual(full.midY, card.midY)
      XCTAssertLessThan(card.width, full.width)
    }
  }
}
