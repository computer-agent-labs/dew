import CoreGraphics
import XCTest
@testable import DewCore

/// Sidebar vertical spacing (`SidebarSpacing`, `DewSidebarSpacing`): Default (compact) and Spacious metrics,
/// consistency invariants across both stops, live observation, and Settings search discovery.
@MainActor
final class SidebarSpacingTests: XCTestCase {
  override func tearDown() {
    DewSidebarSpacing.apply(.default)
    super.tearDown()
  }

  func testDefaultAndSpaciousMetricsAndConsistencyInvariants() {
    XCTAssertLessThan(SidebarSpacing.default.rowPitch, SidebarSpacing.spacious.rowPitch, "Default is denser than Spacious")
    XCTAssertLessThan(SidebarSpacing.default.pillHeight, SidebarSpacing.spacious.pillHeight)
    XCTAssertEqual(SidebarSpacing.spacious.rowPitch, Metrics.tabRowPitch, "Spacious keeps the pre-change pitch")

    for spacing in SidebarSpacing.allCases {
      XCTAssertGreaterThanOrEqual(spacing.pillGap, 6, "\(spacing): ≥6 pt between pills for ≥4 pt clear after key-foot")
      XCTAssertEqual(spacing.pillInset * 2, spacing.pillGap, "\(spacing): symmetric inset above and below pill")
      XCTAssertEqual(spacing.pillInset, spacing.pillInset.rounded(), "\(spacing): integer pill inset")
      XCTAssertEqual(spacing.rowPitch, spacing.pillHeight + spacing.pillGap, "\(spacing)")

      // Tidy/Clear actions bar sits at exact 1.0× rowPitch centre-to-centre across pinned pages, New Page, and pages,
      // and Title → Hairline keeps the exact same 1.0× rowPitch centre-to-centre.
      let actionsRoomBelow = spacing.actionsToFirstPage - spacing.pillInset
      XCTAssertEqual(actionsRoomBelow + 22 + actionsRoomBelow, spacing.rowPitch,
                     "\(spacing): Tidy/Clear row matches 1.0× rowPitch")
      XCTAssertEqual(spacing.titleHeight / 2 + spacing.titleToActions + 11, spacing.rowPitch,
                     "\(spacing): Title centre → Hairline matches 1.0× rowPitch")

      // Section headers stay on whole even points, never overflow their 15 pt label box, keep generous ≥11 pt clearance
      // above a selected pill, and group clearly closer to their own section than to the previous section.
      let labelLineHeight: CGFloat = 15
      for atTop in [true, false] {
        let h = spacing.sectionHeaderHeight(atTop: atTop)
        XCTAssertEqual(h, h.rounded(), "\(spacing) atTop=\(atTop): whole point height")
        let labelBottom = h - (spacing.sectionHeaderLabelTop(atTop: atTop) + labelLineHeight)
        XCTAssertGreaterThanOrEqual(labelBottom + spacing.pillInset, 11,
                                    "\(spacing) atTop=\(atTop): ≥11 pt from label box to selected pill top")
      }
      let topLabelBottom = spacing.sectionHeaderHeight(atTop: true) - (spacing.sectionHeaderLabelTop(atTop: true) + labelLineHeight)
      let nonTopLabelBottom = spacing.sectionHeaderHeight(atTop: false) - (spacing.sectionHeaderLabelTop(atTop: false) + labelLineHeight)
      XCTAssertEqual(topLabelBottom, nonTopLabelBottom, "\(spacing): Main and Side share label→first-row clearance")

      let aboveMidSection = spacing.pillInset + spacing.sectionHeaderLabelTop(atTop: false)
      let belowSection = nonTopLabelBottom + spacing.pillInset
      XCTAssertGreaterThanOrEqual(aboveMidSection, belowSection + 8, "\(spacing): strong Gestalt grouping above Side")

      // Workspace title sits clearly closer to its own pages/Main header than to the Favorites grid above.
      XCTAssertGreaterThan(spacing.favoritesToTitle, spacing.titleToFirstPage + 12,
                           "\(spacing): Favorites→title clearly wider than title→first page")
      XCTAssertGreaterThan(spacing.favoritesToTitle, spacing.titleToMainHeader + spacing.sectionHeaderLabelTop(atTop: true) + 8,
                           "\(spacing): Favorites→title clearly wider than title→Main")

      // Open folder pill → card top keeps 6 pt (~4 pt clear after hover shadow); card exit provides ≥12 pt outer margin
      // so the card's solid edge behaves like a plain row's visual exit into siblings, Tidy/Clear, and Side.
      XCTAssertEqual(spacing.pillInset + spacing.cardOuterTop, spacing.pillGap,
                     "\(spacing): hovered folder pill→card matches 6 pt inter-pill clearance")
      XCTAssertGreaterThanOrEqual(spacing.cardOuterBottom, 12,
                                  "\(spacing): strong folder-card exit clearance")
    }
  }

  func testApplyNotifiesLiveObserversAndDeduplicates() {
    final class Box {}
    var owner: Box? = Box()
    var fired = 0
    DewSidebarSpacing.observe(owner!) { fired += 1 }

    DewSidebarSpacing.apply(.default)
    XCTAssertEqual(fired, 0, "applying the active value is a no-op")

    DewSidebarSpacing.apply(.spacious)
    XCTAssertEqual(DewSidebarSpacing.current, .spacious)
    XCTAssertEqual(fired, 1)

    DewSidebarSpacing.apply(.spacious)
    XCTAssertEqual(fired, 1, "unchanged value doesn't refire")

    owner = nil
    DewSidebarSpacing.apply(.default)
    XCTAssertEqual(DewSidebarSpacing.current, .default)
    XCTAssertEqual(fired, 1, "released owner is pruned")
  }

  func testSettingsSearchFindsSidebarSpacingInAppearanceLook() {
    let entries = SettingsSearch.entries()
    let entry = entries.first { $0.settingKey == "sidebar-spacing" }
    XCTAssertEqual(entry?.label, "Sidebar spacing")
    XCTAssertEqual(entry?.path, "Appearance › Look")
    for query in ["sidebar spacing", "spacious", "compact"] {
      XCTAssertEqual(SettingsSearch.search(query, in: entries).first?.settingKey, "sidebar-spacing", "query “\(query)”")
    }
  }
}
