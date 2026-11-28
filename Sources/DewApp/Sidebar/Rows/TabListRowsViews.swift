import AppKit
import DewCore
import SwiftUI

/// Section label: "Main" and "Side" (next to each other, and while a page is dragged; otherwise the sections are marked by
/// their New Page buttons, `CreatePageButtonView`). `TabList/TabListDivider.swift`: label 12 pt semibold, a step under the workspace title and the page
/// titles (sidebar polish, 2026-10-30; it was 14 pt medium, louder than the title above it), section colour when that
/// area has focus (else primary@0.6, via white × colorMultiply), icon only when focused.
struct TabListDividerView: View {
  static let font = Font.system(size: 12, weight: .semibold)
  let section: TabListSection
  /// Under the workspace title: the list's first row, or stuck on the top edge of Main's part.
  var atTop = false
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  /// The listed workspace: the current one.
  private var workspace: Workspace? { app.currentWorkspace }

  private var title: String {
    switch section {
    case .main: return "Main"
    case .side: return "Side"
    }
  }

  private var icon: String? {
    let splitSide = app.splitScreenShowsSideTab
    switch section {
    case .main: return splitSide ? "rectangle.lefthalf.inset.fill" : "rectangle.inset.fill"
    case .side: return "rectangle.righthalf.inset.fill"
    }
  }

  private var isFocused: Bool {
    let focus = app.currentWorkspace?.liveState.focusedOn
    switch section {
    case .main: return focus == .primary
    case .side: return focus == .secondary
    }
  }

  private var color: Color {
    guard isFocused else { return Color.primary.opacity(0.6) }
    switch section {
    case .side: return palette.accentAlt
    case .main: return palette.accent
    }
  }

  var body: some View {
    HStack(spacing: 10) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(title).lineLimit(1)
          .foregroundColor(.white)
          .colorMultiply(color)
          .e2eFrame(section == .main ? "sidebar.section.main" : "sidebar.section.side")
        if isFocused, let icon {
          // Its symbol changes as split screen opens or closes, inside the shell's slide: drawn by Core Animation
          // (`LayerSymbol`), not redrawn on every frame of it.
          LayerSymbol(name: icon, color: color, font: Self.font)
            .aspectRatio(1, contentMode: .fill)
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
        }
        Spacer()
      }
      .font(Self.font)
      .animationWrapper(.interactiveSpring(), value: isFocused)
    }
    // The first letter under the workspace title's: the title's text sits 1 pt short of `tabContentInset` for its side
    // bearing.
    .padding(.leading, Metrics.tabContentInset - 1)
    .padding(.trailing, Metrics.tabContentInset)
    .padding(.top, atTop ? 3 : 11)
    .frame(height: Self.height(atTop: atTop), alignment: .top)
    .background(palette.frameFill)
  }

  /// The label's row height. Its text is as far under what's above it as the workspace title's is under the applets:
  /// 29.5 pt from the title's baseline, or from the New Page row's over a section, to the label's cap height; and the
  /// first page's text 25 pt under the label's baseline either way.
  /// At 12 pt semibold (was 14 medium) the cap height sits 0.5 pt lower in its line and the baseline 1.9 pt higher: the
  /// text starts 0.5 pt lower and the row is 1.5 pt shorter, keeping both distances (to the half point).
  static func height(atTop: Bool) -> CGFloat { TabListRowMetrics.dividerHeight(atTop: atTop) }
}

/// The dashed outline of a place a dragged page can go: a section's "Drop a page here" area and the placeholder where
/// the page lands in the list. 2 pt rounded dashes all around in `color`, the page rows' corners (the applets' outline
/// around their tiles, 3 pt out, rounder); lit (the target): full colour and a 0.12 fill.
struct PageDropOutline: View {
  let color: Color
  let isLit: Bool
  var cornerRadius = Metrics.tabRowCornerRadius

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    shape
      .fill(color.opacity(isLit ? 0.12 : 0))
      .overlay(shape.strokeBorder(color.opacity(isLit ? 1 : 0.5), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 6])))
  }
}

/// "Drop a page here …" (`TabList/EmptyTabsDropArea.swift`): body medium centred, colour section.highlighted(.mild),
/// padding 18, in a `PageDropOutline` lit while a page hovers it. 5 pt above and below it in its row: the list fades
/// its last 5 pt, which took the outline's bottom edge under an empty Main. It fills its row: an empty Side section's
/// is the size of Main's during a drag, and once Main fills the list it grows on the list's bottom edge to fit the split
/// screen's drop icon above the text (2026-10-08 and 2026-10-15), which shows once it fits.
struct EmptyTabsDropAreaView: View {
  let section: TabListSection
  let isTargeted: Bool
  /// Empty Quick's own line (`ShortcutSentences.quickEmpty`), naming Go to Quick's keys (`quickKeys`) when it has some.
  var quick = false
  var quickKeys: String?
  /// The tour's sidebar step: it says what the part is for (`EmptyAreaCopy.explained`).
  var explains = false
  @Environment(Palette.self) private var palette

  /// The room above and below the outline in its row.
  static let verticalInset = TabListRowMetrics.emptyDropAreaVerticalInset

  /// The row's height in a row `width` wide: its text, the padding around it and the room above and below, and with
  /// `icon` the split screen's icon above the text (`SideSectionPlacement.dropAreaIconRoom`).
  static func height(for section: TabListSection, width: CGFloat, icon: Bool = false, quick: Bool = false,
                     quickKeys: String? = nil, explains: Bool = false) -> CGFloat {
    TabListRowMetrics.emptyDropAreaHeight(for: section, width: width, icon: icon, quick: quick, quickKeys: quickKeys,
                                          explains: explains)
  }

  var body: some View {
    let color = sidebarSectionColor(section, palette: palette)
    GeometryReader { proxy in
      VStack(spacing: 10) {
        // A point short still fits it: the grown area's height is rounded down to whole points.
        if section == .side, !explains,
           proxy.size.height + 2 * Self.verticalInset >= Self.height(for: section, width: proxy.size.width, icon: true) - 1 {
          Image(systemName: "rectangle.righthalf.inset.fill.arrow.right")
            .font(.system(size: 22, weight: .regular))
        }
        Text(EmptyAreaCopy.text(for: section, quick: quick, quickKeys: quickKeys, explains: explains))
          .font(.system(.body).weight(.medium))
          .multilineTextAlignment(.center)
      }
      .foregroundColor(color.highlighted(.mild))
      .padding(18)
      .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
    }
    .background(PageDropOutline(color: color, isLit: isTargeted))
    // (The tour's sidebar step rings it, one part at a time.)
    .hintAnchor(section == .side ? .sidebarSide : .sidebarPages)
    .padding(.vertical, Self.verticalInset)
    .onChange(of: isTargeted) { _, targeted in
      if targeted { Haptics.perform(.alignment) }
    }
  }
}

/// "Drop here to lock": the area right above the workspace's hairline while a page that isn't above it is dragged
/// (the line can say where to drop, but the drop area stays), during the tour's
/// sidebar step, or while hovered at rest between the workspace title and the hairline (with a trailing hover tooltip
/// explaining what locking does). The list's own drop outline (`PageDropOutline`) in Main's colour, one line with a
/// lock, lit while the page is on it or on the hairline under it: the page lands at the Locked section's end, locked
/// (`SidebarDropTarget.lockedSection`).
struct LockDropAreaView: View {
  static let tip = "Locked pages stay open above this line. Done and Clear leave them."
  let isTargeted: Bool
  /// The tour's sidebar step: it says what the part is for (`EmptyAreaCopy.locked`), on as many lines as that takes.
  var explains = false
  /// Hovering the space between the workspace title and divider reveals this row and its trailing tooltip.
  var showsTooltip = false
  @Environment(Palette.self) private var palette
  /// In a swipe's preview (`WorkspaceColumnPreview`): no Tips anchor, and its own test id, apart from the list's.
  @Environment(\.sidebarPreview) private var preview

  /// One line of text in the outline, with the drop areas' room above and below it in the row; explaining, as tall as
  /// its words need.
  static func height(width: CGFloat, explains: Bool = false) -> CGFloat {
    guard explains else { return 40 + 2 * EmptyTabsDropAreaView.verticalInset }
    let text = EmptyAreaCopy.locked as NSString
    let h = text.boundingRect(with: NSSize(width: max(100, width - 36 - 17), height: 200), options: [.usesLineFragmentOrigin],
                              attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).height
    return ceil(h) + 24 + 2 * EmptyTabsDropAreaView.verticalInset
  }

  var body: some View {
    let color = palette.accent
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: "lock.fill").font(.system(size: 11, weight: .semibold))
      if explains {
        Text(EmptyAreaCopy.locked).font(.system(.body).weight(.medium)).multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Text("Drop here to lock").font(.system(.body).weight(.medium)).lineLimit(1)
      }
    }
    .padding(.horizontal, explains ? 18 : 0)
    .foregroundColor(color.highlighted(.mild))
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(PageDropOutline(color: color, isLit: isTargeted))
    .e2eFrame(preview ? "sidebar.lockDropArea.preview" : "sidebar.lockDropArea")
    .hintAnchor(.sidebarLocked, when: !preview)
    .padding(.vertical, EmptyTabsDropAreaView.verticalInset)
    .dewToolTip(showsTooltip ? [DewToolTip(Self.tip)] : [], side: .trailing, externalHover: preview ? nil : showsTooltip,
                showOnAppear: !preview)
    .dewToolTipLane()
    .accessibilityHidden(true)
  }
}

/// The list's "Drop here to lock" row, shown on drag, in the tour, or when revealed on hover above the hairline.
struct LockDropAreaCell: View {
  var workspace: Workspace? = nil
  @Environment(AppState.self) private var app
  var body: some View {
    let dragging = app.sidebar.tabDrag != nil
    let showsSections = (workspace ?? app.currentWorkspace)?.liveState.showsSections == true
    let hovered = !dragging && !showsSections && app.sidebar.hoveringLockDropTooltip && !app.workspaceRow.coversActionsRow
    LockDropAreaView(isTargeted: app.sidebar.tabDrag?.hoveredTarget == .lockedSection,
                     explains: !dragging && showsSections && !HintLook.sidebarOneAtATime,
                     showsTooltip: hovered)
  }
}

/// "New Page" / "New Side Page" (`CreatePageButton`, TabRow.swift): opacity 0.8 → 1 on hover, hover bg icon@0.1, r10,
/// easeInOut 0.2. The first row of its pages, right under the workspace's hairline in Main, and it's always there: a
/// New Page opens right under it, and a fresh one already there is the one it shows. Next to a Side section Main's
/// reads "New Main Page": the buttons are the sections' labels. While a page is dragged it stays, as the top of its
/// list to drop on; lit when it is the target with no page there to show a slot by. `section == nil` was the empty
/// workspace's button (not made any more).
struct CreatePageButtonView: View {
  let section: TabListSection?
  /// The workspace whose list it's in when that isn't the one shown (a swipe's neighbour preview): its label is that
  /// workspace's.
  var workspace: Workspace? = nil
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var hovering = false

  private var inSide: Bool { section == .side }

  /// "New Page", or with a Side section "New Main Page" / "New Side Page".
  static func title(for section: TabListSection?, hasSidePages: Bool) -> String {
    if section == .side { return "New Side Page" }
    return hasSidePages && section == .main ? "New Main Page" : "New Page"
  }

  var body: some View {
    let workspace = self.workspace ?? app.currentWorkspace
    // With Classic sidebar on, as before the Locked section: "New Page" / "New Side Page", hidden while its list holds a
    // fresh New Page, and out of sight while a page is dragged.
    let classicSidebar = !app.preferences.lockedSectionEnabled
    let title = Self.title(for: section, hasSidePages: !classicSidebar && workspace?.secondaryTabs.isEmpty == false)
    if classicSidebar, workspace?.holdsFreshNewPage(inSide: inSide) == true { EmptyView() } else { button(title: title, classicSidebar: classicSidebar) }
  }

  @ViewBuilder
  private func button(title: String, classicSidebar: Bool) -> some View {
    let drag = app.sidebar.tabDrag
    // The target with no slot to show (its list has no other page): the button itself is where the page goes.
    let lit = section.map { drag?.hoveredTarget == .createPage($0) && drag?.draggedPosition == nil } ?? false
    let iconColor = hovering || lit ? (inSide ? palette.accentAlt : palette.accent) : Color.secondary
    VStack {
      Button {
        app.actions.newPage(inSide: inSide)
      } label: {
        HStack(spacing: 10) {
          Image(systemName: "plus")
            .font(.title3.weight(.medium))
            .frame(width: 15)
            .foregroundColor(iconColor)
          Text(title)
            .foregroundColor(.secondary)
            // One line, like the page titles: at the narrowest sidebar "New Side Page" wrapped onto two.
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer()
        }
        .padding(.leading, Metrics.tabContentInset)
        .frame(height: Metrics.tabPillHeight)
        .contentShape(Rectangle())
        // Quiet until hovered, but readable: 0.4 of secondary was pale grey on white (about 1.5:1).
        .opacity(hovering || lit ? 1 : 0.8)
        .background(iconColor.opacity(hovering || lit ? 0.1 : 0))
        .smoothCornerRadius(10)
      }
      .buttonStyle(.dewPlain)
      // No key, no "or just use" (New page in the side has none; ⇧⌘T reopens a page).
      .dewToolTip(app.keycaps(inSide ? .newPageInSide : .newPage).isEmpty ? []
                       : [DewToolTip("or just use", shortcut: app.keycaps(inSide ? .newPageInSide : .newPage))],
                  side: .trailing)
      .dewToolTipLane()
      // Pointer action: none — the hover look
      .onHover { hovering = $0 && !app.sidebar.isDragging }
      .onChange(of: app.sidebar.isDragging) { _, dragging in if dragging { hovering = false } }
      .padding(.vertical, 2)
      .opacity(classicSidebar && app.sidebar.isDragging ? 0 : 1)
      .animationWrapper(.easeInOut(duration: 0.2), value: hovering)
      .animationWrapper(.easeInOut(duration: 0.12), value: lit)
      .accessibilityLabel(title)
      .accessibilityIdentifier(inSide ? "sidebar.newSidePage" : "sidebar.newPage")
    }
  }
}

/// Floating drag preview: the page's row card, with a stacked card and the count badge for
/// multi-drags, morphing into a mini-window mock outside the window. Drawing and geometry: DewCore `TabDragPreview`
/// / `TabDragPreviewLayout`; this view feeds it the session and animates the stack in one run loop after appearing.
struct TabDragPreviewView: View {
  @Environment(\.colorScheme) private var colorScheme
  let session: TabDragSession
  let width: CGFloat
  @Environment(Palette.self) private var palette
  @State private var showStack = false

  var body: some View {
    let tab = session.draggingTab
    TabDragPreview(title: tab.titleForTabRow, rowWidth: width, count: session.selectedTabs.count,
                   isOutsideWindow: session.isOutsideWindow, showsStack: showStack) { size in
      TabFaviconView(tab: tab, size: size)
    }
    .environment(\.colorScheme, palette.preferredColorScheme ?? colorScheme)
    .onAppear { DispatchQueue.main.async { withAppAnimation(.interactiveSpring()) { showStack = true } } }
  }
}
