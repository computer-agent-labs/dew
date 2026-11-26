import AppKit
import DewCore
import SwiftUI

/// The command bar card: 60 pt header with the icon, filter /
/// tag chips, the 18 pt field with ghost completion and the modifier chips; then the sectioned list capped at 430 pt.
struct LazySearchView: View {
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.commandImageCache) private var imageCache
  private var theme: CommandTheme { CommandTheme(palette) }

  let model: LazySearchModel
  /// The presentation (`ModalCenter.modalID`) the bar shows for.
  var sessionID: UUID?
  /// Off-screen warm-up layout (`CommandSystem.warmUpLazySearchViews`): the field neither registers as the command
  /// bar's nor takes focus.
  var isWarmUp = false
  /// False while a kept card waits, hidden, for the next opening (`CommandModalLayer` keeps the browser window's bar
  /// between openings): its field gives up the keyboard and is hidden, and it follows nothing. Each opening brings a
  /// new `model` and `sessionID`; then everything else that belongs to one opening starts over (`startOver()`), so
  /// it opens as a new card would.
  var isShown = true
  @State private var highlight = HighlightState()
  /// The answer row's height as laid out (its credit open or not), for `snappedMaxHeight`: one answer at a time.
  @State private var answerHeights: [String: CGFloat] = [:]
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// Entering a mode by Tab: the bar presses in and springs back, as a button does (`BouncyButtonStyle`); into a site's
  /// search, a halo of the site's colour also ripples out round it, like a coloured shadow (`SiteSearchHalo`).
  @State private var modePressed = false
  @State private var modeBounce: Task<Void, Never>?
  @State private var ripple: (tint: Color, id: Int)?
  @State private var rippleProgress: CGFloat = 0
  @Environment(\.colorScheme) private var colorScheme
  /// The modal layer leaves the card's shadow to the card (`CommandModalLayer`, `lazySearchDrawsOwnShadow`).
  @Environment(\.lazySearchDrawsOwnShadow) private var ownShadowWanted
  /// Set by `LazySearchSideTipModifier` only while a contextual tip (Site Search / Hindsight) is eligible to show.
  @Environment(\.lazySearchTipTargetOptionID) private var tipTargetOptionID
  /// The place over the bar is the tour's line's (`CommandModalLayer`): no answer shows there meanwhile.
  @Environment(\.lazySearchAboveBarTaken) private var aboveBarTaken
  private var drawsOwnShadow: Bool { ownShadowWanted && LiquidGlass.isAvailable }

  static let maxContentHeight: CGFloat = 450

  // MARK: Colours

  /// Old `computeHighlightColor`: active modifier colour, else the row's (grey for non-colour rows, fig for split-screen
  /// twins, the favicon accent in Magic, else the palette accent).
  private func highlightColor(for option: LazySearchOption?) -> Color {
    let active = model.activeModifiers
    if active.contains(.side) { return theme.accentAlt }
    if active.contains(.here) { return theme.accentHereModifier }
    guard let option else { return .primary }
    guard option.colorOnHighlight else { return Color.secondary.opacity(0.5) }
    if option.shiftOption { return .accentSide }
    if theme.isMagic {
      return option.icon.imageURL.flatMap { imageCache?.accentColor(for: $0, offline: model.isPrivate) }?.monoChromeSafe ?? .primary
    }
    return theme.accent
  }

  /// The highlight's tint: none. A held or locked modifier shows in its chip's key, pressed in and tinted; the row
  /// keeps its one neutral pill. (2026-11-11 had the row take the modifier's tinted glass.)
  private var modifierTint: Color? { nil }

  // MARK: Body

  var body: some View {
    let options = model.flatOptions
    // A closed kept card reads nothing that changes outside its model (the keyboard's modifiers, a Magic accent): no
    // list, chips or footer (each opening makes them again) and no highlight colour.
    let selectedColor = isShown ? highlightColor(for: model.selectedOption) : .primary
    VStack(alignment: .leading, spacing: 0) {
      // (Closed, the card's parts left in it are hidden from VoiceOver one by one, never the card as a whole: a
      // `.accessibilityHidden(false)` round it would show what's hidden inside it, such as a chip that doesn't apply.)
      if model.isPrivate { IncognitoSearchBanner().accessibilityHidden(!isShown) }
      header(selectedColor: selectedColor, optionCount: options.count)
      // Made again at each opening: its rows' own state (hover, a shake) and its scroll position start over.
      if isShown { list.id(sessionID) }
      if isShown, model.filter == .history {
        let results = model.historyResultCount
        if !model.allMatchingHistoryFound || results > 0 {
          HStack(spacing: 12) {
            if !model.allMatchingHistoryFound {
              Button { model.incrementHistoryOptions() } label: { Text("View more…").foregroundColor(.secondary) }
                .buttonStyle(.dewPlain)
            }
            if results > 0 {
              HistoryRemoveResultsButton(count: results) { model.removeAllHistoryResults() }
            }
            Spacer()
          }
          // At the titles' inset, under the fade rather than on it.
          .padding(.leading, 24)
          .padding(.bottom, 12)
          .id(sessionID)
        }
      }
    }
    // Private browsing: icons only from this Mac (nothing typed or listed reaches a server).
    .environment(\.commandImagesOffline, model.isPrivate)
    // The whole panel, field and results as tall as they are: a guide's card keeps clear of it.
    .uiAnchor("commandBar.panel")
    .background(PanelGlass(rimInset: 1, reportsFrame: !drawsOwnShadow))
    // Light mode: a near-opaque fill under the glass, so the page behind doesn't show through as a seam.
    .background(colorScheme == .light ? Color(white: 0.957).opacity(0.94) : Color.clear)
    // Rows scrolled past the bottom drew under the rounded border: the keycaps of the row after the last visible one
    // showed below the panel (dogfood, 2026-11-06).
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    .panelOverlay(showOverlay: true, cornerRadius: 14)
    .e2eFrame("lazySearch.card")
    // An answer worked out on the Mac, over the bar (not in its layout: the bar stays where it is), 8 pt above it, as
    // tall as it is (its credit can open). Not while the tour's line has that place.
    // (Hung from a line of no height on the card's top edge: an alignment guide on the answer left it on the field,
    // measured, as it did the tour's line.)
    .overlay(alignment: .top) {
      if isShown, !aboveBarTaken, let answer = model.answerAboveBar {
        Color.clear
          .frame(height: 0)
          .overlay(alignment: .bottom) {
            LazySearchAnswerAboveBar(model: model, option: answer, wantsAccent: theme.isMagic)
              .fixedSize(horizontal: false, vertical: true)
              .padding(.bottom, 8)
          }
          .id(sessionID)
      }
    }
    // Behind the bar, outside it only: nothing shimmers in the bar itself.
    .background {
      if let ripple {
        SiteSearchHalo(tint: ripple.tint, progress: rippleProgress)
          .id(ripple.id)
          .allowsHitTesting(false)
      }
    }
    // Arc presses its bar in about 1.5 % and lets it spring back (its Site Search clip, a development Mac 2026-11).
    .scaleEffect(modePressed ? 0.985 : 1)
    // The glass's shadow round the card's own frame, where `glassPanelShadow` put it: the glass less its 1 pt rim inset,
    // r 13, behind the halo as it was. Its size comes from this frame, not from the glass's anchor read back through a
    // preference and a GeometryReader on every update (`CommandModalLayer` leaves `glassPanelShadow` off for this card).
    // Outside the press, as that shadow was: its rect follows the pressed card, its blur, radius and inset don't.
    .background {
      if drawsOwnShadow {
        PressedGlassPanelShadow(scale: modePressed ? 0.985 : 1, cornerRadius: 13)
          .e2eFrame("lazySearch.shadow")
          .padding(1)
      }
    }
    // Every Tab into a mode bounces the bar; a site's search also gets its colour's halo.
    .onChange(of: followed(model.modeEntryCount)) { old, new in
      guard Followed.changed(old, new) else { return }
      // (Not in ⌥⌘N's floating bar: its panel has only a little room round the bar, and would cut the halo off.)
      bounceIntoMode(haloTint: model.opensInMiniWindow ? nil : model.siteSearch.map { iconTint(siteIcon($0)) })
    }
    // Out of a site's search (⌫, its chip's ✕): its halo goes with it.
    .onChange(of: followed(model.siteSearch == nil)) { old, new in
      if Followed.changed(old, new), new.value == true { ripple = nil }
    }
    .onChange(of: followed(model.env.keyboard.modifierLockGestureCount)) { old, new in
      guard Followed.changed(old, new) else { return }
      model.applyLockGesture(model.env.keyboard.lastLockGestureModifiers)
    }
    .onChange(of: followed(model.openInSide)) { old, new in
      if Followed.changed(old, new) { model.recompute() }
    }
    // Rows follow the app while the bar is open: switching workspace re-reads what's open (it stayed as it was when the
    // bar opened).
    .onChange(of: followed(model.env.context.currentWorkspaceID)) { old, new in
      if Followed.changed(old, new) { model.refreshSnapshot() }
    }
    .onChange(of: followed(model.openHere)) { old, new in
      guard Followed.changed(old, new), let openHere = new.value else { return }
      model.env.modals.blurBackground = !openHere && model.env.context.primaryTab?.isNewPage == false
    }
    // A kept card opened again (or closed): what the last opening left in it goes.
    .onChange(of: isShown ? sessionID : nil) { _, _ in startOver() }
  }

  // MARK: Kept between openings

  /// A value the bar follows while it's shown, with the model it was read from. A kept card's next opening brings a new
  /// model (`CommandModalLayer`), whose values differ from the last one's without anything having changed: only a
  /// change within one model, while shown, counts. (Not read at all while hidden: a closed bar follows nothing.)
  private struct Followed<Value: Equatable>: Equatable {
    let model: ObjectIdentifier
    let value: Value?

    static func changed(_ old: Followed, _ new: Followed) -> Bool {
      old.model == new.model && old.value != nil && new.value != nil
    }
  }

  private func followed<Value: Equatable>(_ value: @autoclosure () -> Value) -> Followed<Value> {
    Followed(model: ObjectIdentifier(model), value: isShown ? value() : nil)
  }

  /// What one opening leaves in the card that its model doesn't hold: the Tab bounce and the site's halo, and the
  /// highlight's mouse state. (The model is new for each opening: the query, the highlighted row, the mode, filters
  /// and tags, the ghost completion and the modifier locks start over with it. The list and the header's chips are
  /// made again at each opening (none while closed, then `.id(sessionID)`): scroll position and rows' hover. The field
  /// resets itself: `NavigableTextField.isShown`.)
  private func startOver() {
    modeBounce?.cancel()
    modeBounce = nil
    var instant = Transaction()
    instant.disablesAnimations = true
    withTransaction(instant) {
      if modePressed { modePressed = false }
      if ripple != nil { ripple = nil }
      if rippleProgress != 0 { rippleProgress = 0 }
    }
    if highlight.index != 0 { highlight.index = 0 }
    highlight.byMouse = false
    // Closed: the next opening's rows say where the pointer is. Not as one opens: its rows can report the pointer in the
    // same update, before this runs.
    if !isShown { highlight.forgetPointerRow() }
    // The rows under a resting pointer don't take the highlight: the new model rested it as it built them
    // (`LazySearchModel.restingPointer`).
  }

  // MARK: Header

  private var headerIcon: some View {
    Group {
      // History shows its clock (`LazySearchFilter.icon`), not the magnifying glass (2026-11-02).
      // A mode's chip carries its icon: the field keeps the plain magnifier then.
      if showsModeChip {
        Image(systemName: "magnifyingglass").foregroundColor(.primary).font(.system(size: 20).weight(.medium))
      } else if isShown, let icon = model.headerIcon {
        // Rounded corners (r3 on the 20 pt box) for images only: clipping every header icon would cut wide symbols
        // (`folder.badge.minus` at 18 pt medium is about 25 pt wide).
        IconGlyph(icon: icon, font: .system(size: 18).weight(.medium), size: 20, imageCornerRadius: 3)
          .rotationEffect(.degrees(icon == .symbol("safari") ? -90 : 0))
      } else {
        Image(systemName: "magnifyingglass").foregroundColor(.primary).font(.system(size: 20).weight(.medium))
      }
    }
    .frame(width: 25, alignment: .leading)
    .padding(.leading, 4)
    .accessibilityHidden(!isShown)
  }

  private var showsModeChip: Bool {
    (model.filter != nil && model.filter != .ai) || model.omniboxExtension != nil || model.siteSearch != nil
  }

  /// A site's or an extension's colour, from its icon (the accent until it's read).
  private func iconTint(_ icon: IconSpec?) -> Color {
    icon?.imageURL.flatMap { imageCache?.accentColor(for: $0, offline: model.isPrivate) }?.monoChromeSafe ?? theme.accent
  }

  /// A site's icon for its chip: its favicon (a magnifying glass in private browsing).
  private func siteIcon(_ site: SiteSearch) -> IconSpec? {
    let page = URL(string: site.engine.searchURLTemplate.replacingOccurrences(of: "[searchTerms]", with: ""))
    return model.isPrivate ? .symbol("magnifyingglass") : page.map { .favicon(page: $0, fallback: "magnifyingglass") }
  }

  /// Tab into a mode (the bar pressed in and back up; a site's search also gets its colour's halo, outside the bar).
  /// The press is the button's own: in quickly, out on its bouncy spring.
  private func bounceIntoMode(haloTint: Color?) {
    guard !reduceMotion, !isWarmUp, isShown else { return }
    modeBounce?.cancel()
    modeBounce = Task { @MainActor in
      // Once the list has its new length on screen: "yt" lists many rows (your searches on YouTube) and Tab leaves
      // one, and a halo started in that same frame was lost in the jump (Bookface's showed,
      // YouTube's hardly). A main thread busy laying the new list out holds this back until it's drawn.
      await Task.yield()
      try? await Task.sleep(for: .milliseconds(50))
      guard !Task.isCancelled else { return }
      var haloID: Int?
      // (Unless the site's search was left in those 50 ms.)
      if let haloTint, model.siteSearch != nil {
        let id = (ripple?.id ?? 0) + 1
        haloID = id
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
          rippleProgress = 0
          ripple = (haloTint, id)
        }
        withAnimation(Motion.scaled(.timingCurve(0.2, 0.55, 0.35, 1, duration: 1.1))) { rippleProgress = 1 }
      }
      // In over a tenth of a second, as a key goes down (Arc's bar is in for about one frame of its clip), then out.
      withAnimation(Motion.scaled(.easeOut(duration: 0.1))) { modePressed = true }
      try? await Task.sleep(for: .seconds(Motion.duration(0.1)))
      // A newer entry took over: it presses and lets go itself, and its halo (or none) replaces this one's.
      guard !Task.isCancelled else { return }
      withAnimation(Motion.scaled(.spring(response: 0.2, dampingFraction: 0.3))) { modePressed = false }
      // The ripple's 1.1 s, at the app's length.
      try? await Task.sleep(for: .seconds(Motion.duration(1.1)))
      guard !Task.isCancelled else { return }
      if let haloID, ripple?.id == haloID { ripple = nil }
    }
  }

  /// The mode's chip: its name, icon and tint (the accent for Dew's own lists, the picked site's or
  /// agent's colour otherwise).
  private func modeChip(_ filter: LazySearchFilter) -> (name: String, icon: IconSpec?, tint: Color) {
    switch filter {
    case .agent(_, let name):
      let asset = LazySearchAgent.logoAsset(forName: name)
      return (name, asset.map { .asset($0) } ?? .symbol("cursorarrow.rays"), agentBrandColor(name) ?? theme.accent)
    case .askDew: return (filter.chipName, filter.icon, .accentSide)
    case .app(let id, let name):
      let icon: IconSpec? = AppScopes.app(id: id).map { .favicon(page: $0.url, fallback: "app") }
      return (name, icon, iconTint(icon))
    default: return (filter.chipName, filter.icon, theme.accent)
    }
  }

  @ViewBuilder private var prefixChips: some View {
    let filter = model.filter
    let showsFilter = filter != nil && filter != .ai
    if showsFilter || model.omniboxExtension != nil || model.siteSearch != nil {
      HStack(spacing: 10) {
        if showsFilter, let filter {
          let chip = modeChip(filter)
          ModeChip(name: chip.name, icon: chip.icon, tint: chip.tint) { model.filter = nil }
        }
        if let ext = model.omniboxExtension {
          let icon: IconSpec? = ext.iconURL.map { .image($0, fallback: "puzzlepiece.extension") }
          ModeChip(name: ext.name, icon: icon, tint: iconTint(icon)) { model.setOmniboxExtension(nil) }
        }
        if let site = model.siteSearch {
          let icon = siteIcon(site)
          ModeChip(name: site.name, icon: icon, tint: iconTint(icon)) { model.clearSiteSearch() }
        }
      }
    }
  }

  private func header(selectedColor: Color, optionCount: Int) -> some View {
    let ghost = model.ghostText
    // (It reads the held ⌘: not while closed.)
    let hint = isShown ? model.ghostHint(fullText: ghost.typed + ghost.completion) : nil
    // What Tab does from the one row it acts on ("Search Bookface"), shown at the end of the field.
    let tabHint = isShown ? model.tabTarget.map { model.tabHint(for: $0.mode) } : nil
    return HStack(spacing: 12) {
      headerIcon
      if isShown { prefixChips.id(sessionID) }
      HStack(spacing: 10) {
        NavigableTextField(
          isCommandBar: !isWarmUp,
          commandBarSession: sessionID,
          placeholder: model.placeholder,
          text: Binding(get: { model.searchText }, set: { model.searchText = $0 }),
          fontSize: 18,
          fontWeight: .regular,
          insertionColor: selectedColor,
          options: .init(
            numberOfOptions: optionCount,
            highlightedIndex: Binding(get: { model.highlightedIndex }, set: { model.highlightedIndex = $0 }),
            allowComplete: model.isGoToHighlighted,
            autoCompleteSuggestions: model.autoCompleteSuggestions,
            choose: { model.choose(at: $0) }),
          replaceSearchText: ghost.completion.isEmpty ? nil : { model.acceptGhostCompletion() },
          onEmptyDelete: { model.stepBack() },
          onSuggestionChange: { model.setAutocompleteSuggestion($0) },
          cancel: { model.env.modals.clickOut(keyboardShortcut: true) },
          onCommandDelete: { model.removeHighlightedHistory() },
          // (Only the answer shown: none while the tour's line has its place.)
          onCopyWhenNothingSelected: aboveBarTaken ? nil : { model.copyAnswerAboveBar() },
          onTab: { model.handleTab(backward: $0) },
          textRevision: model.textRevision,
          disabled: model.disabled,
          selectTextOnSubmit: true,
          autoFocus: !isWarmUp,
          isShown: isShown)
        .background(alignment: .leading) {
          Text("\(Text(verbatim: ghost.typed).foregroundColor(.clear))\(Text(verbatim: ghost.completion + (hint ?? "")).foregroundColor(Color.secondary.opacity(0.5)))")
            .font(.system(size: 18))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .allowsHitTesting(false)
            .accessibilityHidden(!isShown)
        }
        .clipped()
        .uiAnchor("commandBar.field")

        if isShown, model.isPickingHistory {
          HistoryPickBar(count: model.historyPicks.count, tint: theme.accent, remove: { model.removeHistoryPicks() },
                         cancel: { model.cancelHistoryPicks() })
            .padding(.trailing, 20)
            .id(sessionID)
        } else if isShown, !model.modifierChips.isEmpty || tabHint != nil {
          // ⌥ Replace / ⇧ Side Page in the field, as the bar always had them (the climb's footer of
          // key hints was one strip too many).
          // A chip that doesn't apply here (Replace in ⌘K and History) keeps its place, hidden: Split Screen stays put
          // between states.
          HStack(spacing: 8) {
            // What Tab does, before the chips (in the field, where ⌘ Duplicate was; Duplicate went
            // onto its row as ⌘⏎). First in the row, so a longer or shorter hint never moves the chips.
            if let tabHint {
              FieldTabHint(text: tabHint) { _ = model.handleTab() }
            }
            // (None at all in ⌥⌘N's bar and Dew's own lists: no empty room after the tab chip there.)
            if !model.modifierChips.isEmpty {
              ForEach(LazySearchModifiers.allCases, id: \.rawValue) { modifier in
                let applies = model.modifierChips.contains(modifier)
                if !applies, CommandBarKeys.drawn {
                  // Its room only (`ModifierChipRoom`).
                  ModifierChipRoom(modifier: modifier)
                } else {
                  ModifierChip(modifier: modifier, locked: model.lockedModifiers.contains(modifier),
                               pressed: model.pressedModifiers.contains(modifier)) { model.toggleLock(modifier) }
                    .opacity(applies ? 1 : 0)
                    .allowsHitTesting(applies)
                    .accessibilityHidden(!applies)
                }
              }
            }
          }
          .padding(.trailing, 20)
          // The chips' own state (hover, a press) starts over at each opening.
          .id(sessionID)
        }
        if model.opensInMiniWindow {
          // ⌥⌘N's bar floats alone over another app: an × to close it, as Arc's search has (2026-10-29).
          CloseBarButton { model.env.modals.clickOut(keyboardShortcut: true) }
            .padding(.trailing, 16)
            .id(sessionID)
        }
      }
      .padding(.vertical, 3)
      .padding(.leading, -5)
    }
    .frame(height: 60)
    .padding(.leading, 20.5)
  }

  // MARK: List

  static let rowHeight: CGFloat = 45
  /// An answer's row (`LazySearchAnswerRow`) before it's measured: 52 pt, its credit closed.
  static let answerRowHeight: CGFloat = 52
  /// A group name's height: 12 pt medium's line, 10 above and 4 below (`LazySearchSectionHeader`).
  static let headerHeight: CGFloat = 14 + ceil(NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: 12, weight: .medium)))

  /// The list's tallest height that ends on a whole row, at most `maxContentHeight`: a long list ends on a full row, as
  /// Arc's and Figma's do (an early try cut rows in half; a fade in their place still showed half a row).
  /// Rows count at `rowHeight`, an answer at its measured height (`heights`, by option id): with its credit open it's
  /// taller, and counting it short cut the last row.
  static func snappedMaxHeight(_ sections: [LazySearchSection], headers: Bool = true,
                               heights: [String: CGFloat] = [:]) -> (height: CGFloat, capped: Bool) {
    var height: CGFloat = 0
    var fits: CGFloat = 0
    for section in sections {
      if headers, !section.title.isEmpty { height += headerHeight }
      for option in section.options {
        height += heights[option.id] ?? (option.style == .answer ? answerRowHeight : rowHeight)
        guard height <= maxContentHeight - 8 else { return (max(fits, rowHeight), true) }
        fits = height
      }
    }
    return (maxContentHeight, false)
  }

  /// `DEW_LAZY_SEARCH_LAYOUT_EVERY_KEY=1`: the list measures its rows for its height on every result update, and the
  /// card's shadow finds the glass through a preference (today's path). Off (the default), the list's height is worked
  /// out from its rows (`rowsHeight`), so it changes only when the rows that show change, and the card draws its own
  /// shadow round its own frame (`drawsOwnShadow`).
  static let layoutEveryKey = ProcessInfo.processInfo.environment["DEW_LAZY_SEARCH_LAYOUT_EVERY_KEY"] == "1"

  /// The list's content height without measuring it: each row's fixed height (`LazySearchRow` 45, `LazySearchPassageRow`
  /// 56, `LazySearchAnswerRow` 52 or as measured, its credit open or not (`heights`, by option id), `LazySearchHistoryRow`
  /// 45) and the 8 pt spacer under the last. Nil where a group's name shows (its text sets its height; there the list is
  /// measured as before).
  static func rowsHeight(_ sections: [LazySearchSection], headers: Bool,
                         heights: [String: CGFloat] = [:]) -> CGFloat? {
    if headers, sections.contains(where: { !$0.title.isEmpty }) { return nil }
    var height: CGFloat = 0
    for section in sections {
      for option in section.options {
        switch option.style {
        case .passage: height += 56
        case .answer: height += heights[option.id] ?? answerRowHeight
        case .standard, .command, .history: height += rowHeight
        }
      }
    }
    return sections.isEmpty ? 0 : height + 8
  }

  private var list: some View {
    let sections = model.sections
    let lazy = model.flatOptions.count > 20
    let snapped = Self.snappedMaxHeight(sections, headers: headers, heights: answerHeights)
    let rowsHeight = Self.layoutEveryKey ? nil : Self.rowsHeight(sections, headers: headers, heights: answerHeights)
    return ScrollViewReader { proxy in
      // As tall as the rows, up to `maxContentHeight`: worked out from the rows (`rowsHeight`), else sized in the same
      // layout pass as the rows.
      ContentHeightCappedLayout(maxHeight: snapped.height, contentHeight: rowsHeight) {
        ScrollView(.vertical, showsIndicators: false) {
          if lazy {
            LazyVStack(alignment: .leading, spacing: 0) { sectionViews(sections) }
          } else {
            VStack(alignment: .leading, spacing: 0) { sectionViews(sections) }
          }
        }
        // While a hover is held back (`RestingPointer`), the first move counts in the row the pointer rested on too, which
        // sends no new hover: one handler on the list, which does nothing otherwise (not one on every row, whose
        // re-renders as the highlight moved cost frames while the pointer swept the rows).
        // Pointer action: none — highlights the row the pointer rested on, at its first move
        .onContinuousHover { phase in
          guard case .active = phase, model.restingPointer.restingAt != nil, let id = highlight.pointerRowID,
                let index = model.flatOptions.firstIndex(where: { AnyHashable($0.id) == id }),
                model.restingPointer.pointerMoved(), model.highlightedIndex != index else { return }
          highlight.byMouse = true
          model.highlightedIndex = index
        }
        .background {
          if tipTargetOptionID != nil {
            GeometryReader { geo in
              Color.clear.preference(key: LazySearchViewportFrameKey.self,
                                     value: geo.frame(in: .named(LazySearchTipGeometry.space)))
            }
          }
        }
      }
      // A capped list keeps the inset a short one has under its last row (its 8 pt spacer scrolled out of view): the last
      // row's highlight touched the card's edge.
      .padding(.bottom, snapped.capped ? 8 : 0)
      // History: a removed row slides out to the right, then the rows under it close the gap; Undo reverses it
      // (2026-11-03). Only these edits animate, not typing. Off with Reduce Motion and "Allow Animations".
      .animationWrapper(reduceMotion ? nil : .smooth(duration: 0.3), value: model.historyEdits)
      // Then the gone rows leave: in a plain stack the card shrinks smoothly (layout and slide cancel out); a lazy
      // stack doesn't animate layout, so there the swap is instant, and seamless.
      .animationWrapper(reduceMotion || lazy ? nil : .smooth(duration: 0.3), value: model.historyLeavesFinished)
      .onChange(of: model.highlightedIndex) { previous, index in
        guard !highlight.byMouse else { highlight.byMouse = false; return }
        let options = model.flatOptions
        guard !options.isEmpty else { return }
        let target = index > previous ? min(index + 1, options.count - 1) : max(index - 1, 0)
        // The keyboard scrolls the rows under the pointer.
        model.restingPointer.rest()
        proxy.scrollTo(options[target].id)
      }
    }
  }

  /// History rows taking no height (`LazySearchModel.isHistoryGapClosed`: removed ones once slid out, Undo's before
  /// their gap opens): how far each row (by flat index, plus one past the end) sits up, 45 pt per such row above it. Empty when none is. Slides move pixels only: the
  /// list is a lazy stack past 20 rows, which doesn't re-measure a row whose height changes.
  private func historySlides() -> [CGFloat] {
    guard !model.gapClosedHistoryURLs.isEmpty else { return [] }
    var slides: [CGFloat] = []
    var above: CGFloat = 0
    for option in model.flatOptions {
      slides.append(above)
      if model.isHistoryGapClosed(option) { above += 45 }
    }
    slides.append(above)
    return slides
  }

  /// Group names above the rows only where every row is one kind and the groups are what you scan by: History's days,
  /// the command list's categories. Elsewhere each row says its kind on its right (2026-11-11).
  private var headers: Bool { Self.showsHeaders(model.filter) }

  static func showsHeaders(_ filter: LazySearchFilter?) -> Bool {
    switch filter {
    case .history, .command, .commandCategory, .newDocs: return true
    default: return false
    }
  }

  /// A group's name as one row's kind: "Pages" → "Page".
  static func rowLabel(_ section: String) -> String? {
    switch section {
    case "": return nil
    case "Recent pages": return "Recent"
    case "Pages": return "Page"
    case "Commands": return "Command"
    case "Workspaces": return "Workspace"
    case "Agents": return "Agent"
    case "Tags": return "Tag"
    case "Folders": return "Folder"
    case "Pinned pages": return "Pinned page"
    case "With this page": return "Dew Agent"
    case "Settings": return "Setting"
    case "Your reports": return "Report"
    case "From pages you read": return "Read"
    case "Answer": return nil
    default: return section
    }
  }

  private static func sectionStartOffsets(_ sections: [LazySearchSection]) -> [Int] {
    var offsets: [Int] = []
    offsets.reserveCapacity(sections.count)
    var running = 0
    for section in sections {
      offsets.append(running)
      running += section.options.count
    }
    return offsets
  }

  @ViewBuilder private func sectionViews(_ sections: [LazySearchSection]) -> some View {
    let actionText = model.activeModifiers.actionDescription(actionVerb: model.verb(for: model.selectedOption))
    let slides = historySlides()
    let offsets = Self.sectionStartOffsets(sections)
    // A row going: the next one has the highlight from the start of its slide.
    let highlighted = model.leavingHistoryURLs.isEmpty ? model.highlightedIndex : model.highlightPastClosingRows
    ForEach(Array(sections.enumerated()), id: \.element.id) { sectionIndex, section in
      let offset = offsets[sectionIndex]
      if headers, !section.title.isEmpty {
        LazySearchSectionHeader(title: section.title)
          .offset(y: slides.isEmpty ? 0 : -slides[offset])
      }
      ForEach(Array(section.options.enumerated()), id: \.element.id) { rowIndex, option in
        let index = offset + rowIndex
        let isHighlighted = index == highlighted
        Group {
          if option.style == .history {
            LazySearchHistoryRow(model: model, option: option, highlighted: isHighlighted,
                                 highlightColor: isHighlighted ? modifierTint : nil,
                                 actionText: isHighlighted ? actionText : "", picked: model.isHistoryPicked(option),
                                 picking: model.isPickingHistory, pickedTint: theme.accent.opacity(0.14), wantsAccent: theme.isMagic,
                                 slidOut: model.isHistorySlidOut(option))
              .equatable()
              .offset(y: slides.isEmpty ? 0 : -slides[index])
          } else if option.style == .answer {
            LazySearchAnswerRow(option: option, highlighted: isHighlighted, actionText: isHighlighted ? actionText : "",
                                wantsAccent: theme.isMagic, creditOpen: model.openCredit == option.id,
                                toggleCredit: { model.toggleCredit(option) },
                                choose: { [model] in
                                  // By id: an equal row keeps its first closure, and the index can move.
                                  if !option.disabled, let i = model.flatOptions.firstIndex(where: { $0.id == option.id }) {
                                    model.choose(at: i)
                                  }
                                })
              .equatable()
              .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { answerHeights = [option.id: $0] }
          } else if option.style == .passage {
            LazySearchPassageRow(model: model, option: option, highlighted: isHighlighted,
                                 highlightColor: isHighlighted ? highlightColor(for: option) : .clear,
                                 actionText: isHighlighted ? actionText : "", wantsAccent: theme.isMagic)
              .equatable()
          } else {
            LazySearchRow(model: model, option: option, highlighted: isHighlighted,
                          highlightColor: isHighlighted ? modifierTint : nil, actionText: isHighlighted ? actionText : "",
                          highlight: highlight, wantsAccent: theme.isMagic, label: headers ? nil : Self.rowLabel(section.title))
              .equatable()
          }
        }
          .id(option.id)
          .background {
            if tipTargetOptionID == option.id {
              GeometryReader { geo in
                Color.clear.preference(key: LazySearchTipTargetRowFrameKey.self,
                                       value: LazySearchTipTargetRowFrame(optionID: option.id,
                                                                          frame: geo.frame(in: .named(LazySearchTipGeometry.space))))
              }
              .e2eFrame("lazySearch.tipTargetRow")
            }
          }
          // History: ⌘-click picks; once something is picked, a click picks and ⇧-click picks the range.
          // An answer row takes its click on its line (`LazySearchAnswerRow.choose`): a click in its open credit, on the
          // licence's link, isn't the row's.
          // Pointer action: lazy-search-click
          .modifier(LazySearchRowTap(enabled: option.style != .answer) {
            if !option.disabled && !model.pickOnClick(option) { model.choose(at: index) }
          })
          // Pointer action: none — highlights the row, once the pointer has moved since the rows last changed under it
          // (`RestingPointer`)
          .onHover { hovering in
            highlight.pointer(in: option.id, hovering)
            guard hovering, model.restingPointer.pointerMoved(), model.highlightedIndex != index else { return }
            highlight.byMouse = true
            model.highlightedIndex = index
          }
      }
    }
    Spacer().frame(height: sections.isEmpty ? 0 : 8)
  }
}

/// Sizes its single child (a vertical `ScrollView`) to the child's content height, capped at `maxHeight`: a scroll view
/// proposed no height reports its content's height. One layout pass, unlike measuring the content and feeding the
/// height back through state. Given the content's height (`contentHeight`, worked out from the rows), it doesn't
/// measure the content at all: its size then changes only when that height does, not on each result update.
struct ContentHeightCappedLayout: Layout {
  var maxHeight: CGFloat
  var contentHeight: CGFloat?

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let child = subviews.first else { return .zero }
    if let contentHeight, let width = proposal.width {
      return CGSize(width: width, height: min(contentHeight, maxHeight))
    }
    let content = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
    return CGSize(width: proposal.width ?? content.width, height: min(content.height, maxHeight))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}

/// Lazy Search's line on top in private browsing (with the mockup's banner, 2026-10-12;
/// Lazy Search C): the hat and glasses, "Incognito" in bold, then what it means in
/// muted text, on fig at 14 %.
struct IncognitoSearchBanner: View {
  var body: some View {
    HStack(spacing: 8) {
      DewImage.symbol(.incognito)
        .font(.system(size: 13))
        .foregroundStyle(.primary)
      Text("Incognito").font(.system(size: 12, weight: .bold)).foregroundStyle(.primary)
      Text("Nothing you type or open here is saved.").font(.system(size: 12)).foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    // The card's top corners (r14), whether or not it clips.
    .background(InkGlass.searchBanner, in: UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14, style: .continuous))
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("lazySearch.incognitoBanner")
    .e2eFrame("lazySearch.incognitoBanner")
  }
}

/// The × at the end of ⌥⌘N's bar: closes it with nothing opened (as Esc).
private struct CloseBarButton: View {
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      Image(systemName: "xmark")
        .font(.system(size: 11, weight: .bold))
        .foregroundStyle(Color.primary.opacity(hovering ? 0.7 : 0.45))
        .frame(width: 24, height: 24)
        .background(RoundedRectangle(cornerRadius: Metrics.tabActionCornerRadius, style: .continuous)
          .fill(Color.primary.opacity(hovering ? 0.12 : 0.07)))
        .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    // No tooltip: this is ⌥⌘N's bar, where none shows (`ToolTipGate`).
    .accessibilityLabel("Close")
    .accessibilityIdentifier("lazySearch.close")
    .e2eFrame("lazySearch.close")
  }
}

/// A halo of a site's colour round the bar, like its shadow taking the colour and rippling out: it leaves the bar's
/// edge, spreads and softens, and fades (about a second). Drawn only outside the bar, so nothing in the bar shimmers
/// (2026-11-13).
private struct SiteSearchHalo: View {
  @Environment(\.colorScheme) private var colorScheme
  let tint: Color
  let progress: CGFloat

  static let radius: CGFloat = 14

  /// The part of the bar it glows round: the field and the row under it. A one-row bar glows all round; a long list
  /// (your searches on that site) glows round the field, where the eye is, fading down its sides, not round 450 pt of
  /// rows (2026-11-14).
  static let reach: CGFloat = 120

  var body: some View {
    VStack(spacing: 0) {
      RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        .fill(tint)
        .frame(maxHeight: Self.reach)
        .modifier(SiteSearchHaloSpread(progress: progress, peak: colorScheme == .dark ? 0.45 : 0.32))
      Spacer(minLength: 0)
    }
      // Cut out the bar's own shape: the halo only shows past its edge.
      .mask {
        Rectangle()
          .padding(-120)
          .overlay {
            RoundedRectangle(cornerRadius: Self.radius, style: .continuous).blendMode(.destinationOut)
          }
          .compositingGroup()
      }
  }
}

/// The halo's spread, softness and fade from its progress, worked out on every frame (an opacity that rises and falls
/// can't be interpolated between its two ends, both zero).
nonisolated private struct SiteSearchHaloSpread: ViewModifier, Animatable {
  var progress: CGFloat
  let peak: Double

  var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  func body(content: Content) -> some View {
    let p = Double(progress)
    content
      // From the bar's edge out to about 40 pt, softening as it goes.
      .padding(-(2 + 38 * progress))
      .blur(radius: 6 + 18 * progress)
      // In quickly as it leaves the edge, then out.
      .opacity(peak * min(1, p * 5) * (1 - p))
  }
}

extension EnvironmentValues {
  /// Set by the window's modal layer (`CommandModalLayer`) for Lazy Search's card: the card draws its glass's shadow
  /// itself, round its own frame (`LazySearchView.drawsOwnShadow`). Elsewhere (⌥⌘N's panel, the warm-up) the host's
  /// `glassPanelShadow` draws it as before.
  @Entry var lazySearchDrawsOwnShadow = false
  /// Option ID whose rendered row frame `LazySearchView` measures for `LazySearchSideTipModifier`. Nil when no
  /// contextual tip applies, keeping normal typing and scrolling free of extra geometry reads.
  @Entry var lazySearchTipTargetOptionID: String? = nil
  /// Something else shows over the command bar (the tour's line): its answer doesn't (`LazySearchAnswerAboveBar`).
  @Entry var lazySearchAboveBarTaken = false
  /// The room over the command bar in its window, to its top (`CommandModalLayer`): an answer's open credit scrolls
  /// within it (`LazySearchAnswerAboveBar`).
  @Entry var lazySearchRoomAboveBar: CGFloat = .infinity
}

enum LazySearchTipGeometry {
  static let space = "lazySearchSideTipSpace"
}

struct LazySearchTipTargetRowFrame: Equatable {
  let optionID: String
  let frame: CGRect
}

struct LazySearchViewportFrameKey: PreferenceKey {
  static let defaultValue: CGRect = .zero
  static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
    let next = nextValue()
    if !next.isEmpty { value = next }
  }
}

struct LazySearchTipTargetRowFrameKey: PreferenceKey {
  static let defaultValue: LazySearchTipTargetRowFrame? = nil
  static func reduce(value: inout LazySearchTipTargetRowFrame?, nextValue: () -> LazySearchTipTargetRowFrame?) {
    if let next = nextValue() { value = next }
  }
}

/// The list's click on a row, off for a row that takes its own (an answer's, on its line only).
private struct LazySearchRowTap: ViewModifier {
  let enabled: Bool
  let action: () -> Void

  func body(content: Content) -> some View {
    if enabled { content.onTapGesture(perform: action) } else { content }
  }
}
