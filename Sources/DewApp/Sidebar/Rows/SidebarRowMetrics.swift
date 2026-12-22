import AppKit
import DewCore

// The sidebar rows' metrics and the list's empty-space menu.

/// The sidebar's row sizes at the person's Text size (`DewType`): `Metrics`' own at Default and Smaller, taller rows and
/// bigger favicons above it. Every page, folder, label and title row reads these (glass, hit tests, drag previews and
/// drop math too), so the whole lit row keeps its glass at every size; the first-launch intro reads `Metrics` itself.
enum RowSize {
  /// A page row's pill (30 in Default, 34 in Spacious): it grows as the body line does.
  static var pill: CGFloat { DewType.height(DewSidebarSpacing.current.pillHeight) }  // text-size: the live pill, from the base
  /// A page row (36 in Default, 40 in Spacious): the pill and its vertical inset above and below.
  static var pitch: CGFloat { pill + gap }
  /// The pill's room above and below it, together (6 pt): fixed.
  static var gap: CGFloat { DewSidebarSpacing.current.pillGap }  // text-size: the 3 + 3 pt between pills
  /// Half of `gap` (3 pt): the vertical inset of every pill inside its row.
  static var pillInset: CGFloat { gap / 2 }
  /// Inner vertical padding for icon slots and hover action plates inside a pill (3 pt in Default, 4 pt in Spacious).
  static var pillPadding: CGFloat { DewSidebarSpacing.current.pillVerticalPadding }
  /// The workspace title's row in the list (28 in Default, 32 in Spacious).
  static var title: CGFloat { DewType.height(DewSidebarSpacing.current.titleHeight) }
  /// A favicon beside a row's title (15 at Default, 17 at Largest).
  static var favicon: CGFloat { DewType.icon(Metrics.faviconSize) }  // text-size: the live favicon, from the base
  /// A folder's icon's box: its drawing is 2 pt shorter, as tall as a favicon.
  static var folderIcon: CGFloat { favicon + 2 }
  /// The Tidy bar's broom: its drawing fills 21.8 of its 24 units, so it's as tall as a favicon at Default
  /// (with its ink's middle in the bar's when its box is a quarter point up, `broomRise`).
  static let broom: CGFloat = 16.5
  static let broomRise: CGFloat = 0.25
  /// How much the favicon grew (0 at Default): icon slots and indents grow by it.
  static var iconGrowth: CGFloat { favicon - Metrics.faviconSize }  // text-size: the growth over the base
  /// The icon slot (25 at Default): grows with the favicon, keeping its 5 pt either side.
  static var iconSlot: CGFloat { Metrics.leftIconWidth + iconGrowth }
  /// A sub-page's indent (30 at Default): a slot and its padding, so its favicon sits under its parent's title.
  static var subIndent: CGFloat { Metrics.subTabIndent + iconGrowth }
  /// An SF Symbol of `base` points beside a row's title.
  static func symbol(_ base: CGFloat) -> CGFloat { DewType.icon(base) }
  /// The Workspace Settings popover's name field and icon (35 at Default).
  static var workspaceTitle: CGFloat { DewType.height(Metrics.workspaceTitleHeight) }  // text-size: the live field
  /// The sidebar title stands out from page favicons while sharing their column.
  static var workspaceTitleIcon: CGFloat { DewType.icon(21) }
  static var workspaceTitleSymbol: CGFloat { DewType.icon(16.5) }
  /// What's seen of the title's icon is this tall, whatever kind it is (16 at Default, `WorkspaceIconImage.title`).
  static var workspaceTitleInk: CGFloat { DewType.icon(SidebarSpacing.titleIconHeight) }
  /// Scale the width limit with the symbol, including its padding. Otherwise a 28 pt laptop gets fitted back down.
  static var workspaceTitleGlyphWidth: CGFloat { DewType.icon(28) }
}

/// A row's leading symbol (New Page's plus, the pin on the Tidy and Clear line, a folder's own icon), drawn as tall as a
/// page's favicon whatever the symbol, so the gap from row to row is the same beside any of them.
@MainActor
enum RowGlyph {
  static func place(_ name: String, weight: NSFont.Weight, color: NSColor, in layer: CALayer, height: CGFloat = RowSize.favicon,
                    center: CGPoint, appearance: NSAppearance, scale: CGFloat) {
    guard let fit = SymbolImages.fitted(name, pointSize: height, weight: weight, in: CGSize(width: height + 4, height: height),
                                        color: color, appearance: appearance, scale: scale) else { return }
    fit.rendered.apply(to: layer)
    let size = fit.rendered.size
    layer.frame = Pixel.origin(CGRect(x: center.x - fit.ink.midX, y: center.y - fit.ink.midY, width: size.width, height: size.height),
                               scale: scale)
  }

  private struct EmojiKey: Hashable {
    var emoji: String
    var height: CGFloat
    var scale: CGFloat
  }

  /// Each placed emoji's ink middle in its picture (points from the top left, y down).
  private static var emojiMiddles: [EmojiKey: CGPoint] = [:]

  private static func drawn(_ emoji: String, fontSize: CGFloat, height: CGFloat, appearance: NSAppearance, scale: CGFloat) -> IconGlyph.Drawn? {
    IconGlyph.draw(.symbol(emoji), .init(color: nil, fontSize: fontSize, size: height, height: height), cache: nil, offline: true,
                   appearance: appearance, scale: scale)
  }

  /// The font size an emoji is seen `height` tall at.
  static func emojiFontSize(_ emoji: String, height: CGFloat = RowSize.favicon, appearance: NSAppearance, scale: CGFloat) -> CGFloat {
    InkFit.fontSize("emoji \(emoji)", from: height, height: height, maxWidth: height + 4, scale: scale) {
      drawn(emoji, fontSize: $0, height: height, appearance: appearance, scale: $1)?.image
    }
  }

  /// An emoji the same way (a folder's own, a report's): as tall as a favicon and centered by what's seen of it.
  static func place(emoji: String, in layer: CALayer, height: CGFloat = RowSize.favicon, center: CGPoint, appearance: NSAppearance,
                    scale: CGFloat) {
    let fontSize = emojiFontSize(emoji, height: height, appearance: appearance, scale: scale)
    guard let shown = drawn(emoji, fontSize: fontSize, height: height, appearance: appearance, scale: scale) else { return }
    let key = EmojiKey(emoji: emoji, height: height, scale: scale)
    let middle = emojiMiddles[key] ?? IconGlyph.inkPixels(shown.image).map { CGPoint(x: $0.midX / scale, y: $0.midY / scale) }
      ?? CGPoint(x: shown.frame.width / 2, y: shown.frame.height / 2)
    emojiMiddles[key] = middle
    shown.apply(to: layer)
    layer.contentsScale = scale
    layer.frame = Pixel.origin(CGRect(x: center.x - middle.x, y: center.y - middle.y, width: shown.frame.width, height: shown.frame.height),
                               scale: scale)
  }
}

/// The font size at which an icon is seen at a given height. One font size draws a star, a bolt and an emoji at different
/// heights, and icons that share a column then sit at different distances from what's above and below them.
@MainActor
enum InkFit {
  private struct Key: Hashable {
    var name: String
    var start: CGFloat
    var height: CGFloat
    var maxWidth: CGFloat
    var scale: CGFloat
  }

  private static var sizes: [Key: CGFloat] = [:]

  /// The size, in quarter points, at which `draw(size, scale)`'s ink is `height` tall, never taller. `start` itself when it's
  /// within half a point already. A flat icon grows only until its ink is `maxWidth` wide, and by a quarter at most, so it
  /// stays shorter. Measured at 2x or more, once per `name`, size and scale.
  static func fontSize(_ name: String, from start: CGFloat, height: CGFloat, maxWidth: CGFloat, scale: CGFloat,
                       draw: (_ fontSize: CGFloat, _ scale: CGFloat) -> CGImage?) -> CGFloat {
    let key = Key(name: name, start: start, height: height, maxWidth: maxWidth, scale: scale)
    if let known = sizes[key] { return known }
    let probe = max(scale, 2)
    func ink(_ size: CGFloat) -> CGSize? {
      draw(size, probe).flatMap { IconGlyph.inkPixels($0) }.map { CGSize(width: $0.width / probe, height: $0.height / probe) }
    }
    guard start > 0, let first = ink(start), first.height > 0, first.width > 0 else { return start }
    var size = start
    if first.height > height || first.height < height - 0.5 {
      var k = height / first.height
      if k > 1 { k = max(1, min(k, maxWidth / first.width, 1.25)) }
      size = max(1, (start * k * 4).rounded(.down) / 4)
      while size > 1, let now = ink(size), now.height > height { size -= 0.25 }
    }
    sizes[key] = size
    return size
  }
}

/// Folder rows (`PageFolder`): the pages only on an indented, tinted card. Everything sits on two icon lines: a folder's
/// icon where every page's icon is (the caret instead while hovered, as a page with sub-pages); its pages one subpage
/// indent right, on a tinted card that starts just before them, their favicons where a subpage's favicon is.
enum FolderMetrics {
  /// The pages' indent on a folder's card: a subpage's (`Metrics.subTabIndent`).
  static var indent: CGFloat { RowSize.subIndent }
  /// The card's room around the pills on it, the same on every side, as
  /// much as the pills' gap between each other: beside them, and above its first row and under its last (the rows' own
  /// 2 pt, plus `cardEdgePadding`). Its corners follow the pills' corners.
  static let cardInset: CGFloat = 4
  static let cardCornerRadius = Metrics.tabRowCornerRadius + cardInset
  static var cardEdgePadding: CGFloat { cardInset - RowSize.pillInset }  // text-size: the gap, fixed
  /// Outer breathing room above a carved card's top edge (open folder pill → card = `pillInset + cardOuterTop = 6 pt`).
  static var cardOuterTop: CGFloat { DewSidebarSpacing.current.cardOuterTop }
  /// Outer breathing room below a carved card's bottom edge: a row's gap to the next row's icon.
  static var cardOuterBottom: CGFloat { DewSidebarSpacing.current.cardOuterBottom }
  /// A divider's row: the full page-row pitch, so dividers share the exact vertical rhythm of pages inside a folder card.
  static var dividerRowHeight: CGFloat { RowSize.pitch }
}

extension SidebarRow.CardEdges {
  /// Outer top margin above the carved card shape; none without its tint.
  var outerTop: CGFloat { top && tinted ? FolderMetrics.cardOuterTop : 0 }
  /// Outer bottom margin below the carved card shape; none without its tint.
  var outerBottom: CGFloat { bottom && tinted ? FolderMetrics.cardOuterBottom : 0 }
  /// Total room added above the card's first inner row (`outerTop + cardEdgePadding`); none without its tint.
  var paddingTop: CGFloat { top && tinted ? FolderMetrics.cardOuterTop + FolderMetrics.cardEdgePadding : 0 }
  /// Total room added below the card's last inner row (`outerBottom + cardEdgePadding`), in whole points: the rows under
  /// it stay on whole points, and the half point goes inside the card.
  var paddingBottom: CGFloat { bottom && tinted ? (FolderMetrics.cardOuterBottom + FolderMetrics.cardEdgePadding).rounded(.up) : 0 }
}

/// The list's empty space (below the pages, the New Page row, a section's label): "New Page", "New Folder" (an empty
/// folder, which pages are then added to by hand).
@MainActor
enum SidebarEmptySpaceMenu {
  static func make(app: AppState) -> NSMenu? {
    guard let workspace = app.currentWorkspace else { return nil }
    let menu = NSMenu()
    menu.addItem(ClosureMenuAction.item(title: "New Page", symbol: "plus") { [weak app] in
      app?.actions.newPage(inSide: false)
    })
    menu.addItem(ClosureMenuAction.item(title: "New Folder", symbol: "folder.badge.plus") { [weak app, weak workspace] in
      guard let app, let workspace, let folder = app.actions.createFolder(in: workspace) else { return }
      app.sidebar.renamingFolderItemID = folder.id
      app.actions.hints.signal(.folderMade)
    })
    // In the Pinned section, above the hairline: the pages put in it are pinned (`PinnedSection`).
    if PinnedSection.isEnabled {
      menu.addItem(ClosureMenuAction.item(title: "New Pinned Folder", symbol: "dew.pin") { [weak app, weak workspace] in
        guard let app, let workspace, let folder = app.actions.createFolder(in: workspace, pinned: true) else { return }
        app.sidebar.renamingFolderItemID = folder.id
      })
    }
    return menu
  }
}

/// Heights of the list's label and drop-area rows (`TabListDividerView`, `EmptyTabsDropAreaView`), which the table lays
/// its rows out with.
enum TabListRowMetrics {
  /// A section's label row: the list's first one (under the workspace title) is shorter (whole points, no half points).
  static func dividerHeight(atTop: Bool) -> CGFloat {
    DewType.height(DewSidebarSpacing.current.sectionHeaderHeight(atTop: atTop))
  }

  /// Label top inset inside a section header's base block (`atTop` under title, or below a previous section / folder card).
  static func sectionLabelTop(atTop: Bool) -> CGFloat {
    DewSidebarSpacing.current.sectionHeaderLabelTop(atTop: atTop)
  }

  static let emptyDropAreaVerticalInset: CGFloat = 5

  /// The Tidy and Clear hairline's own height (`WorkspaceActionsRow.height`).
  static var actionsHeight: CGFloat { DewType.height(22) }
  /// Under the hairline to the first row's pill, with that row's own room above its pill (`Sidebar.actionsToFirstPage`).
  static var actionsRoomBelow: CGFloat { DewSidebarSpacing.current.actionsToFirstPage - RowSize.pillInset }  // text-size: the gap, fixed
  /// Room above the Tidy and Clear 22 pt actions bar: none as row 0 under the workspace title (`Sidebar.titleToActions`
  /// supplies it), `actionsTopRoomAfterHeader` directly under "Main" (no pinned pages), and `actionsRoomBelow` under
  /// pinned pages or a pinned folder card.
  static func actionsTopRoom(atTop: Bool, followsHeader: Bool = false) -> CGFloat {
    if followsHeader { return DewSidebarSpacing.current.actionsTopRoomAfterHeader }
    if atTop { return 0 }
    return actionsRoomBelow
  }

  /// The hairline's row (`WorkspaceActionsRow.rowHeight`).
  static func actionsRowHeight(atTop: Bool, followsHeader: Bool = false) -> CGFloat {
    actionsTopRoom(atTop: atTop, followsHeader: followsHeader) + actionsHeight + actionsRoomBelow
  }
  /// "Drop here to lock" (`PinDropAreaView.height`): one line in its outline, with the drop areas' room around it;
  /// explaining (the tour's sidebar step, `EmptyAreaCopy.pinned`), as tall as its words need.
  static func pinDropAreaHeight(width: CGFloat, explains: Bool = false) -> CGFloat {
    guard explains else { return DewType.height(40) + 2 * emptyDropAreaVerticalInset }
    let text = EmptyAreaCopy.pinned as NSString
    let h = text.boundingRect(with: NSSize(width: max(100, width - 36 - 17), height: 200), options: [.usesLineFragmentOrigin],
                              attributes: [.font: DewType.font(13, weight: .medium)]).height
    return ceil(h) + 24 + 2 * emptyDropAreaVerticalInset
  }

  /// Height of the quiet "Top of Main" / "Main here" strip beneath the in-place Pin box during a drag.
  static func mainDragStripHeight(atTop: Bool) -> CGFloat { DewType.height(atTop ? 20 : 24) }

  /// Height of the in-place "Drop here to pin" box during a drag so `pin + strip == actions + createPage` (0 pt shift),
  /// or `actionsRowHeight` alone when New Page is hidden.
  static func inPlacePinDropHeight(atTop: Bool, followsHeader: Bool = false, hasCreatePage: Bool) -> CGFloat {
    let actions = actionsRowHeight(atTop: atTop, followsHeader: followsHeader)
    guard hasCreatePage else { return actions }
    return max(DewType.height(34), actions + RowSize.pitch - mainDragStripHeight(atTop: atTop))
  }

  /// A section's "Drop a page here" area: its text's height at `width`, the icon's room when it shows one. Main's and
  /// Side's are one size, the taller text's: an empty Side section's area is the size of Main's (`SideSectionPlacement`),
  /// and at some widths one of the two lines wraps once more than the other. Quick's and the tour's texts size their own.
  @MainActor
  static func emptyDropAreaHeight(for section: TabListSection, width: CGFloat, icon: Bool = false, quick: Bool = false,
                                  quickKeys: String? = nil, explains: Bool = false) -> CGFloat {
    func textHeight(_ section: TabListSection) -> CGFloat {
      let text = EmptyAreaCopy.text(for: section, quick: quick, quickKeys: quickKeys, explains: explains) as NSString
      return text.boundingRect(with: NSSize(width: max(100, width - 36), height: 200), options: [.usesLineFragmentOrigin],
                               attributes: [.font: DewType.font(13, weight: .medium)]).height
    }
    let h = quick || explains ? textHeight(section) : TabListSection.allCases.map(textHeight).max() ?? textHeight(section)
    return ceil(h) + 36 + 2 * emptyDropAreaVerticalInset + (icon ? SideSectionPlacement.dropAreaIconRoom : 0)
  }
}
