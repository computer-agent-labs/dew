import AppKit
import DewCore
import SwiftUI

/// Folder rows (`PageFolder`, 2026-10-23/24): indented, a tinted card for the pages only, and the favicons
/// aligned with the folder icon. Everything sits on two icon lines: a folder's caret where every page's icon
/// is, its icon one subpage indent right, where a subpage's favicon is; its pages indented that much, on a tinted card
/// that starts just before them, so their favicons line up with the folder's icon.
enum FolderMetrics {
  /// The pages' indent on a folder's card: a subpage's (`Metrics.subTabIndent`).
  static let indent = Metrics.subTabIndent
  /// The card's room around the pills on it, on every side, as much as the pills' gap between each other: beside them,
  /// and above its first row and under its last (the rows' own 2 pt, plus `cardEdgePadding`). Its corners follow the
  /// pills' corners.
  static let cardInset: CGFloat = 4
  static let cardCornerRadius = Metrics.tabRowCornerRadius + cardInset
  static let cardEdgePadding = cardInset - (Metrics.tabRowPitch - Metrics.tabPillHeight) / 2
  /// A divider's row: a page's pill, in the card's 40 pt rhythm less the pills' 4 pt gap (it was 32, squeezed against
  /// its box's top edge).
  static let dividerRowHeight: CGFloat = 36
}

extension SidebarRow.CardEdges {
  /// The card's room added above its first row (`FolderMetrics.cardEdgePadding`); none without its tint.
  var paddingTop: CGFloat { top && tinted ? FolderMetrics.cardEdgePadding : 0 }
  /// The card's room added under its last row.
  var paddingBottom: CGFloat { bottom && tinted ? FolderMetrics.cardEdgePadding : 0 }
}

/// The tinted card behind a folder's pages, dividers and drop area: each of its rows draws its part
/// (`SidebarRow.CardEdges`), from just before the indented pills to the row's right edge. None under a closed folder's
/// page peeking out. A divider's rows draw their part of its box (`DividerBoxMark`).
///
/// Very slightly carved in (2026-10-30), the pills' emboss turned inside out: a soft shadow just inside its top
/// and left edges, and a thin light just inside its bottom edge. A row draws only the card's own edges in its part: the
/// outline it carves along runs past the row's open ends, out of its mask.
struct FolderCardSlice: View {
  let edges: SidebarRow.CardEdges
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let r = FolderMetrics.cardCornerRadius
    let shape = UnevenRoundedRectangle(topLeadingRadius: edges.top ? r : 0, bottomLeadingRadius: edges.bottom ? r : 0,
                                       bottomTrailingRadius: edges.bottom ? r : 0, topTrailingRadius: edges.top ? r : 0,
                                       style: .continuous)
    let dark = colorScheme == .dark
    let open: CGFloat = -8
    shape
      .fill(palette.frameHighlight.opacity(edges.tinted ? 0.6 : 0))
      .overlay {
        if edges.tinted {
          shape.stroke(Color.black.opacity(dark ? 0.55 : 0.13), lineWidth: 3)
            .padding(.top, edges.top ? 0 : open)
            .padding(.bottom, edges.bottom ? 0 : open)
            .blur(radius: 1.6)
            .offset(x: 0.6, y: 1.1)
            .mask(shape)
          if edges.bottom {
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(0), .white.opacity(dark ? 0.09 : 0.6)],
                                              startPoint: .center, endPoint: .bottom), lineWidth: 0.75)
              .padding(.top, edges.top ? 0 : open)
              .mask(shape)
          }
        }
      }
      .padding(.leading, FolderMetrics.indent - FolderMetrics.cardInset)
      .overlay { if edges.inDivider && edges.tinted { DividerBoxMark(edges: edges) } }
      .allowsHitTesting(false)
  }
}

/// A divider's box (dividers hold only their pages; the faint box picked from screenshots): a faint
/// accent fill behind the divider and its pages, rounded at the box's first row and its last. A row's part of it, in
/// the card slice's frame (the whole row).
struct DividerBoxMark: View {
  let edges: SidebarRow.CardEdges
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let r = Metrics.tabRowCornerRadius
    UnevenRoundedRectangle(topLeadingRadius: edges.dividerStart ? r : 0, bottomLeadingRadius: edges.dividerEnd ? r : 0,
                           bottomTrailingRadius: edges.dividerEnd ? r : 0, topTrailingRadius: edges.dividerStart ? r : 0,
                           style: .continuous)
      // 5 % in light, 4 % in dark (at 8 % the box read brighter than the folder's card).
      .fill(palette.accent.opacity(colorScheme == .dark ? 0.04 : 0.05))
      .padding(.leading, FolderMetrics.indent - 1)
      // 1 pt around its pills, wherever they sit on the card.
      .padding(.trailing, FolderMetrics.cardInset - 1)
      .padding(.top, (edges.dividerStart ? 1 : 0) + edges.paddingTop)
      .padding(.bottom, (edges.dividerEnd ? 1 : 0) + edges.paddingBottom)
  }
}

/// The sidebar's page tints (`TabRowView.tabColor`), for the parts that borrow them: the accent in Magic mode, else the
/// main section's colour; Incognito's selection stays neutral.
@MainActor
enum SidebarTint {
  static func base(_ app: AppState, _ palette: Palette) -> Color {
    app.preferences.colorScheme == .magic ? palette.accent : sidebarSectionColor(.main, palette: palette)
  }

  /// An open page's pill.
  static func selected(_ app: AppState, _ palette: Palette) -> Color {
    palette.neutralSelection?.page ?? base(app, palette).opacity(0.25)
  }

  /// A hovered page's pill: two thirds of the selected tint.
  static func hover(_ app: AppState, _ palette: Palette) -> Color {
    palette.neutralSelection == nil ? base(app, palette).opacity(0.25 * 2 / 3) : palette.frameHighlight
  }

  /// A hovered folder's or divider's row: half a page's hover, with the same lift (pick, 2026-11-08): the same
  /// family as the pages, never mistaken for the open page in dark mode.
  static func headerHover(_ app: AppState, _ palette: Palette) -> Color {
    palette.neutralSelection == nil ? base(app, palette).opacity(0.25 / 3) : palette.frameHighlight
  }
}

/// A closed folder's or divider's page count after its name: "· 3 pages", like the peek's "site · when" (pick,
/// 2026-11-09: one quiet count for both, where the folder's "(3 pages)" and the divider's bold "(2)" didn't match). On a
/// divider short of room it drops to "· 2" before the name loses a letter.
struct FolderCountLabel: View {
  let count: Int
  let onDivider: Bool
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.animationPolicy) private var policy
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let size: CGFloat = onDivider ? 11 : 12
    let label = { (words: Bool) in
      (Text("· ").foregroundColor(.primary.opacity(colorScheme == .dark ? 0.45 : 0.35))
        + Text(words ? "\(count) page\(count == 1 ? "" : "s")" : "\(count)").foregroundColor(.secondary))
        .font(.system(size: size))
        .lineLimit(1)
        // One page in, the number rolls up a step (the drop-in, `FolderDropIn`).
        .contentTransition(.numericText(value: Double(count)))
        .animation(reduceMotion ? nil : policy(.snappy(duration: 0.25)), value: count)
    }
    if onDivider {
      ViewThatFits(in: .horizontal) { label(true); label(false) }
    } else {
      label(true)
    }
  }
}

/// A folder's or divider's icon: an emoji, or an SF Symbol (`fallback` without one). A folder without its own icon is
/// drawn open or closed as it is (`FolderOutline`), in `tint` (the accent, on its row).
struct FolderItemIcon: View {
  let icon: String?
  let fallback: String
  var size: CGFloat = 15
  var tint: Color? = nil
  var open = false

  var body: some View {
    if let icon, icon.isSingleEmoji {
      // An emoji is bigger than its box (16 pt 🏛 is about 19.5 × 20 pt): proposed only the box, it drew cut flat (its
      // roof on screen). At its own size, centred in the box, it overflows a point or two into the row's icon column.
      Text(verbatim: icon).font(.system(size: size - 1)).fixedSize().frame(width: size, height: size)
    } else if icon == nil && fallback == PageFolder.defaultSymbol {
      FolderOutline(open: open)
        .stroke(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary),
                style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
        .frame(width: size, height: size)
    } else {
      Image(systemName: icon ?? fallback)
        .font(.system(size: size - 2, weight: .medium))
        .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
        .frame(width: size, height: size)
    }
  }
}

/// A folder's outline, closed (its tab, its body, the line under the tab) or open (its back with the tab, and the front
/// flap tipped forward); SF Symbols has no open folder. Drawn in a 17.3 × 13.7 box scaled to fit.
struct FolderOutline: Shape {
  var open: Bool

  func path(in rect: CGRect) -> Path {
    let box = CGSize(width: 17.3, height: 13.7)
    let s = min(rect.width / box.width, rect.height / box.height)
    let ox = rect.midX - box.width * s / 2, oy = rect.midY - box.height * s / 2
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
    var path = Path()
    if open {
      // The back: up the left side, the tab, along the top, a little way down the right side.
      path.move(to: p(0.7, 11.8))
      path.addLine(to: p(0.7, 2.6))
      path.addQuadCurve(to: p(2.2, 1.1), control: p(0.7, 1.1))
      path.addLine(to: p(5.6, 1.1))
      path.addLine(to: p(7.3, 2.9))
      path.addLine(to: p(13.6, 2.9))
      path.addQuadCurve(to: p(15.1, 4.4), control: p(15.1, 2.9))
      path.addLine(to: p(15.1, 6.6))
      // The front flap, tipped forward.
      path.move(to: p(1.3, 12.6))
      path.addLine(to: p(3.6, 7.4))
      path.addQuadCurve(to: p(4.6, 6.6), control: p(3.9, 6.6))
      path.addLine(to: p(16.0, 6.6))
      path.addQuadCurve(to: p(16.5, 7.4), control: p(16.8, 6.6))
      path.addLine(to: p(14.4, 12.0))
      path.addQuadCurve(to: p(13.5, 12.6), control: p(14.1, 12.6))
      path.closeSubpath()
    } else {
      path.move(to: p(0.7, 2.6))
      path.addQuadCurve(to: p(2.2, 1.1), control: p(0.7, 1.1))
      path.addLine(to: p(5.6, 1.1))
      path.addLine(to: p(7.3, 2.9))
      path.addLine(to: p(14.6, 2.9))
      path.addQuadCurve(to: p(16.1, 4.4), control: p(16.1, 2.9))
      path.addLine(to: p(16.1, 11.1))
      path.addQuadCurve(to: p(14.6, 12.6), control: p(16.1, 12.6))
      path.addLine(to: p(2.2, 12.6))
      path.addQuadCurve(to: p(0.7, 11.1), control: p(0.7, 12.6))
      path.closeSubpath()
      path.move(to: p(0.7, 4.7))
      path.addLine(to: p(16.1, 4.7))
    }
    return path
  }
}

/// The dashed line of a divider: the "Drop a page here" outline's dashes (`PageDropOutline`: 2 pt, round, 4 on 6 off),
/// one line instead of a box, in the accent colour (2026-10-24).
struct DividerDashes: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    path.move(to: CGPoint(x: rect.minX + 1, y: rect.midY))
    path.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.midY))
    return path
  }
}

/// A folder's row: its caret in the pages' icon line, its icon one indent right, its name; closed, how many pages it
/// holds. A click opens or closes it, a double-click renames it; ⋯ and ✓ on hover. Dragged (one with pages), its pages
/// move with it; meanwhile this row is the dashed outline of where it lands, on another folder's card when it'd become
/// a divider there (`card`).
struct FolderRowView: View {
  @Environment(\.sidebarPreview) private var preview
  let folder: PageFolder
  var card: SidebarRow.CardEdges? = nil
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var renameText = ""
  @State private var hoveringDone = false
  @State private var hoveringCaret = false

  /// Never in a swipe preview (`WorkspaceColumnPreview`): a second, hidden name field would take the focus from the real
  /// one, and its resign would end the rename.
  private var isRenaming: Bool { !preview && app.sidebar.renamingFolderItemID == folder.id }
  private var hovered: Bool { app.sidebar.hoveredFolderItemID == folder.id && !app.sidebar.isDragging }
  /// This row is the dragged folder's: an outline in its place, lit where it lands.
  private var dragged: TabDragSession? { app.sidebar.tabDrag.flatMap { $0.draggedFolder === folder ? $0 : nil } }

  var body: some View {
    Button { app.actions.toggleCollapse(folder) } label: {
      // Pointer action: folder-drag
      label.gesture(DragGesture(minimumDistance: 10).onChanged { _ in
        if !isRenaming { app.dragController.beginFolderDrag(folder) }
      })
    }
      .buttonStyle(BouncyButtonStyle.tab)
      .opacity(dragged != nil ? 0 : 1)
      .overlay {
        if let dragged {
          PageDropOutline(color: palette.accent, isLit: dragged.draggedPosition != nil)
            .padding(.vertical, 2)
            .allowsHitTesting(false)
        }
      }
      .frame(height: Metrics.tabRowPitch)
      .padding(.leading, card != nil ? FolderMetrics.indent : 0)
      .padding(.trailing, card != nil ? FolderMetrics.cardInset : 0)
      .padding(.top, card?.paddingTop ?? 0)
      .padding(.bottom, card?.paddingBottom ?? 0)
      .background { if let card { FolderCardSlice(edges: card) } }
      .dewToolTipLane()
      .dewToolTipRowHovered(hovered)
      // On the ✓, its tooltip, not the peek (`FolderPeek.restedRow`).
      .onChange(of: hoveringDone) { _, onDone in
        if onDone {
          app.sidebar.folderButtonHoverID = folder.id
        } else if app.sidebar.folderButtonHoverID == folder.id {
          app.sidebar.folderButtonHoverID = nil
        } else {
          return
        }
        FolderPeek.hoverChanged(app)
      }
      .onDisappear { if app.sidebar.folderButtonHoverID == folder.id { app.sidebar.folderButtonHoverID = nil } }
      // A reused cell handed another folder with the pointer on the ✓.
      .onChange(of: folder.id) { old, _ in if app.sidebar.folderButtonHoverID == old { app.sidebar.folderButtonHoverID = nil } }
      // Pointer action: folder-double-click
      .simultaneousGesture(TapGesture(count: 2).onEnded { app.sidebar.renamingFolderItemID = folder.id })
      // Pointer action: folder-menu
      .contextMenu { FolderMenuContent(folder: folder) }
      .dewPointerStyle(.link)
      // Pointed at the whole row: a click on it closes the picker and goes on.
      .dewPopover(isPresented: iconPicker, arrowEdge: .trailing, anchorClickPassesThrough: true) {
        FolderIconPicker(selected: folder.icon) { app.actions.setIcon($0, for: folder) }
      }
      .background {
        FolderPeekAnchor(id: folder.id, item: .folder(folder), isPresented: FolderPeek.isShown(folder.id, app: app), app: app,
                         palette: palette)
      }
      .onChange(of: isRenaming, initial: true) { _, renaming in if renaming { renameText = folder.name } }
      // A click opens or closes it: VoiceOver says which it is, as the create menu's "+" does.
      .accessibilityValue(folder.isCollapsed ? "Collapsed" : "Expanded")
      .accessibilityIdentifier("folderRow.\(folder.id.uuidString)")
      .e2eFrame("folderRow.\(folder.id.uuidString)")
  }

  private var iconPicker: Binding<Bool> {
    Binding(get: { app.sidebar.iconPickerItemID == folder.id },
            set: { if !$0, app.sidebar.iconPickerItemID == folder.id { app.sidebar.iconPickerItemID = nil } })
  }

  private var label: some View {
    ZStack(alignment: .leading) {
      RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
        .fill(hovered ? SidebarTint.headerHover(app, palette) : .clear)
        .embossed(hovered, cornerRadius: Metrics.tabRowCornerRadius)
        .dropInGlow(FolderDropIn.landings(of: folder.id, app), item: folder.id, color: palette.accent, cornerRadius: Metrics.tabRowCornerRadius)
      HStack(spacing: Metrics.tabPadding) {
        Image(systemName: "arrowtriangle.right.fill")
          .scaleEffect(x: 0.5, y: 1)
          .rotationEffect(.degrees(folder.isCollapsed ? 0 : 90))
          .tabActionStyle(.icon, hovering: $hoveringCaret)
          .animationWrapper(.interactiveSpring(), value: folder.isCollapsed)
          .frame(width: Metrics.leftIconWidth)
          .e2eFrame("folderRow.caret.\(folder.id.uuidString)")
        FolderItemIcon(icon: folder.icon, fallback: PageFolder.defaultSymbol, size: Metrics.faviconSize + 2,
                       tint: palette.accent, open: !folder.isCollapsed)
          .dropInBounce(FolderDropIn.landings(of: folder.id, app), item: folder.id)
          .folderIconAnchor(folder.id)
          .e2eFrame("folderRow.icon.\(folder.id.uuidString)")
          .frame(width: Metrics.leftIconWidth)
        if isRenaming {
          SidebarTextField(placeholder: PageFolder.defaultName, text: $renameText, font: .systemFont(ofSize: 13, weight: .semibold),
                           accent: NSColor(palette.accent), onSubmit: commitRename, onCancel: cancelRename,
                           onResign: resignRename, endsOnClickAway: true)
            .frame(height: 16)
          SaveFromTextFieldButton(showCancelButton: renameText.trimmingCharacters(in: .whitespaces) == folder.name, action: commitRename)
        } else {
          title
          Spacer(minLength: 0)
          actions
        }
      }
      .padding(.horizontal, Metrics.tabPadding)
      // A page pill's room around its icons (`TabRowView.label`): the caret's hover box is inset in the pill like a page
      // caret's, never touching its top and bottom edges.
      .padding(.vertical, Metrics.tabPadding)
    }
    .frame(height: Metrics.tabPillHeight)
    .contentShape(Rectangle())
    .padding(.vertical, 2)
    .contentShape(Rectangle())
  }

  private var title: some View {
    let count = folder.isCollapsed ? FolderDropIn.shownCount(FolderLayout.pages(in: folder).count, of: folder.id, app) : 0
    return HStack(spacing: 5) {
      Text(folder.displayName)
        .font(.body.weight(.semibold))
        // A step under the workspace title (15 pt semibold), still over its pages.
        .opacity(0.85)
        .lineLimit(1)
        .truncationMode(.tail)
        .animatedStrikethrough(hoveringDone && hovered, color: .secondary)
        .dewToolTipReveal(folder.displayName, font: .body.weight(.semibold), side: .trailing)
        // Closed with pages, the row shows its peek, out where the name would go, and the peek names the folder.
        .dewToolTipsHidden(folder.isCollapsed && !FolderLayout.pages(in: folder).isEmpty)
      if folder.isCollapsed { FolderCountLabel(count: count, onDivider: false).layoutPriority(1) }
    }
  }

  @ViewBuilder
  private var actions: some View {
    if hovered {
      HStack(spacing: 0) {
        // AppKit's pop-up button, like a page row's ⋯, and the rest of its box (`RowMenuArea`).
        Menu { FolderMenuContent(folder: folder) } label: { Image(systemName: "ellipsis") }
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .rotationEffect(.degrees(-90))
          .tabActionStyle(.icon)
          .overlay { RowMenuArea { FolderMenuContent(folder: folder) } }
          .accessibilityLabel("Folder options")
          .accessibilityIdentifier("folderRow.options")
          .e2eFrame("folderRow.options.\(folder.id.uuidString)")
        Button { app.actions.requestMarkFolderAsDone(folder); hoveringDone = false } label: { Image(systemName: "checkmark") }
          .buttonStyle(TabBindingButtonStyle(hovering: $hoveringDone))
          .dewToolTip("Mark the folder's pages as done", side: .trailing)
          .onDisappear { hoveringDone = false }
          .accessibilityLabel("Mark folder as done")
          .accessibilityIdentifier("folderRow.done")
          .e2eFrame("folderRow.done.\(folder.id.uuidString)")
      }
      .transition(.offset(x: 10).combined(with: .opacity))
    }
  }

  private func commitRename() {
    app.actions.renameFolder(folder, as: renameText)
    DispatchQueue.main.async { app.sidebar.renamingFolderItemID = nil }
  }

  private func cancelRename() {
    renameText = folder.name
    app.sidebar.renamingFolderItemID = nil
  }

  /// Clicking away keeps what was typed, as Return does (like Arc); Esc has already ended it.
  private func resignRename() {
    guard isRenaming else { return }
    app.actions.renameFolder(folder, as: renameText)
    app.sidebar.renamingFolderItemID = nil
  }
}

/// A divider on a folder's card: its icon in the favicons' line, its name in the titles', then its dashes to the edge
/// and its caret. A click opens or closes it, a double-click renames it. Dragged (one with pages), its pages move with
/// it; meanwhile this row is the dashed outline of where it lands, off the card when it'd become a folder there (`card`
/// nil).
struct DividerRowView: View {
  @Environment(\.sidebarPreview) private var preview
  let divider: PageDivider
  let folder: PageFolder
  var card: SidebarRow.CardEdges? = nil
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var renameText = ""
  @State private var hoveringCaret = false

  private var isRenaming: Bool { !preview && app.sidebar.renamingFolderItemID == divider.id }
  private var hovered: Bool { app.sidebar.hoveredFolderItemID == divider.id && !app.sidebar.isDragging }
  /// This row is the dragged divider's: an outline in its place, lit where it lands.
  private var dragged: TabDragSession? { app.sidebar.tabDrag.flatMap { $0.draggedDivider === divider ? $0 : nil } }

  var body: some View {
    Button { app.actions.toggleCollapse(divider) } label: {
      // Pointer action: folder-drag
      label.gesture(DragGesture(minimumDistance: 10).onChanged { _ in
        if !isRenaming { app.dragController.beginDividerDrag(divider) }
      })
    }
      .buttonStyle(.dewPlain)
      .opacity(dragged != nil ? 0 : 1)
      .overlay {
        if let dragged {
          PageDropOutline(color: palette.accent, isLit: dragged.draggedPosition != nil)
            .padding(.vertical, 2)
            .allowsHitTesting(false)
        }
      }
      // Pointer action: folder-double-click
      .simultaneousGesture(TapGesture(count: 2).onEnded { app.sidebar.renamingFolderItemID = divider.id })
      // Pointer action: folder-menu
      .contextMenu { DividerMenuContent(divider: divider, folder: folder) }
      .dewPointerStyle(.link)
      .padding(.leading, card != nil ? FolderMetrics.indent : 0)
      .padding(.trailing, card != nil ? FolderMetrics.cardInset : 0)
      .frame(height: FolderMetrics.dividerRowHeight)
      .padding(.top, card?.paddingTop ?? 0)
      .padding(.bottom, card?.paddingBottom ?? 0)
      .background { if let card { FolderCardSlice(edges: card) } }
      .dewToolTipLane()
      .dewToolTipRowHovered(hovered)
      // As a closed folder's row: its peek comes out where its tooltips would.
      .dewToolTipsHidden(divider.isCollapsed && !FolderLayout.pages(under: divider).isEmpty)
      // Pointed at the whole row: a click on it closes the picker and goes on.
      .dewPopover(isPresented: iconPicker, arrowEdge: .trailing, anchorClickPassesThrough: true) {
        FolderIconPicker(selected: divider.icon) { app.actions.setIcon($0, for: divider) }
      }
      .background {
        FolderPeekAnchor(id: divider.id, item: .divider(divider), isPresented: FolderPeek.isShown(divider.id, app: app), app: app,
                         palette: palette)
      }
      .onChange(of: isRenaming, initial: true) { _, renaming in if renaming { renameText = divider.name } }
      .accessibilityValue(divider.isCollapsed ? "Collapsed" : "Expanded")
      .accessibilityIdentifier("dividerRow.\(divider.id.uuidString)")
      .e2eFrame("dividerRow.\(divider.id.uuidString)")
  }

  private var iconPicker: Binding<Bool> {
    Binding(get: { app.sidebar.iconPickerItemID == divider.id },
            set: { if !$0, app.sidebar.iconPickerItemID == divider.id { app.sidebar.iconPickerItemID = nil } })
  }

  private var label: some View {
    let dashes = palette.accent.opacity(0.5)
    return HStack(spacing: Metrics.tabPadding) {
      FolderItemIcon(icon: divider.icon, fallback: PageDivider.defaultSymbol, size: Metrics.faviconSize)
        .dropInBounce(FolderDropIn.landings(of: divider.id, app), item: divider.id)
        .folderIconAnchor(divider.id)
        // Faded in select mode, where its dashed square passed for one more checkbox in their column (hidden, it left a
        // hole in the column).
        .opacity(folder.workspace?.isSelectMode == true ? 0.35 : 1)
        .frame(width: Metrics.leftIconWidth)
      if isRenaming {
        SidebarTextField(placeholder: "Divider name", text: $renameText, font: .systemFont(ofSize: 12, weight: .semibold),
                         accent: NSColor(palette.accent), onSubmit: commitRename, onCancel: cancelRename,
                         onResign: resignRename, endsOnClickAway: true)
          .frame(width: 120, height: 16)
      } else {
        let count = divider.isCollapsed ? FolderDropIn.shownCount(FolderLayout.pages(under: divider).count, of: divider.id, app) : 0
        if !divider.name.isEmpty || divider.isCollapsed {
          HStack(spacing: 4) {
            // The name first, then its count, then the dashes (the name went "L…" behind a longer count).
            if !divider.name.isEmpty {
              Text(divider.name).lineLimit(1).truncationMode(.tail).layoutPriority(1).dewToolTipReveal(divider.name, side: .trailing)
            }
            if divider.isCollapsed { FolderCountLabel(count: count, onDivider: true) }
          }
          .font(.system(size: 11, weight: .semibold))
          .foregroundColor(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .layoutPriority(1)
        }
      }
      DividerDashes()
        .stroke(dashes, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 6]))
        .frame(height: 2)
        // At least 24 pt of dashes; 16 while the ⋯ is in, so it never squeezes the ⋯ or the name.
        .frame(minWidth: hovered && !isRenaming ? 16 : 24, maxWidth: .infinity)
        // Up to the caret's box, never under it.
        .padding(.trailing, -Metrics.tabPadding)
      HStack(spacing: 0) {
        if hovered && !isRenaming {
          // A folder row's ⋯ (`FolderRowView.actions`), the same menu as a right-click, as far from the caret as a folder's
          // ⋯ is from its ✓.
          Menu { DividerMenuContent(divider: divider, folder: folder) } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .rotationEffect(.degrees(-90))
            .tabActionStyle(.icon)
            .frame(width: Metrics.leftIconWidth)
          .accessibilityLabel("Divider options")
            .accessibilityIdentifier("dividerRow.options")
            .e2eFrame("dividerRow.options.\(divider.id.uuidString)")
            .transition(.offset(x: 10).combined(with: .opacity))
        }
        // A page's collapse caret (`CollapseCaret`): its box inset in the pill like a page's, never past the pill.
        Image(systemName: "arrowtriangle.right.fill")
          .scaleEffect(x: 0.5, y: 1)
          .rotationEffect(.degrees(divider.isCollapsed ? 0 : 90))
          .tabActionStyle(.icon, hovering: $hoveringCaret)
          .animationWrapper(.interactiveSpring(), value: divider.isCollapsed)
          .e2eFrame("dividerRow.caret.\(divider.id.uuidString)")
      }
    }
    // The dashes draw back for the ⋯ instead of jumping.
    .animation(Motion.scaled(.easeOut(duration: 0.15)), value: hovered)
    .padding(.horizontal, Metrics.tabPadding)
    // A page pill's room around its icons (`TabRowView.label`): the caret's box is a page caret's 25 × 26 pt.
    .padding(.vertical, (FolderMetrics.dividerRowHeight - (Metrics.tabPillHeight - 2 * Metrics.tabPadding)) / 2)
    .frame(maxHeight: .infinity)
    .background {
      RoundedRectangle(cornerRadius: Metrics.tabActionCornerRadius, style: .continuous)
        .fill(hovered ? SidebarTint.headerHover(app, palette) : .clear)
        .embossed(hovered, cornerRadius: Metrics.tabActionCornerRadius)
        .dropInGlow(FolderDropIn.landings(of: divider.id, app), item: divider.id, color: palette.accent, cornerRadius: Metrics.tabActionCornerRadius)
        .padding(.vertical, 2)
    }
    .contentShape(Rectangle())
  }

  private func commitRename() {
    app.actions.renameDivider(divider, as: renameText)
    DispatchQueue.main.async { app.sidebar.renamingFolderItemID = nil }
  }

  private func cancelRename() {
    renameText = divider.name
    app.sidebar.renamingFolderItemID = nil
  }

  /// Clicking away keeps what was typed, as Return does (like Arc); Esc has already ended it.
  private func resignRename() {
    guard isRenaming else { return }
    app.actions.renameDivider(divider, as: renameText)
    app.sidebar.renamingFolderItemID = nil
  }
}

/// An open folder without pages: "Drop pages here" on its card, dashed like a section's drop area, lit while a page is
/// over it.
struct FolderDropAreaRowView: View {
  let folder: PageFolder
  let card: SidebarRow.CardEdges
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let lit = app.sidebar.tabDrag?.hoveredTarget == .folder(folder.id)
    Text("Drop pages here")
      .font(.system(size: 12, weight: .medium))
      .foregroundColor(palette.accent.highlighted(.mild))
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(PageDropOutline(color: palette.accent, isLit: lit))
      .padding(.vertical, 2)
      .padding(.leading, FolderMetrics.indent)
      .padding(.trailing, FolderMetrics.cardInset)
      .frame(height: Metrics.tabRowPitch)
      .padding(.top, card.paddingTop)
      .padding(.bottom, card.paddingBottom)
      .background { FolderCardSlice(edges: card) }
      // Pointer action: folder-menu
      .contextMenu { FolderMenuContent(folder: folder) }
      .accessibilityIdentifier("folderDropArea.\(folder.id.uuidString)")
      .e2eFrame("folderDropArea.\(folder.id.uuidString)")
  }
}

/// A dragged folder's or divider's floating preview: its row card (icon and name), with the stack and its pages' count.
struct FolderDragPreviewView: View {
  @Environment(\.colorScheme) private var colorScheme
  let session: TabDragSession
  let title: String
  let icon: String?
  let fallback: String
  let open: Bool
  let width: CGFloat
  @Environment(Palette.self) private var palette
  @State private var showStack = false

  var body: some View {
    TabDragPreview(title: title, rowWidth: width, count: session.selectedTabs.count,
                   isOutsideWindow: false, showsStack: showStack) { size in
      // A folder's icon in its row's accent; a divider's, as its row's, plain.
      FolderItemIcon(icon: icon, fallback: fallback, size: size, tint: fallback == PageFolder.defaultSymbol ? palette.accent : nil,
                     open: open)
    }
    .environment(\.colorScheme, palette.preferredColorScheme ?? colorScheme)
    .onAppear { DispatchQueue.main.async { withAppAnimation(.interactiveSpring()) { showStack = true } } }
  }
}

// MARK: - Menus

/// A folder's right-click menu and ⋯.
struct FolderMenuContent: View {
  let folder: PageFolder
  @Environment(AppState.self) private var app

  var body: some View {
    Button { app.actions.newPage(in: folder) } label: { Label("New Page in Folder", systemImage: "plus") }
    Button { FolderLinkActions.paste(into: folder, app: app) } label: { Label("Paste Link into Folder", systemImage: "doc.on.clipboard") }
    Button {
      let divider = app.actions.createDivider(in: folder)
      app.sidebar.renamingFolderItemID = divider.id
    } label: { Label("New Divider", systemImage: "minus") }
    if let workspace = folder.workspace {
      MoveToFolderMenu(folders: FolderLayout.shownFolders(of: workspace).filter { $0 !== folder }, asDividerTitle: "As a Divider",
                       asPages: { app.actions.mergeFolder(folder, into: $0, asDivider: false) },
                       asDivider: { app.actions.mergeFolder(folder, into: $0) })
    }
    Divider()
    Button { app.sidebar.renamingFolderItemID = folder.id } label: { Label("Rename", systemImage: "character.cursor.ibeam") }
    Button { app.sidebar.iconPickerItemID = folder.id } label: { Label("Change Icon…", systemImage: "face.smiling") }
    Button { app.actions.toggleCollapse(folder) } label: {
      Label(folder.isCollapsed ? "Open Folder" : "Close Folder", systemImage: folder.isCollapsed ? "chevron.down" : "chevron.right")
    }
    // Up into the Locked section with its pages locked, or back down under the hairline with them unlocked
    // (`LockedSection`).
    // (Not with Classic sidebar on: no Locked section.) Read from the preferences, which the menu observes: a flip keeps
    // the folder's row (`RowUpdate.keep`), and `LockedSection.isEnabled`, a plain static, wouldn't draw it again.
    // (Nor in Quick: nothing is locked there.)
    if app.preferences.lockedSectionEnabled, folder.workspace?.isQuick != true {
      Button { app.actions.setLocked(!folder.isLocked, for: folder) } label: {
        Label(folder.isLocked ? "Unlock Folder" : "Lock Folder", systemImage: folder.isLocked ? "lock.open" : "lock")
      }
    }
    Button { FolderLinkActions.copy(app.actions.links(in: folder), from: folder.displayName, app: app) } label: {
      Label("Copy All Links", systemImage: "link")
    }
    Divider()
    Button { app.actions.removeFolder(folder) } label: { Label("Remove Folder, Keep Pages", systemImage: "folder.badge.minus") }
    Button { app.actions.requestMarkFolderAsDone(folder) } label: { Label("Mark Folder as Done…", systemImage: "checkmark") }
  }
}

/// A divider's right-click menu.
struct DividerMenuContent: View {
  let divider: PageDivider
  let folder: PageFolder
  @Environment(AppState.self) private var app

  var body: some View {
    // Its folder now: a row kept after the divider was dragged into another folder may still name the one it left.
    Button { app.actions.newPage(in: divider.folder ?? folder, divider: divider) } label: {
      Label("New Page Under Divider", systemImage: "plus")
    }
    Button { FolderLinkActions.paste(into: divider.folder ?? folder, divider: divider, app: app) } label: {
      Label("Paste Link Under Divider", systemImage: "doc.on.clipboard")
    }
    if let workspace = folder.workspace {
      let own = divider.folder ?? folder
      MoveToFolderMenu(folders: FolderLayout.shownFolders(of: workspace).filter { $0 !== own }, asDividerTitle: "As a Divider",
                       asPages: { app.actions.moveDivider(divider, into: $0, asDivider: false) },
                       asDivider: { app.actions.moveDivider(divider, into: $0) })
      Button { app.actions.makeFolder(of: divider) } label: { Label("Turn into Folder", systemImage: "folder.badge.plus") }
    }
    Divider()
    Button { app.sidebar.renamingFolderItemID = divider.id } label: { Label("Rename", systemImage: "character.cursor.ibeam") }
    Button { app.sidebar.iconPickerItemID = divider.id } label: { Label("Change Icon…", systemImage: "face.smiling") }
    Button { app.actions.toggleCollapse(divider) } label: {
      Label(divider.isCollapsed ? "Open Divider" : "Close Divider", systemImage: divider.isCollapsed ? "chevron.down" : "chevron.right")
    }
    Button { FolderLinkActions.copy(app.actions.links(in: divider.folder ?? folder, divider: divider), from: divider.name.isEmpty ? "this divider" : divider.name, app: app) } label: {
      Label("Copy All Links", systemImage: "link")
    }
    Divider()
    Button { app.actions.removeDivider(divider) } label: { Label("Remove Divider", systemImage: "minus.circle") }
  }
}

/// The folder items of a Main page's menu (one clear item, no second "New Folder"): turn it (or the
/// selection) into a folder, or into a divider when they're all in one folder; move them to another folder, as pages or
/// as a new divider, at its end; take them out of their folder.
struct FolderPageMenuItems: View {
  let tab: BrowserTab
  /// The page, or the selection.
  let pages: [BrowserTab]
  @Environment(AppState.self) private var app

  var body: some View {
    // Folders in Quick too (Organize makes them there), not in Shared with me.
    if let workspace = tab.workspace, !workspace.isSharedWithMe, FolderLayout.isMain(tab) {
      let roots = pages.filter { $0.parent.map { !pages.contains($0) } ?? true }.filter(FolderLayout.isMain)
      let shared = app.actions.sharedFolder(of: roots)
      Divider()
      Button { group(roots) } label: {
        Label(shared != nil ? "Turn into Divider" : "Turn into Folder", systemImage: shared != nil ? "minus" : "folder.badge.plus")
      }
      // Folders in other workspaces too (Arc: "move it to a Folder in any space"); not across the private boundary.
      let elsewhere = app.library.visibleWorkspaces.filter {
        $0 !== workspace && !$0.isSharedWithMe && app.actions.canMove(tab, to: $0) && !FolderLayout.shownFolders(of: $0).isEmpty
      }
      MoveToFolderMenu(folders: FolderLayout.shownFolders(of: workspace).filter { $0 !== shared }, asDividerTitle: "As a New Divider",
                       here: workspace, elsewhere: elsewhere,
                       asPages: { app.actions.move(roots, into: $0) },
                       asDivider: { folder in
                         if let divider = app.actions.moveAsDivider(roots, into: folder) { app.sidebar.renamingFolderItemID = divider.id }
                       })
      if roots.contains(where: { FolderLayout.folder(of: $0) != nil }) {
        Button { app.actions.takeOutOfFolder(roots) } label: { Label("Take Out of Folder", systemImage: "folder.badge.minus") }
      }
    }
  }

  /// A new folder (a divider when they're all in one folder) holding the pages, its name ready to type.
  private func group(_ roots: [BrowserTab]) {
    switch app.actions.group(roots) {
    case .folder(let folder)?: app.sidebar.renamingFolderItemID = folder.id
    case .divider(let divider)?: app.sidebar.renamingFolderItemID = divider.id
    case nil: break
    }
  }
}

/// "Move to Folder ▸ <folder> ▸ As Pages / As a (New) Divider" (the same small menu for every folder,
/// landing at its end), for pages, a folder or a divider. Nothing without another folder. For pages, `elsewhere`'s
/// folders too, each workspace under its name (`here` names the first group then).
struct MoveToFolderMenu: View {
  let folders: [PageFolder]
  let asDividerTitle: String
  var here: Workspace? = nil
  var elsewhere: [Workspace] = []
  let asPages: (PageFolder) -> Void
  let asDivider: (PageFolder) -> Void

  var body: some View {
    if !folders.isEmpty || !elsewhere.isEmpty {
      Menu {
        if elsewhere.isEmpty {
          items(folders)
        } else {
          if !folders.isEmpty { Section(here?.titleWithIcon() ?? "") { items(folders) } }
          ForEach(elsewhere) { workspace in
            Section(workspace.titleWithIcon()) { items(FolderLayout.shownFolders(of: workspace)) }
          }
        }
      } label: {
        Label("Move to Folder", systemImage: "folder")
      }
    }
  }

  private func items(_ folders: [PageFolder]) -> some View {
    ForEach(folders, id: \.id) { folder in
      Menu(folder.displayName) {
        Button("As Pages") { asPages(folder) }
        Button(asDividerTitle) { asDivider(folder) }
      }
    }
  }
}

/// "Copy All Links" and "Paste Link into Folder" (Arc's folder actions; pick, 2026-11-07).
@MainActor
enum FolderLinkActions {
  /// The links, one per line, and a toast saying how many.
  static func copy(_ links: [URL], from name: String, app: AppState) {
    guard !links.isEmpty else {
      app.toasts.post(Toast(title: "No links to copy", text: "Only New Pages in \(name)", icon: "link"))
      return
    }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(links.map(\.absoluteString).joined(separator: "\n"), forType: .string)
    app.toasts.post(Toast(title: links.count == 1 ? "Copied 1 link" : "Copied \(links.count) links", text: name, icon: "link"))
  }

  /// The link on the clipboard as a page at the end of the folder (or divider), shown; a toast without one.
  static func paste(into folder: PageFolder, divider: PageDivider? = nil, app: AppState) {
    guard let url = NSPasteboard.general.string(forType: .string).flatMap(SearchNavigation.link(fromPasted:)) else {
      app.toasts.post(Toast(title: "No link to paste", text: "Copy a web address first", icon: "doc.on.clipboard"))
      return
    }
    app.actions.newPage(in: folder, divider: divider, url: url)
  }
}

// MARK: - Icon picker

/// A folder's or divider's icon: Emojis | Icons (the workspace icon picker's grids), and "Default".
struct FolderIconPicker: View {
  let selected: String?
  let onPick: (String?) -> Void
  @Environment(Palette.self) private var palette
  @State private var tab = 0
  @State private var query = ""

  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 0) {
        ForEach(Array(["Emojis", "Icons"].enumerated()), id: \.offset) { i, title in
          Button { tab = i } label: {
            Text(title)
              .font(.headline.weight(.medium))
              .foregroundColor(tab == i ? palette.accent : .secondary)
              .frame(maxWidth: .infinity, minHeight: 28)
              .background { if tab == i { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(palette.accent.opacity(0.1)) } }
              .contentShape(Rectangle())
          }
          .buttonStyle(.dewPlain)
        }
        Button("Default") { onPick(nil) }
          .buttonStyle(.dewPlain)
          .foregroundColor(.secondary)
          .padding(.horizontal, 8)
      }
      HStack(spacing: 5) {
        Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundColor(.secondary)
        TextField(tab == 0 ? "Search emojis by keyword" : "Search icons", text: $query).textFieldStyle(.plain)
      }
      .padding(6)
      .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(palette.background.highlighted(.low)))
      ScrollView {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(33), spacing: 1), count: 7), spacing: 1) {
          if tab == 0 {
            // Once each: the Favorites are in their groups too, and a ForEach needs its ids unique.
            ForEach(EmojiCatalog.uniqueItems(matching: query), id: \.self) { emoji in
              IconCell(value: emoji, isEmoji: true, selected: selected == emoji) { onPick(emoji) }
            }
          } else {
            ForEach(SymbolCatalog.symbols(matching: query), id: \.self) { name in
              IconCell(value: name, isEmoji: false, selected: selected == name) { onPick(name) }
            }
          }
        }
        .frame(width: 245)
      }
      .frame(height: 260)
    }
    .padding(12)
    .frame(width: 270)
  }
}

// MARK: - Right-click on the list's empty space

/// The list's empty space (below the pages, the New Page row, a section's label), right-clicked: "New Page", "New
/// Folder".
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
    })
    // In the Locked section, above the hairline: the pages put in it are locked (`LockedSection`).
    if LockedSection.isEnabled {
      menu.addItem(ClosureMenuAction.item(title: "New Locked Folder", symbol: "lock") { [weak app, weak workspace] in
        guard let app, let workspace, let folder = app.actions.createFolder(in: workspace, locked: true) else { return }
        app.sidebar.renamingFolderItemID = folder.id
      })
    }
    return menu
  }
}

/// An `NSMenuItem` running a closure: its target, kept alive by the item (a menu item's target is weak).
@MainActor
final class ClosureMenuAction: NSObject {
  private let handler: @MainActor () -> Void
  init(_ handler: @escaping @MainActor () -> Void) { self.handler = handler }
  @objc func run() { handler() }

  static func item(title: String, symbol: String? = nil, handler: @escaping @MainActor () -> Void) -> NSMenuItem {
    let action = ClosureMenuAction(handler)
    let item = NSMenuItem(title: title, action: #selector(run), keyEquivalent: "")
    item.target = action
    item.representedObject = action
    if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    return item
  }
}
