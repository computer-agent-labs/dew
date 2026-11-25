import AppKit
import DewCore
import Observation
import SwiftUI

/// One page row: 40 pt pitch (constant, a dragged sub-page's too), 36 pt pill (r10 continuous) that doubles as
/// the load-progress fill on the highlighted row, 25 pt icon slot, sub-page indent 30 with the L-dot indicator,
/// hover tint, ⋯ / lock after 0.3 s.
///
/// Inputs are computed by the list; everything else is read from observable models (fine-grained invalidation).
struct TabRowView: View {
  let tab: BrowserTab
  let section: TabListSection
  /// Rendered as a sub-page (override while dragging).
  let isSubTab: Bool
  /// This row is the dragged page's: an outline in place of the page.
  let isDragPlaceholder: Bool
  /// Lit: the page lands here (its slot); faint: its own place, kept while it has no slot.
  var isDragPlaceholderLit = true
  @Environment(AppState.self) private var app
  @Environment(\.animationPolicy) private var animationPolicy
  @Environment(Palette.self) private var palette
  @Environment(\.sidebarPreview) private var preview
  /// The page's title, address, favicon and load as its row shows them, once a frame at most (`RowShownFields`); nil
  /// with `DEW_ROW_UPDATES_EACH=1` and outside the list: the row reads the page itself.
  @Environment(\.sidebarRowShown) private var feedShown
  /// The window's current workspace as the list's cell last gave it (`RowCellCurrentWorkspace`): a cell waiting for reuse
  /// keeps the one it was shown with, so a switch doesn't draw its row again. Nil outside the list's cells and with
  /// `DEW_ROWS_AFTER_SWITCH_OLD=1`: the row reads the window's.
  @Environment(RowCellCurrentWorkspace.self) private var cellCurrent: RowCellCurrentWorkspace?

  /// The row has been hovered for 0.3 s: ⋯ and the lock show.
  @State private var isLongHovered = false
  @State private var longHoverTitle = false
  /// The pointer is on the ✓ (its own hover, only read while the row is hovered).
  @State private var hoveringDone = false
  @State private var hoverTask: Task<Void, Never>?
  @State private var titleHoverTask: Task<Void, Never>?
  @State private var renameText = ""
  /// The rename field holds Dew Agent's suggestion (the Dew Agent mark replaces the highlighter).
  @State private var renameWithDew = false
  /// Dew Agent's suggestion as it came: left as it is, a click away doesn't save it.
  @State private var dewAgentSuggestion = ""
  /// The mouse is down on the row. Its own gesture, as the button never reports a press: the drag gesture on its label
  /// takes the mouse down.
  @GestureState private var mouseDown = false
  /// The pill is pressed in like a key: it travels down into its shadow, flat, and comes back up on release. Held at
  /// least `minPress`, so a tap, its mouse up a few ms after its mouse down, shows it too.
  @State private var pressed = false
  @State private var pressStart = Date.distantPast
  /// The pill's keyboard stop as it was when this rename started; nil when not renaming (`pillButton`).
  @State private var keyboardStopAtRename: Bool?
  @State private var pressRelease: Task<Void, Never>?
  private static let minPress: TimeInterval = 0.09
  /// How far the key travels: onto its shadow's offset.
  private static let pressTravel = CGSize(width: 0.5, height: 1)

  private let leftIconWidth: CGFloat = Metrics.leftIconWidth
  private let tabPadding: CGFloat = Metrics.tabPadding

  private var workspace: Workspace? { tab.workspace }
  private var shown: RowShownFields? { feedShown?.tabID == tab.id ? feedShown : nil }
  /// Only the list's own row renames its page, as folders' and dividers' rows (`FolderRowView`). A workspace's column
  /// preview draws the same pages (`WorkspaceColumnPreview`: the swipe's, and the current workspace's own, parked
  /// hidden behind the real column): its rename field took the keys from the row's as it opened, so a double-click's
  /// rename closed at once, in every workspace the row keeps a preview of.
  private var isRenaming: Bool { !preview && app.sidebar.renamingTabID == tab.id }
  private var isSelectMode: Bool { workspace?.isSelectMode ?? false }
  private var isHighlighted: Bool { (tab.isPrimary && !appletOpen) || (tab.isSecondary && sideShown) }
  /// An applet is open over this (current) workspace's main page: that page shows no selection (the applet's tile does),
  /// and clicking it goes back to it.
  private var appletOpen: Bool { !preview && app.activeApplet != nil && inCurrentWorkspace }

  /// A swipe's preview shows its workspace as it will look once current (no applet open, its side page shown if it
  /// has one) without reading the window's switch state: otherwise every switch redrew all the neighbours' rows
  /// (a trace, 2026-11-08: about a third of the main thread's work after a switch).
  private var inCurrentWorkspace: Bool {
    if preview { return true }
    if let cellCurrent { return workspace?.id == cellCurrent.id }
    return workspace === app.currentWorkspace
  }
  private var sideShown: Bool { preview ? workspace?.secondaryTab != nil : app.splitScreenShowsSideTab }
  /// The page is the active one in this window's list (its own open applet: more windows).
  private var isActiveRow: Bool { tab.isActiveInTabList(appletOpen: appletOpen) }
  /// The list hands the hover to the row under the real pointer (`TabListController.reconcileHover`): a row holds no
  /// hover of its own, so it can't stay hovered after the pointer, or the page it showed, has gone.
  private var hovered: Bool { tab.liveState.sidebarHover != .none && !app.sidebar.isDragging }
  /// The left third of the pill: the select-box zone (the favicon turns into the grip).
  private var hoveringLeftHalf: Bool { hovered && tab.liveState.sidebarHover == .grip }
  /// The lock shows on a row hovered a moment (to lock it), and on a locked one: always where nothing else says it's
  /// locked (a page not yet in its place), but above a line (the Locked section, the Side section's locked pages) only
  /// with the pointer, at once: the place says they're locked, and every row there looks the same. The switch is read
  /// from the preferences too, which the row observes: a flip of Classic sidebar keeps the rows' cells
  /// (`RowUpdate.keep`), so the row draws again for it by itself (`LockedSection.isEnabled` is a plain static, and the
  /// same by then).
  private var showsLock: Bool {
    if isLongHovered && hovered { return true }
    guard tab.locked else { return false }
    return hovered || !app.preferences.lockedSectionEnabled || !LockedSection.contains(tab)
  }

  /// ✓ shows on a hovered row, unlocked and not being renamed; and, without the pointer, on the practice page the tour's
  /// Done step points at ("click its ✓": `HintSystem.tourDoneRow`).
  private var showsDone: Bool { (hovered || app.hints?.tourDoneRow == tab.id) && !tab.locked && !isRenaming }
  /// The pointer is on the ✓: the title strikes through, its sub-pages' too ("mark as done" preview).
  private var previewsDone: Bool { hoveringDone && showsDone }

  // MARK: Colours

  private func tabColor(opaqueAccent: Bool) -> Color {
    let magic = app.preferences.colorScheme == .magic
    // The pill over the Agents hub's frosted pictures: the picture's own colour (`Palette.frostedSelection`).
    let base = magic ? palette.frostedSelection ?? palette.accent : sidebarSectionColor(section, palette: palette)
    // Incognito's pill is neutral white (Ink glass); the sub-page indicator keeps the accent.
    let colored = opaqueAccent ? (magic ? palette.accent : base) : palette.neutralSelection?.page ?? base.opacity(0.25)
    let grey = palette.frameHighlight
    switch pill.fill {
    case .tint: return colored
    // Two thirds of the tint; Incognito's stays grey.
    case .hover: return palette.neutralSelection == nil ? base.opacity(0.25 * 2 / 3) : grey
    case .grey: return grey
    case .none: return grey.opacity(0)
    }
  }

  /// The pill's fill and emboss (`TabRowPill`): the selected page is embossed like an applet tile (2026-10-02).
  private var pill: TabRowPill {
    TabRowPill(tab: tab, inCurrentWorkspace: inCurrentWorkspace, appletOpen: !preview && app.activeApplet != nil,
               sideShown: sideShown, hovered: hovered, isDragPlaceholder: isDragPlaceholder)
  }

  private var showCaretIcon: Bool {
    // A page with a Dew Agent report shows its emoji; the caret only on hover.
    tab.collapseChildren && tab.liveState.pageReport == nil
      || (hovered || (shown?.isBlank ?? (tab.urlString == "about:blank")))
      && tab.childTabs.contains { !$0.liveState.pendingDeletion && $0.displayInSideView == tab.displayInSideView }
  }

  /// Clean up (Clear) is hovered and closes this page: its title strikes through. Only a row Clear would close reads the
  /// hover: the page's own lock and place first, so hovering Clear redraws those rows and leaves the locked ones alone
  /// (every row read it first, and all of them redrew on each hover in and out). A row that becomes a target (unlocked,
  /// moved under the line) redraws from those reads and then reads the hover.
  /// `DEW_CLEANUP_HOVER_ALL_ROWS=1` (or `true`, `yes`): every row reads it first, as before.
  /// Every row reads Classic sidebar's switch first, whatever its lock: whether Clear closes the page goes by it
  /// (`LockedSection.isEnabled`, a plain static), and its flip may keep the rows rather than make them again. An unlocked
  /// subpage of a locked page becomes a target with nothing of its own changed, and reads the hover from there.
  private var struckByCleanUp: Bool {
    _ = app.preferences.lockedSectionEnabled
    if Self.cleanUpHoverAllRows { return app.sidebar.hoveringCleanUp && LockedSection.isClearTarget(tab) }
    return LockedSection.isClearTarget(tab) && app.sidebar.hoveringCleanUp
  }
  static let cleanUpHoverAllRows: Bool = {
    let env = ProcessInfo.processInfo.environment["DEW_CLEANUP_HOVER_ALL_ROWS"]?.lowercased()
    return env == "1" || env == "true" || env == "yes"
  }()

  private var showGoBackToLockedURL: Bool { hovered && tab.canGoBackToLockedURL }
  private var showRenameNudge: Bool {
    hovered && longHoverTitle && isActiveRow && !tab.locked && !isRenaming && tab.overriddenTitle == nil
  }

  // MARK: Body

  var body: some View {
    let _ = TabRowCounters.noteRow(tab.id)
    if preview { previewBody } else { interactiveBody }
  }

  /// A swipe preview's row: the very same drawing (`label`: pill, icon, title, lock), with nothing to interact with —
  /// no button, gestures, menu, middle-click view, drag source, hover or rename handling (a preview of full interactive
  /// rows took ~45 ms to build in a Release build, once per switch).
  private var previewBody: some View {
    HStack(spacing: 0) {
      if isSubTab {
        SubTabIndicator(highlighted: isActiveRow, isHovered: false, color: tabColor(opaqueAccent: true))
          .frame(width: leftIconWidth)
          .padding(.leading, tabPadding)
      }
      label
    }
    .frame(height: Metrics.tabRowPitch, alignment: .leading)
  }

  private var interactiveBody: some View {
    let _ = SidebarRowRenderCounters.note(.row, tab.id)
    return ZStack(alignment: .leading) {
      HStack(spacing: 0) {
        if isSubTab {
          SubTabIndicator(highlighted: isActiveRow || (isDragPlaceholder && isDragPlaceholderLit), isHovered: hovered,
                          color: tabColor(opaqueAccent: true))
            .frame(width: leftIconWidth)
            .padding(.leading, tabPadding)
        }
        pillButton
        // Drawn moved, not laid out moved: the whole pill takes the press as one picture. An `.offset` hands the travel
        // to each piece of text to animate on its own, and the title, which never animates (`TabRowTitle`), jumped
        // while the pill and its "double-click to rename" line glided. Only `pressed` drives it; the indent, the width
        // and a recycled cell's new page move the pill as before.
        .modifier(TabRowPressOffset(offset: pressed ? Self.pressTravel : .zero).ignoredByLayout())
        // Pointer action: none — the press look
        .simultaneousGesture(DragGesture(minimumDistance: 0).updating($mouseDown) { _, down, _ in down = true })
        .onChange(of: mouseDown) { _, down in press(down) }
        // Pointer action: page-double-click
        .simultaneousGesture(TapGesture(count: 2).onEnded { startRename() })
        .opacity(isDragPlaceholder ? 0 : 1)
        // Pointer action: page-menu
        .contextMenu { TabRowMenuContent(tab: tab) }
        .overlay(MiddleClickView { [weak tab] in
          guard let tab else { return }
          app.markDoneByPointer([tab])
        })
        .accessibilityIdentifier("tabRow.\(tab.id.uuidString)")
      }
      if isDragPlaceholder {
        // Where the page lands: dashed like a section's drop area, lit, in its section's colour (2026-10-08); its
        // own place, faint, while it has no slot.
        PageDropOutline(color: sidebarSectionColor(section, palette: palette), isLit: isDragPlaceholderLit)
          .padding(.vertical, 2)
          .padding(.leading, isSubTab ? leftIconWidth + 6 : 0)
          .allowsHitTesting(false)
      }
    }
    .frame(height: Metrics.tabRowPitch)
    .dewToolTipLane()
    // Its title, lock and mini-window button keep a tooltip only while the list has the row under the pointer.
    .dewToolTipRowHovered(hovered)
    // Every way into rename (double-click, the context menu, commands) starts from the page's own custom title — empty
    // when it has none, so the title shows as the placeholder.
    .onChange(of: isRenaming) { _, renaming in
      keyboardStopAtRename = renaming ? FullKeyboardAccess.shared.isOn : nil
      renameWithDew = false
      guard renaming else { return }
      renameText = tab.overriddenTitle ?? ""
      // A page without a custom title gets Dew Agent's suggestion in the field.
      guard tab.overriddenTitle == nil else { return }
      AppExtras.sidebar?.suggestTitle(for: tab, app: app) { suggestion in
        guard isRenaming, renameText.isEmpty else { return }
        renameText = suggestion
        dewAgentSuggestion = suggestion
        renameWithDew = true
      }
    }
    // Deleting from Dew Agent's suggestion makes it the user's text.
    .onChange(of: renameText) { old, new in if renameWithDew && new.count < old.count { renameWithDew = false } }
    // A recycled table cell hands this view another page while keeping its @State (the list keeps row views across
    // pages for scroll / drag performance): drop the previous page's rename text, hover and press, and its ✓ preview.
    .onChange(of: tab.id) { old, _ in
      keyboardStopAtRename = isRenaming ? FullKeyboardAccess.shared.isOn : nil
      app.sidebar.hover.dropDonePreview(ofTabID: old)
      if app.sidebar.pageButtonHoverID == old { app.sidebar.pageButtonHoverID = nil }
      endHover()
      pressRelease?.cancel()
      pressed = false
      renameText = isRenaming ? (tab.overriddenTitle ?? "") : ""
    }
    // ⋯ and the lock after 0.3 s of hover; the page is part of the key, so a cell handed another page starts over.
    .onChange(of: LongHover(tabID: tab.id, hovered: hovered), initial: true) { _, now in
      hoverTask?.cancel()
      hoverTask = nil
      guard now.hovered else { endHover(); return }
      hoverTask = Task { @MainActor in
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
        isLongHovered = true
      }
    }
    // The sub-pages read their parent's preview: it follows this row's ✓ (from any change, and from the start).
    .onChange(of: DonePreview(tabID: tab.id, on: previewsDone), initial: true) { _, preview in
      app.sidebar.hover.setDonePreview(preview.on, for: tab)
    }
  }

  /// The pill's button. Clicked, it runs `click`; VoiceOver's press too (it stays a `Button`). Its style triggers on a
  /// tap and keeps no press state of its own (`PillTapButtonStyle`): the row draws its press itself (`pressed`), so
  /// `ButtonStyle`'s press tracking was never seen, and it was about a quarter of each row's layout in a workspace
  /// switch's frame. While keyboard navigation is on, the pill is the `ButtonStyle` button, as before: Tab stops on it,
  /// with its focus ring, and Space presses it (`FullKeyboardAccess`). During a rename the pill stays the one it was when
  /// the rename started (`keyboardStopAtRename`): the setting changing then doesn't build the rename field again, and a
  /// rename's start or end never swaps the pill (a click that ends a rename isn't lost to it). `DEW_ROW_LAYOUT_OLD=1` (or
  /// an earlier switch of the lane): the `ButtonStyle` always, as before.
  @ViewBuilder
  private var pillButton: some View {
    if Self.pillPressTracking || (keyboardStopAtRename ?? FullKeyboardAccess.shared.isOn) {
      Button(action: click) { label.tabDragSource(tab) }
        .buttonStyle(PillButtonStyle())
    } else {
      Button(action: click) { label.tabDragSource(tab) }
        .buttonStyle(PillTapButtonStyle())
    }
  }

  /// The pill's button keeps `ButtonStyle`'s press tracking, as before (`pillButton`): `DEW_ROW_LAYOUT_OLD=1` or an
  /// earlier switch of the lane. Tests set it to draw both in one run; rows given a cell after that take it.
  static var pillPressTracking = SidebarDragFixes.rowLayoutOld
  /// Tests: how many pills each style drew (true: the `ButtonStyle`). nil (one check) unless a test sets it.
  static var pillStylesDrawn: [Bool: Int]?

  private struct LongHover: Equatable { var tabID: UUID; var hovered: Bool }
  private struct DonePreview: Equatable { var tabID: UUID; var on: Bool }

  /// The hover's local leftovers: the rename nudge's timer, the ✓'s own hover, ⋯ / lock (the long-hover timer is the
  /// `LongHover` change's).
  private func endHover() {
    titleHoverTask?.cancel()
    titleHoverTask = nil
    if longHoverTitle { longHoverTitle = false }
    if hoveringDone { hoveringDone = false }
    if isLongHovered { isLongHovered = false }
  }

  private var label: some View {
    ZStack(alignment: .leading) {
      background
      HStack(alignment: .center, spacing: 0) {
        HStack(spacing: tabPadding) {
          iconSlot.frame(width: leftIconWidth)
          if showGoBackToLockedURL && showCaretIcon && !isSelectMode && !isRenaming {
            BackToLockedURLButton(tab: tab)
              .transition(.offset(x: -10).combined(with: .opacity))
          }
          VStack(alignment: .leading, spacing: 0) {
            if isRenaming {
              SidebarTextField(placeholder: tab.renamePlaceholder, text: $renameText,
                               font: .systemFont(ofSize: 13), accent: NSColor(palette.accent),
                               onSubmit: commitRename, onCancel: cancelRename, onResign: resignRename, endsOnClickAway: true)
                .frame(height: 16)
            } else {
              TabRowTitle(tab: tab, isHighlighted: isHighlighted, hovered: hovered,
                          strikethrough: previewsDone || tab.parent?.liveState.sidebarDonePreview == true
                            || struckByCleanUp,
                          // The page's card shows its whole title (`PageHoverCardController`): no tooltip as well. A page on
                          // screen has no card, so it keeps its tooltip.
                          revealsTitle: !showRenameNudge
                            && !(app.preferences.pagePreviews && !app.runtime.visibleTabIDs.contains(tab.id)))
            }
            if showRenameNudge {
              Text("double-click to rename")
                .font(.caption)
                .foregroundColor(.primary.opacity(0.8))
                .colorMultiply(tab.displayInSideView ? palette.accentAlt : palette.accent)
                .transition(.opacity)
                .shimmering(active: true, animation: .linear(duration: 1.25).delay(0.25).repeatCount(4, autoreverses: true), loop: true)
            }
          }
          .clipped()
          .padding(.vertical, -tabPadding + (isSubTab ? 0.5 : 0))
          .animationWrapper(.interpolatingSpring(duration: 0.2, bounce: 0), value: showRenameNudge)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        // The nudge also needs the row's hover (`showRenameNudge`), whose end cancels this.
        .applyingIf(!preview) {
          // Pointer action: page-double-click
          $0.onHover { inside in
            titleHoverTask?.cancel()
            guard inside, !app.sidebar.isDragging else { longHoverTitle = false; return }
            titleHoverTask = Task { @MainActor in
              do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
              longHoverTitle = true
            }
          }
        }
        .animationWrapper(.interactiveSpring(), value: showGoBackToLockedURL && showCaretIcon && !isSelectMode && !isRenaming)
        actions
      }
      .padding(.horizontal, tabPadding)
      .padding(.vertical, tabPadding - (isSubTab ? 0.5 : 0))
    }
    .frame(height: Metrics.tabPillHeight)
    // The whole pill is the row's hover, like the old geometric `whenHovered` (the favicon, title and buttons over it
    // count too); the list works it out from the pointer (`SidebarHoverGeometry`, the pill's height and indent).
    .contentShape(Rectangle())
    .padding(.vertical, 2)
    .contentShape(Rectangle())
  }

  // MARK: Background (TabRowBackground.swift) — progress pill

  /// The selection's emboss is the whole pill's, not the progress fill's: it stays put while the page loads. Its shadow
  /// reaches past the pill's right edge, into the room the list leaves on its sides (`TabListContainerView.bleed`).
  /// The fill is full once the page's main content is in (`TabLiveState.displayedLoadProgress`).
  /// Pressed, the pill is flat (grey where it had no fill).
  ///
  /// The load's progress is read by the fill alone (`TabRowLoadFill`): a progress step redraws and springs that one
  /// shape, not the whole row or this closure. The row redraws when the fill starts or stops showing the load (the row
  /// highlighted or not), as before.
  /// `DEW_LOADING_SPRING_EVERY_TICK=1` (or `true`, `yes`): the row reads the progress itself and springs on every step,
  /// as before.
  private var background: some View {
    GeometryReader { proxy in
      let _ = TabRowCounters.noteBackground(tab.id)
      let color = pressed && pill.fill == .none ? palette.frameHighlight : tabColor(opaqueAccent: false)
      if Self.loadingSpringEveryTick {
        RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
          .fill(color)
          .frame(width: proxy.size.width * Self.acceleratedGrowth(isHighlighted && !tab.isNativePage ? tab.liveState.displayedLoadProgress : 1))
          .animationWrapper(.interactiveSpring(), value: tab.liveState.displayedLoadProgress)
          .allowsHitTesting(false)
      } else {
        TabRowLoadFill(tab: tab, showsProgress: isHighlighted && !tab.isNativePage, color: color, width: proxy.size.width)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous))
    .embossed(pill.isEmbossed && !pressed)
  }

  /// The key down at once, up on release once it has been down `minPress`.
  private func press(_ down: Bool) {
    pressRelease?.cancel()
    if down {
      pressStart = Date()
      withAnimation(Motion.scaled(.easeOut(duration: 0.06))) { pressed = true }
    } else {
      let wait = Self.minPress - Date().timeIntervalSince(pressStart)
      pressRelease = Task { @MainActor in
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        guard !Task.isCancelled else { return }
        withAnimation(Motion.scaled(.spring(response: 0.22, dampingFraction: 0.82))) { pressed = false }
      }
    }
  }

  /// `acceleratedGrowth`: (x² + 0.3) / 1.3 — starts at 23 %, reaches 100 % when loaded.
  static func acceleratedGrowth(_ x: CGFloat) -> CGFloat { (x * x + 0.3) / 1.3 }

  static let loadingSpringEveryTick: Bool = {
    let env = ProcessInfo.processInfo.environment["DEW_LOADING_SPRING_EVERY_TICK"]?.lowercased()
    return env == "1" || env == "true" || env == "yes"
  }()

  // MARK: Icon slot (tabIconView)

  @ViewBuilder
  private var iconSlot: some View {
    if isSelectMode {
      let selected = workspace?.liveState.selection.contains(tab) == true
      let parentSelected = tab.parent.map { workspace?.liveState.selection.contains($0) == true } ?? false
      Image(systemName: selected ? "xmark.square.fill" : "square")
        .font(.system(size: 13, weight: .bold))
        .foregroundColor(Color.primary.opacity(parentSelected ? 0.4 : 0.7))
        .frame(width: 15)
        .contentShape(Rectangle())
        .onTapGesture { app.actions.toggleSelection(tab) }
        .transition(.simplePivotY(reversed: true, policy: animationPolicy))
    } else if showCaretIcon {
      CollapseCaret(tab: tab)
        .pageRowButtonHover(tab, app: app)
    } else {
      TabRowIcon(tab: tab, isHighlighted: isHighlighted, showBackToLockedURL: showGoBackToLockedURL,
                 isRenaming: isRenaming, hoveringLeftHalf: hoveringLeftHalf, renameWithDew: renameWithDew)
    }
  }

  // MARK: Trailing actions (TabRowActions.swift)

  @ViewBuilder
  private var actions: some View {
    HStack(spacing: 0) {
      if !isRenaming {
        if isLongHovered && hovered {
          Menu {
            TabRowMenuContent(tab: tab)
          } label: {
            Image(systemName: "ellipsis")
          }
          // AppKit's pop-up button, which opens on a real click (a SwiftUI-drawn `.button`
          // menu here showed nothing). It's the dots' size: the rest of the box opens the same menu (`RowMenuArea`).
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .rotationEffect(.degrees(-90))
          .tabActionStyle(.icon)
          .overlay { RowMenuArea { TabRowMenuContent(tab: tab) } }
          .zIndex(2)
          .transition(.offset(x: 10).combined(with: .opacity))
          .accessibilityLabel("Page options")
          .accessibilityIdentifier("tabRow.options")
          .uiAnchor("tabRow.options.\(tab.id.uuidString)", when: isActiveRow || hovered)
        }
        if showsLock {
          // Quieter on rows that aren't active, but there: at 0.2 an unselected locked row's lock all but vanished.
          let opacity: Double = isActiveRow || hovered ? 1 : 0.5
          LockToggle(tab: tab)
            .uiAnchor("tabRow.lock.\(tab.id.uuidString)", when: isActiveRow || hovered)
            .zIndex(3)
            .opacity(opacity)
            .animationWrapper(.easeInOut(duration: 0.1), value: opacity)
            .transition(.offset(x: 10).combined(with: .opacity))
        }
        if showsDone {
          Button { app.markDoneByPointer([tab]); hoveringDone = false } label: { Image(systemName: "checkmark") }
            .buttonStyle(TabBindingButtonStyle(hovering: $hoveringDone))
            .dewToolTip([DewToolTip("Mark as done",
                                    shortcut: tab.displayInSideView ? app.keycaps(.doneSidePage) : app.keycaps(.doneMainPage))],
                        side: .trailing)
            // Gone under the pointer (locked, renamed, the hover moved on): no "exited" may come.
            .onDisappear { hoveringDone = false }
            .zIndex(4)
            .accessibilityLabel("Mark as done")
            .accessibilityIdentifier("tabRow.done")
            // The tour's Done step rings this ✓ itself.
            .hintAnchor(.practiceDoneButton, of: tab.id)
            .uiAnchor("tabRow.done.\(tab.id.uuidString)", when: isActiveRow || hovered)
        }
        if tab.liveState.isAudible || tab.liveState.isMuted {
          Button {
            app.runtime.browser(for: tab)?.setAudioMuted(!tab.liveState.isMuted)
          } label: {
            Image(systemName: tab.liveState.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
          }
          // In the label, so its whole box takes the click.
          .buttonStyle(.tabIcon)
          .accessibilityLabel(tab.liveState.isMuted ? "Unmute page" : "Mute page")
          .transition(.scale)
        }
        if tab.liveState.miniWindowID != nil {
          MiniWindowButton(tab: tab)
            .transition(.scale)
        }
      } else {
        let trimmed = renameText.trimmingCharacters(in: .whitespaces)
        SaveFromTextFieldButton(showCancelButton: (tab.overriddenTitle?.isEmpty != false && trimmed.isEmpty) || trimmed == tab.overriddenTitle,
                                action: commitRename)
      }
    }
    .animationWrapper(.interactiveSpring(), value: showsLock)
    .pageRowButtonHover(tab, app: app)
  }

  // MARK: Actions

  private func click() {
    // Tips: a click that brings another page to the front is a pointer switch (whichever branch below does it).
    let before = app.focusedTab?.id
    defer { app.noteSidebarClick(before: before) }
    // Pointer action: page-command-click
    if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
      app.actions.toggleSelection(tab)
      return
    }
    // ⇧-click: the pages from the last one picked to this one.
    // Pointer action: page-shift-click
    if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
      app.actions.extendSelection(to: tab)
      return
    }
    guard let workspace else { return }
    if let popup = app.runtime.popupHandle(for: tab) {
      app.actions.goToTab(tab)
      app.effects.presentPopup(popup, for: tab)
      return
    }
    // Agents: a thread's chat opens in the middle, one of its pages beside it.
    // An archived thread's chat clicked comes back to Chats (slice 4).
    if workspace.isAgents, app.actions.openInHub(tab, click: true) {
      app.refreshDisplayedTabs()
      return
    }
    // A page of another workspace than the window's goes to that workspace and page.
    let inPlace = workspace === app.currentWorkspace
    if tab.displayInSideView {
      if inPlace && workspace.secondaryTab === tab && app.rightPanel.sideViewType == .sideWebView && app.rightPanel.showing {
        if workspace.liveState.focusedOn == .secondary {
          withAppAnimation(.fastSnap) { app.rightPanel.toggleShowing() }
          app.refreshDisplayedTabs()
        } else {
          workspace.liveState.focusedOn = .secondary
          app.syncEngineVisibility()
        }
        return
      }
      app.rightPanel.sideViewType = .sideWebView
      app.actions.goToTab(tab)
      return
    }
    if tab.isPrimary && inPlace && !appletOpen {
      workspace.liveState.focusedOn = .primary
      app.syncEngineVisibility()
      return
    }
    app.actions.goToTab(tab)
  }

  private func startRename() {
    guard !isSelectMode else { return }
    renameText = tab.overriddenTitle ?? ""
    app.sidebar.renamingTabID = tab.id
  }

  private func commitRename() {
    app.actions.renameTab(tab, as: renameText.trimmingCharacters(in: .whitespaces))
    DispatchQueue.main.async { app.sidebar.renamingTabID = nil }
  }

  private func cancelRename() {
    renameText = tab.overriddenTitle ?? ""
    app.sidebar.renamingTabID = nil
  }

  /// Clicking away keeps what was typed, as Return does (like Arc); Esc has already ended it. Dew Agent's
  /// suggestion left untouched isn't saved: only Return takes it (typed onto, it's the user's). Nor is a name left as it
  /// was (`endRename`).
  private func resignRename() {
    guard isRenaming else { return }
    if !renameWithDew || renameText != dewAgentSuggestion {
      app.actions.endRename(tab, typed: renameText.trimmingCharacters(in: .whitespaces))
    }
    app.sidebar.renamingTabID = nil
  }
}

// MARK: - Pieces

/// The pill's press travel (`TabRowView.pressTravel`), animated here and applied to the drawn pill, so the title's
/// "never animate" guards can't make it jump.
nonisolated private struct TabRowPressOffset: GeometryEffect {
  var offset: CGSize

  var animatableData: AnimatablePair<CGFloat, CGFloat> {
    get { AnimatablePair(offset.width, offset.height) }
    set { offset = CGSize(width: newValue.first, height: newValue.second) }
  }

  func effectValue(size _: CGSize) -> ProjectionTransform {
    ProjectionTransform(CGAffineTransform(translationX: offset.width, y: offset.height))
  }
}

/// L-shaped dot glyph (TabRowSubTabIndicator.swift).
struct SubTabIndicator: View {
  let highlighted: Bool
  let isHovered: Bool
  let color: Color

  var body: some View {
    VStack(alignment: .center, spacing: 2) {
      dot.opacity(0)
      dot
      HStack(spacing: 2) {
        dot.opacity(0)
        dot.opacity(0)
        dot
        dot
        dot.opacity(highlighted ? 1 : 0)
      }
      dot.opacity(0)
      dot.opacity(0)
    }
    .foregroundColor(highlighted ? color : .primary)
    .opacity(highlighted || isHovered ? 1 : 0.35)
  }

  private var dot: some View { Circle().frame(width: 2, height: 2) }
}

/// A row's pill fill (`TabRowView.background`): full, or the load's progress on the highlighted row, gliding to each new
/// step with the same spring as before. The spring is keyed on the progress itself, shown or not, exactly as the row
/// keyed it: so selecting or leaving a loading page gets no spring of its own, as before. A step of a page loading in a
/// row that isn't highlighted redraws this one shape (full, so the spring has nothing to move), not its row.
private struct TabRowLoadFill: View {
  let tab: BrowserTab
  let showsProgress: Bool
  let color: Color
  let width: CGFloat

  var body: some View {
    let _ = TabRowCounters.noteFill(tab.id)
    let progress = tab.liveState.displayedLoadProgress
    RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
      .fill(color)
      .frame(width: width * TabRowView.acceleratedGrowth(showsProgress ? progress : 1))
      .animationWrapper(.interactiveSpring(), value: progress)
      .allowsHitTesting(false)
  }
}

/// How many times each page's row, its pill (the `background` closure: colour, pill, fill) and its fill worked out their
/// views (perf runs only, `UISidebarEmbossTests`). The closure counts apart: SwiftUI may redraw it without the row.
/// Off (nil, one check each) unless a run sets them.
@MainActor enum TabRowCounters {
  static var rows: [UUID: Int]?
  static var backgrounds: [UUID: Int]?
  static var fills: [UUID: Int]?
  static func noteRow(_ id: UUID) { if rows != nil { rows![id, default: 0] += 1 } }
  static func noteBackground(_ id: UUID) { if backgrounds != nil { backgrounds![id, default: 0] += 1 } }
  static func noteFill(_ id: UUID) { if fills != nil { fills![id, default: 0] += 1 } }
}

/// Favicon / grip / rename / back-to-locked icon (TabRowIcon.swift `Icon`).
struct TabRowIcon: View {
  let tab: BrowserTab
  let isHighlighted: Bool
  let showBackToLockedURL: Bool
  let isRenaming: Bool
  let hoveringLeftHalf: Bool
  var renameWithDew = false
  @Environment(AppState.self) private var app
  @Environment(\.animationPolicy) private var animationPolicy
  @Environment(Palette.self) private var palette
  /// The icon hasn't shown an image yet: its first insertion doesn't pivot in. Set by the favicon as its image first
  /// shows, in a box this view doesn't observe: setting it draws nothing again (as a plain state it re-ran this body and
  /// the favicon's, with nothing changed, in the image's own frame, on every row). The transition reads it whenever a
  /// branch change (rename, hover on the left half, back to the locked address) runs this body.
  @State private var firstLoad = FirstLoad()

  @MainActor final class FirstLoad {
    var value = true
  }
  @Environment(\.sidebarRowShown) private var feedShown

  private var showActive: Bool {
    let shown = feedShown?.tabID == tab.id ? feedShown : nil
    let notLoaded = shown?.notLoaded ?? (tab.liveState.loadState == .notLoaded)
    // An agent thread's icon carries its own state (`AgentThreadIcon`: gray at rest, the accent working or waiting).
    return !app.preferences.onlyColorLoadedTabIcons || isHighlighted || (!notLoaded && !(shown?.isNativePage ?? tab.isNativePage))
      || tab.dewPage == .agentThread
  }

  var body: some View {
    let _ = SidebarRowRenderCounters.note(.icon, tab.id)
    Group {
      if isRenaming && renameWithDew {
        DewImage.symbol(.dewAgentFilled)
          .font(.system(size: 13))
          .foregroundColor(palette.accent)
          .frame(width: 15)
      } else if isRenaming {
        Image(systemName: "highlighter")
          .font(.system(size: 13, weight: .bold))
          .foregroundColor(Color.primary.opacity(0.7))
          .frame(width: 15)
      } else if showBackToLockedURL {
        BackToLockedURLButton(tab: tab)
      } else if hoveringLeftHalf {
        VStack(spacing: 0) {
          Image(systemName: "ellipsis")
          Image(systemName: "ellipsis")
        }
        .rotationEffect(.degrees(-90))
        .opacity(0.4)
        .frame(width: 15)
        .frame(maxHeight: .infinity)
        .e2eFrame("tabRow.grip.\(tab.id.uuidString)")
      } else if let emoji = tab.liveState.pageReport?.emoji {
        // A page with a Dew Agent report shows the report's emoji.
        Text(verbatim: emoji).font(.system(size: 13)).frame(width: 15, height: 15)
      } else {
        TabFaviconView(tab: tab, size: Metrics.faviconSize, firstLoad: firstLoad, countsRenders: true, lit: isHighlighted)
      }
    }
    .transition(firstLoad.value ? .asymmetric(insertion: .identity, removal: .simplePivotY(reversed: isRenaming || hoveringLeftHalf, policy: animationPolicy))
                : .simplePivotY(reversed: isRenaming || hoveringLeftHalf, policy: animationPolicy))
    .dewPointerStyle(.grabIdle)
    .compositingGroup()
    .opacity(showActive ? 1 : 0.35)
    .saturation(showActive ? 1.1 : 0.2)
    // The body runs when `showActive` changes, so the check below is made as the fade would start (`UnseenRowFade`).
    .animationWrapper(UnseenRowFade.plays ? .easeInOut(duration: 0.5) : nil, value: showActive)
  }
}

/// A page row's icon greys over half a second when its page is freed (and colours again when it loads), with the
/// title's 0.1 s dim alongside. About 60 frames of SwiftUI work for each row, and pages are mostly freed while no one
/// looks: the 60 s suspension pass and the memory budget's relief run while Dew is hidden, minimised or covered. Then
/// the row takes its new look at once: with a Dew window on screen, or Dew in front, the fade plays as before.
/// `DEW_UNSEEN_ROW_FADE_OLD=1` (or `true`, `yes`): the fade always plays, as before.
@MainActor
enum UnseenRowFade {
  static let old = ["1", "true", "yes"].contains(ProcessInfo.processInfo.environment["DEW_UNSEEN_ROW_FADE_OLD"]?.lowercased() ?? "")
  /// Whether a row's fade plays now. It's left out only when Dew isn't the active app and no part of its windows is on
  /// screen (`NSApplication.occlusionState`: Dew hidden, every window minimised or covered, the display asleep).
  /// Active counts as seen: the occlusion answer comes a little after a ⌘-Tab, an unhide or an un-minimise, and the
  /// fade must not be lost then (so Dew left in front while the display sleeps still plays it: no saving, no change).
  /// E2E background mode (windows on another desktop, only `NSWindow`'s occlusion faked)
  /// plays it too, so its numbers stay those of a Dew on screen. Read in a body, not observed: no update of its own.
  static var plays: Bool {
    old || TestLaunch.isBackground || NSApplication.shared.isActive || NSApplication.shared.occlusionState.contains(.visible)
  }
}

/// `FaviconView`: 15 pt, r3.2; engine favicon first, then the favicon URL, then the site's icon from Google's service;
/// with none, the Dew mark (`DewMarkImage`), for Dew's own pages (`dew://`) and websites alike.
struct TabFaviconView: View {
  let tab: BrowserTab
  var size: CGFloat = 15
  var cornerRadius: CGFloat = 3.2
  /// A page row's (`TabRowIcon.firstLoad`): cleared as the image first shows.
  var firstLoad: TabRowIcon.FirstLoad?
  /// A page row's (`SidebarRowRenderCounters`).
  var countsRenders = false
  /// The open page's row, or the tab shown: an agent thread's icon takes the accent (`AgentThreadIcon`).
  var lit = false
  @Environment(\.faviconLoader) private var loader
  /// In a page row of the list: that page's fields as the row shows them (`RowShownFields`), else none.
  @Environment(\.sidebarRowShown) private var feedShown

  private var shown: RowShownFields? { feedShown?.tabID == tab.id ? feedShown : nil }
  private var url: URL? { if let shown { shown.url } else { tab.url } }

  /// The engine's favicon, else the page's favicon URL's (a `data:` URL, the disk cache, the network: shown at launch
  /// before the page loads), else Google's S2 service for the site
  /// (`FaviconLoader.rowImage`). A private page's row asks no server, Google or the site: the engine's image (kept in
  /// memory) or an icon already on this Mac, else the fallback.
  private var icon: FaviconLoader.RowIcon {
    if let shown {
      return loader.rowIcon(engineImage: shown.faviconImage, faviconURL: shown.faviconURL, pageURL: shown.url, isPrivate: shown.isPrivate)
    }
    return loader.rowIcon(engineImage: tab.liveState.faviconImage, faviconURL: tab.faviconURL, pageURL: tab.url, isPrivate: tab.isPrivatePage)
  }

  var body: some View {
    let _ = countsRenders ? SidebarRowRenderCounters.note(.favicon, tab.id) : ()
    if tab.liveState.takenByRaccoon {
      // Find the Raccoon: a raccoon has this page's tab, and left trash in its row (a look only, read here and in the title).
      Text(RaccoonTrash.bits(for: tab.id).first ?? "🍌").font(.system(size: size - 3)).frame(width: size, height: size)
    } else {
      let icon = icon
      if let image = icon.image {
        Image(nsImage: image)
          .resizable()
          .frame(width: size, height: size)
          .smoothCornerRadius(cornerRadius)
          // A black (or white) see-through icon on a surface of its own lightness gets a faint plate.
          .modifier(FaviconPlate(image: image, cornerRadius: cornerRadius))
          .onAppear { firstLoad?.value = false }
      } else if icon == .loading {
        FaviconPlaceholder(size: size)
      } else {
        // No icon of its own (one of Dew's pages, or a website without one): the Dew mark.
        DewMarkImage(size: size)
      }
    }
  }
}

/// Title (TabRowTitle.swift): report/override/search-terms/title; italics, colours, hover brightness, collapsed
/// "(N pages)" suffix (12 pt secondary), strikethrough.
struct TabRowTitle: View {
  let tab: BrowserTab
  let isHighlighted: Bool
  let hovered: Bool
  let strikethrough: Bool
  /// The title's tooltip may show (`dewToolTipReveal`).
  var revealsTitle = true
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.animationPolicy) private var animationPolicy
  @Environment(AppState.self) private var app
  @Environment(\.sidebarRowShown) private var feedShown

  var body: some View {
    let _ = SidebarRowRenderCounters.note(.title, tab.id)
    let _ = SidebarCellCounters.noteTitle(tab.id, struck: strikethrough)
    // The row's fields as last taken (`RowShownFields`), unless the page's own name changed since: a rename shows at
    // once, as before, and the next frame's reading has it too.
    let shown = feedShown?.tabID == tab.id && feedShown?.overriddenTitle == tab.overriddenTitle ? feedShown : nil
    let loaded = shown.map { $0.isNativePage || !$0.notLoaded } ?? (tab.isNativePage || tab.liveState.loadState != .notLoaded)
    let rowTitle = shown?.title ?? tab.titleForTabRow
    let isNewPage = shown?.isNewPage ?? tab.isNewPage
    let fade = animationPolicy(UnseenRowFade.plays ? .easeInOut(duration: 0.1) : nil)
    // An archived thread's row quieter than a live one's: you can tell where it lives.
    let archivedThread = tab.dewPage == .agentThread && app.library.agentThread(tab: tab.id)?.archivedAt != nil
    let dim = (loaded && !isHighlighted ? 0.7 : 1.0) * (archivedThread ? 0.6 : 1.0)
    let children = tab.collapseChildren
      ? tab.childTabs.filter { !$0.liveState.pendingDeletion && $0.displayInSideView == tab.displayInSideView }.count : 0
    // Find the Raccoon: a raccoon has this page's tab: trash where its name was. The row still opens its page on a click,
    // and its tooltip keeps the page's name.
    let title = tab.liveState.takenByRaccoon ? RaccoonTrash.bits(for: tab.id).dropFirst().joined(separator: "  ")
      : tab.liveState.pageReport?.title ?? rowTitle   // the report's title
    // A thread's chat in Agents: "Dew Agent · " quiet before its words; on its folder's card, "Chat"
    // (the folder's row has the name, and the thread's marks).
    let thread = tab.dewPage == .agentThread ? app.library.agentThread(tab: tab.id) : nil
    let onCard = thread?.folderID.flatMap { id in tab.workspace?.folder(withID: id) } != nil
    let shownTitle = onCard ? "Chat" : title
    HStack {
      (onCard ? Text("Chat") : Text(AgentThreadTitle.shown(title, agentName: thread?.agentName)))
        .truncationMode(.tail)
        .transaction { $0.animation = nil }
        .animation(fade) { $0.opacity(dim) }
        .animatedStrikethrough(strikethrough, color: .secondary)
        // On the title's own text (its width is the title's alone): the page's title while the row cuts it off or shows
        // another name; not next to the "double-click to rename" nudge (two hints at once).
        .dewToolTipReveal(revealsTitle ? shown?.fullTitle ?? tab.title ?? tab.urlString : "", shown: shownTitle,
                          side: .trailing)
      Text(tab.collapseChildren ? "(\(children) page\(children == 1 ? "" : "s"))" : "")
        .truncationMode(.tail)
        .transaction { $0.animation = nil }
        .animation(fade) { $0.opacity(dim) }
        // Quieter than the title (sidebar polish, 2026-10-30).
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .layoutPriority(1)
        .padding(.leading, -3)
    }
    .padding(.trailing, 5)
    // The text itself never animates; only its fade and hover brightness do. A recycled table cell hands the row
    // another page, and the row's next animated update (its hover, the ✓ coming in) reached the title before the new
    // page's text was drawn: the old page's letters morphed into the new one's (scrolling fast scrambled the titles).
    .contentTransition(.identity)
    .transaction { $0.animation = nil }
    .foregroundColor(loaded ? .primary : .secondary)
    .animation(fade) { $0.brightness(!isHighlighted && hovered ? (colorScheme == .dark ? 0.2 : -0.2) : 0) }
    .font(!tab.locked && isNewPage ? .body.italic() : .body)
    .lineLimit(1)
    // One sweep over a title Dew Agent just gave the page.
    .shimmering(active: tab.liveState.dewAgentNameShimmer,
                animation: .easeInOut(duration: 1).delay(0.1).repeatCount(1, autoreverses: false))
    .padding(.trailing, 2)
  }
}

/// Collapse/expand caret (`CollapseSubtabIcon`).
struct CollapseCaret: View {
  let tab: BrowserTab
  @Environment(AppState.self) private var app
  @State private var hovering = false

  var body: some View {
    Button { app.actions.toggleCollapse(tab) } label: {
      Image(systemName: "arrowtriangle.right.fill")
        .scaleEffect(x: 0.5, y: 1)
        .rotationEffect(.degrees(tab.collapseChildren ? 0 : 90))
    }
    .buttonStyle(TabBindingButtonStyle(hovering: $hovering))
    .animationWrapper(.interactiveSpring(), value: tab.collapseChildren)
    .dewPointerStyle(.link)
    .accessibilityLabel(tab.collapseChildren ? "Show sub-pages" : "Hide sub-pages")
  }
}

/// "Go back to locked page" (`BackToLockedUrlIcon`).
struct BackToLockedURLButton: View {
  let tab: BrowserTab
  @Environment(AppState.self) private var app
  @State private var hovering = false

  var body: some View {
    Button {
      if let url = app.actions.resetToLockedURL(tab) { app.runtime.navigate(tab, to: url) }
      hovering = false
    } label: { Image(systemName: "arrow.left") }
      .buttonStyle(TabBindingButtonStyle(hovering: $hovering))
      .dewToolTip([DewToolTip("Go back to locked page",
                              shortcut: tab.displayInSideView ? app.keycaps(.goBackToSideLockedUrl) : app.keycaps(.goBackToMainLockedUrl))],
                  side: .trailing)
      .accessibilityLabel("Go back to locked page")
      // In the icon slot or after it: either way the page's card makes way for its tooltip.
      .pageRowButtonHover(tab, app: app)
  }
}

/// Lock toggle (`LockIcon` + `LockToggleStyle`): outline ↔ filled lock with a Y flip.
struct LockToggle: View {
  let tab: BrowserTab
  @Environment(AppState.self) private var app
  @State private var hovered = false

  var body: some View {
    let isOn = tab.locked
    let looksClosed = hovered || isOn
    let fillOpacity: Double = isOn ? (hovered ? 0.6 : 1) : (hovered ? 0.4 : 0)
    Button {
      hovered = false
      app.actions.toggleLock(tab)
    } label: {
      ZStack {
        Image(systemName: looksClosed ? "lock.fill" : "lock.open.fill").opacity(fillOpacity)
        Image(systemName: looksClosed ? "lock" : "lock.open").opacity(1 - fillOpacity)
      }
      .offset(x: looksClosed ? 0 : 1.5)
      .padding(.leading, looksClosed ? 0 : 2)
      .rotation3DEffect(.degrees((looksClosed ? -180 : 0) - (isOn ? 0 : 180)), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
      .animationWrapper(.easeInOut(duration: 0.3), value: isOn)
      .animationWrapper(.easeInOut(duration: isOn ? 0.1 : 0.3), value: hovered)
      .tabActionStyle(.icon, hovering: $hovered)
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .dewToolTip([DewToolTip(tab.locked ? "Unlock page" : "Lock page")], side: .trailing)
    .accessibilityLabel(tab.locked ? "Unlock page" : "Lock page")
    .accessibilityIdentifier("tabRow.lock")
  }
}

/// Mini-window indicator (`MiniWindowIcon`): pip ↔ pip.exit, click returns the page to the main window.
struct MiniWindowButton: View {
  let tab: BrowserTab
  @Environment(AppState.self) private var app
  @State private var hovering = false

  var body: some View {
    Button { app.effects.returnFromMiniWindow(tab) } label: {
      Image(systemName: hovering ? "pip.exit" : "pip").scaleEffect(x: -1)
    }
    .buttonStyle(TabBindingButtonStyle(hovering: $hovering))
    .dewToolTip([DewToolTip("Back to the main window",
                            shortcut: tab.displayInSideView ? app.keycaps(.toggleSidePagePopOut) : app.keycaps(.toggleMainPagePopOut))],
                side: .trailing)
    .accessibilityLabel("Back to the main window")
  }
}

/// The page row's button: just its label (the row draws its own press, `TabRowView.pressed`). With keyboard navigation
/// on, or `DEW_ROW_LAYOUT_OLD=1` (`TabRowView.pillButton`).
private struct PillButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    let _ = TabRowView.pillStylesDrawn?[true, default: 0] += 1
    return configuration.label.dewButtonPointer()
  }
}

/// The page row's button: its label, triggered on the mouse up of a press that never moved 10 pt, as the `ButtonStyle`'s
/// click was (a click that moves a few points still counts; past 10 pt it's the label's page drag,
/// `TabDragSourceModifier`, and stays no click even if it comes back). It's the label's own gesture, not a simultaneous
/// one, so the controls inside the label (✓, lock, mute, the caret, the select box) take their own presses. A click
/// into an inactive window counts too, as it did. No press state, pressable gesture or focus ring of SwiftUI's button
/// behaviour, which a `ButtonStyle` brings and the row never showed (`TabRowView.pillButton`).
private struct PillTapButtonStyle: PrimitiveButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    let _ = TabRowView.pillStylesDrawn?[false, default: 0] += 1
    return PillClick(configuration: configuration).dewButtonPointer()
  }
}

/// `PillTapButtonStyle`'s press: one drag gesture from the mouse down, triggering on its mouse up unless it went 10 pt.
private struct PillClick: View {
  let configuration: PrimitiveButtonStyleConfiguration
  /// This press went 10 pt from where it started: it stays no click, even back where it started. SwiftUI puts it back
  /// when the press ends or is cancelled (the label's page drag takes the press at 10 pt), so no press leaves it set.
  @GestureState private var wentFar = false

  var body: some View {
    configuration.label
      // Pointer action: none — the pill button's own press (its click is the row's `Button`)
      .gesture(DragGesture(minimumDistance: 0)
        .updating($wentFar) { value, wentFar, _ in
          if !wentFar, hypot(value.translation.width, value.translation.height) >= 10 { wentFar = true }
        }
        .onEnded { value in
          if !wentFar, hypot(value.translation.width, value.translation.height) < 10 { configuration.trigger() }
        })
      .allowsWindowActivationEvents(true)
  }
}

// MARK: - The fields a page's loads change, as its row shows them

/// What a page's row shows of the fields its loads change: its title, address, favicon and whether it's loaded.
/// Read from the page when the list gives the row its cell, and then once per display frame at
/// most, as the page changes (`SidebarRowFeed`): a page sending its address, title, favicon and load start in four run
/// loop turns of one frame draws its row once, with what it sent last. Each field is set only when it changed, so only
/// what reads it draws again. A row not in the list's tables isn't read at all until it's shown again.
/// `DEW_ROW_UPDATES_EACH=1` (or an earlier switch of the lane): none, the rows read their pages as before.
@MainActor @Observable
final class RowShownFields {
  /// The page's fields, as read at once (`init(_:)` under the feed's observation).
  struct Values: Equatable {
    var title: String
    var fullTitle: String
    var overriddenTitle: String?
    var url: URL?
    var isNativePage: Bool
    var isNewPage: Bool
    var isBlank: Bool
    var faviconURL: URL?
    var faviconImage: NSImage?
    var notLoaded: Bool
    var isPrivate: Bool

    @MainActor init(_ tab: BrowserTab) {
      title = tab.titleForTabRow
      fullTitle = tab.title ?? tab.urlString
      overriddenTitle = tab.overriddenTitle
      url = tab.url
      isNativePage = tab.isNativePage
      isNewPage = tab.isNewPage
      isBlank = tab.urlString == "about:blank"
      faviconURL = tab.faviconURL
      faviconImage = tab.liveState.faviconImage
      notLoaded = tab.liveState.loadState == .notLoaded
      isPrivate = tab.isPrivatePage
    }

    /// The fields that differ from `other`'s (tests).
    func differences(from other: Values) -> [String] {
      var out: [String] = []
      if title != other.title { out.append("title") }
      if fullTitle != other.fullTitle { out.append("full title") }
      if overriddenTitle != other.overriddenTitle { out.append("own name") }
      if url != other.url { out.append("address") }
      if isNativePage != other.isNativePage || isNewPage != other.isNewPage || isBlank != other.isBlank { out.append("kind") }
      if faviconURL != other.faviconURL { out.append("favicon address") }
      if faviconImage !== other.faviconImage { out.append("favicon") }
      if notLoaded != other.notLoaded { out.append("loaded") }
      if isPrivate != other.isPrivate { out.append("private") }
      return out
    }
  }

  @ObservationIgnored let tabID: UUID
  @ObservationIgnored private(set) weak var tab: BrowserTab?
  /// The values last taken.
  @ObservationIgnored private(set) var taken: Values

  private(set) var title: String
  private(set) var fullTitle: String
  private(set) var overriddenTitle: String?
  private(set) var url: URL?
  private(set) var isNativePage: Bool
  private(set) var isNewPage: Bool
  private(set) var isBlank: Bool
  private(set) var faviconURL: URL?
  private(set) var faviconImage: NSImage?
  private(set) var notLoaded: Bool
  private(set) var isPrivate: Bool

  init(_ tab: BrowserTab, _ v: Values) {
    tabID = tab.id
    self.tab = tab
    taken = v
    title = v.title
    fullTitle = v.fullTitle
    overriddenTitle = v.overriddenTitle
    url = v.url
    isNativePage = v.isNativePage
    isNewPage = v.isNewPage
    isBlank = v.isBlank
    faviconURL = v.faviconURL
    faviconImage = v.faviconImage
    notLoaded = v.notLoaded
    isPrivate = v.isPrivate
  }

  /// Takes the page's fields as read now: only those that changed are set (only what reads them draws again). Whether
  /// any did.
  @discardableResult
  func take(_ v: Values) -> Bool {
    guard v != taken else { return false }
    taken = v
    if title != v.title { title = v.title }
    if fullTitle != v.fullTitle { fullTitle = v.fullTitle }
    if overriddenTitle != v.overriddenTitle { overriddenTitle = v.overriddenTitle }
    if url != v.url { url = v.url }
    if isNativePage != v.isNativePage { isNativePage = v.isNativePage }
    if isNewPage != v.isNewPage { isNewPage = v.isNewPage }
    if isBlank != v.isBlank { isBlank = v.isBlank }
    if faviconURL != v.faviconURL { faviconURL = v.faviconURL }
    if faviconImage !== v.faviconImage { faviconImage = v.faviconImage }
    if notLoaded != v.notLoaded { notLoaded = v.notLoaded }
    if isPrivate != v.isPrivate { isPrivate = v.isPrivate }
    return true
  }
}

extension EnvironmentValues {
  /// A page row's `RowShownFields` (`TabListController.configure`); nil outside the list's page rows, and with
  /// `DEW_ROW_UPDATES_EACH=1`. Readers check its `tabID`: a view of another page inside the row reads its own page.
  @Entry var sidebarRowShown: RowShownFields?
}

/// How often each page row, its title and its favicon worked out their views, by display frame (`UISidebarRowUpdateTests`).
/// Off (nil rate, one check each) unless a run starts it.
@MainActor enum SidebarRowRenderCounters {
  enum Part: Hashable { case row, title, icon, favicon }
  private struct Key: Hashable { let id: UUID; let part: Part }
  private static var rate: Double?
  private static var last: [Key: (frame: Int, count: Int)] = [:]
  /// Renders since `start`, by part.
  private(set) static var renders: [Part: Int] = [:]
  /// The most renders one row's part had in one display frame (frames counted at the display's rate from
  /// `CACurrentMediaTime`, so a frame here may straddle two of the display's by its phase), by part.
  private(set) static var mostInOneFrame: [Part: Int] = [:]
  /// Row bodies since `start`, by page.
  private(set) static var rowsByPage: [UUID: Int] = [:]

  static func start(frameRate: Double) {
    rate = max(1, frameRate)
    last = [:]
    renders = [:]
    mostInOneFrame = [:]
    rowsByPage = [:]
  }

  static func stop() { rate = nil }

  static func note(_ part: Part, _ id: UUID) {
    guard let rate else { return }
    renders[part, default: 0] += 1
    if part == .row { rowsByPage[id, default: 0] += 1 }
    let frame = Int(CACurrentMediaTime() * rate)
    let key = Key(id: id, part: part)
    let count = last[key].map { $0.frame == frame ? $0.count + 1 : 1 } ?? 1
    last[key] = (frame, count)
    if count > mostInOneFrame[part, default: 0] { mostInOneFrame[part] = count }
  }
}
