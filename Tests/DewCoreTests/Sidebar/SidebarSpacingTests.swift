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
    XCTAssertLessThan(SidebarSpacing.default.blockGap, SidebarSpacing.spacious.blockGap, "Spacious opens the top blocks")

    for spacing in SidebarSpacing.allCases {
      XCTAssertGreaterThanOrEqual(spacing.pillGap, 6, "\(spacing): ≥6 pt between pills for ≥4 pt clear after key-foot")
      XCTAssertEqual(spacing.pillInset * 2, spacing.pillGap, "\(spacing): symmetric inset above and below pill")
      XCTAssertEqual(spacing.pillInset, spacing.pillInset.rounded(), "\(spacing): integer pill inset")
      XCTAssertEqual(spacing.rowPitch, spacing.pillHeight + spacing.pillGap, "\(spacing)")

      // Tidy/Clear actions bar sits at exact 1.0× rowPitch center-to-center across pinned pages, New Page, and pages,
      // and directly under the title its middle is where a first page's is.
      let actionsRoomBelow = spacing.actionsToFirstPage - spacing.pillInset
      XCTAssertEqual(actionsRoomBelow + 22 + actionsRoomBelow, spacing.rowPitch,
                     "\(spacing): Tidy/Clear row matches 1.0× rowPitch")
      XCTAssertEqual(spacing.titleToActions + 11, spacing.titleToFirstPage + spacing.pillHeight / 2,
                     "\(spacing): Title → Hairline keeps the first page's place under the title")

      // What's seen sits in its row: an icon 15 pt tall in the middle of its pill, a label's first letter 3 to 12 pt into
      // its 15 pt line box (Main's) or 2.5 to 12.5 (Side's, round), the title's glyphs 16 pt tall in the middle of its pill.
      let iconInRow = spacing.pillInset + (spacing.pillHeight - 15) / 2
      let rowGap = spacing.rowPitch - 15
      let titleBelow = spacing.titleGlyphInset

      // Under the workspace title, the same gap as between the blocks at the top, whatever comes first.
      XCTAssertEqual(titleBelow + spacing.titleToFirstPage - spacing.pillInset + iconInRow, spacing.blockGap,
                     "\(spacing): title→first page is the block gap")
      XCTAssertEqual(titleBelow + spacing.titleToActions + (22 - 15) / 2.0, spacing.blockGap, "\(spacing): title→Tidy/Clear is the block gap")
      XCTAssertEqual(titleBelow + spacing.titleToMainHeader + spacing.sectionHeaderLabelTop(atTop: true) + 3, spacing.blockGap,
                     "\(spacing): title→Main is the block gap")
      for atTop in [true, false] {
        let h = spacing.sectionHeaderHeight(atTop: atTop)
        XCTAssertEqual(h, h.rounded(), "\(spacing) atTop=\(atTop): whole point height")
        let underLabel = h - spacing.sectionHeaderLabelTop(atTop: atTop) - (atTop ? 12 : 12.5)
        XCTAssertEqual(underLabel + iconInRow, rowGap, "\(spacing) atTop=\(atTop): label→first page is a row's gap")
        XCTAssertEqual(underLabel + spacing.actionsTopRoomAfterHeader + (22 - 15) / 2.0, rowGap,
                       "\(spacing) atTop=\(atTop): label→Tidy/Clear is a row's gap")
      }
      XCTAssertEqual(iconInRow + spacing.sectionHeaderLabelTop(atTop: false) + 2.5, 2 * spacing.blockGap,
                     "\(spacing): twice the block gap above Side")
      XCTAssertLessThan(spacing.blockGap, rowGap, "\(spacing): the title nearer its list than one row to the next")
      XCTAssertGreaterThan(2 * spacing.blockGap, rowGap, "\(spacing): a new section further than one row to the next")

      // One gap between the blocks at the top, from edge to edge: the tiles to the workspace title's glyphs.
      XCTAssertEqual(spacing.favoritesToTitle + spacing.titleGlyphInset, spacing.blockGap, "\(spacing): Favorites→title is the block gap")
      XCTAssertGreaterThanOrEqual(spacing.blockGap, 2 * FavoriteGrid.rowSpacing,
                                  "\(spacing): the block gap clearly wider than the grid's own row gap")
      XCTAssertEqual(spacing.controlsToNavigation, spacing.blockGap, "\(spacing): controls→navigation is the block gap")
      XCTAssertGreaterThan(spacing.titleToFirstPage, 0, "\(spacing): the title's hover fill clear of a selected pill")

      // A folder's card is as near its folder as one pill is to the next, and a row's gap from the icon under it.
      XCTAssertEqual(spacing.pillInset + spacing.cardOuterTop, spacing.pillGap, "\(spacing): folder pill→card")
      XCTAssertEqual(spacing.cardOuterBottom + iconInRow, rowGap, "\(spacing): card→next row is a row's gap")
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
