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
  @State private var highlight = HighlightState()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let maxContentHeight: CGFloat = 430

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

  // MARK: Body

  var body: some View {
    let options = model.flatOptions
    let selectedColor = highlightColor(for: model.selectedOption)
    VStack(alignment: .leading, spacing: 0) {
      if model.isPrivate { IncognitoSearchBanner() }
      header(selectedColor: selectedColor, optionCount: options.count)
      list
      if model.filter == .history {
        let results = model.historyResultCount
        if !model.allMatchingHistoryFound || results > 0 {
          HStack(spacing: 12) {
            Spacer()
            if !model.allMatchingHistoryFound {
              Button { model.incrementHistoryOptions() } label: { Text("View more…").foregroundColor(.secondary) }
                .buttonStyle(.dewPlain)
            }
            if results > 0 {
              HistoryRemoveResultsButton(count: results) { model.removeAllHistoryResults() }
            }
            Spacer()
          }
          .padding(.bottom, 15)
        }
      }
    }
    // Private browsing: icons only from this Mac (nothing typed or listed reaches a server).
    .environment(\.commandImagesOffline, model.isPrivate)
    .background(PanelGlass(rimInset: 1))
    // Rows scrolled past the bottom drew under the rounded border: the keycaps of the row after the last visible one
    // showed below the panel (dogfood, 2026-11-06).
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    .panelOverlay(showOverlay: true, cornerRadius: 14)
    .onChange(of: model.env.keyboard.modifierLockGestureCount) { _, _ in
      model.applyLockGesture(model.env.keyboard.lastLockGestureModifiers)
    }
    .onChange(of: model.openInSide) { _, _ in model.recompute() }
    .onChange(of: model.openHere) { _, openHere in
      model.env.modals.blurBackground = !openHere && model.env.context.primaryTab?.isNewPage == false
    }
  }

  // MARK: Header

  private var headerIcon: some View {
    Group {
      // History shows its clock (`LazySearchFilter.icon`), not the magnifying glass (2026-11-02).
      if let icon = model.headerIcon {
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
  }

  @ViewBuilder private var prefixChips: some View {
    let filter = model.filter
    let showsFilter = filter != nil && filter != .ai
    if showsFilter || model.omniboxExtension != nil {
      HStack(spacing: 10) {
        if let filter, filter != .ai {
          FilterChip(name: filter.chipName) { model.filter = nil }
        }
        if let ext = model.omniboxExtension {
          FilterChip(name: ext.name) { model.setOmniboxExtension(nil) }
        }
      }
    }
  }

  private func header(selectedColor: Color, optionCount: Int) -> some View {
    let ghost = model.ghostText
    let hint = model.ghostHint(fullText: ghost.typed + ghost.completion)
    return HStack(spacing: 12) {
      headerIcon
      prefixChips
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
          onSuggestionChange: { model.setAutocompleteSuggestion($0) },
          cancel: { model.env.modals.clickOut(keyboardShortcut: true) },
          onCommandDelete: { model.removeHighlightedHistory() },
          disabled: model.disabled,
          selectTextOnSubmit: true,
          autoFocus: !isWarmUp)
        .background(alignment: .leading) {
          Text("\(Text(verbatim: ghost.typed).foregroundColor(.clear))\(Text(verbatim: ghost.completion + (hint ?? "")).foregroundColor(Color.secondary.opacity(0.5)))")
            .font(.system(size: 18))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .allowsHitTesting(false)
        }
        .clipped()

        if model.isPickingHistory {
          HistoryPickBar(count: model.historyPicks.count, tint: theme.accent, remove: { model.removeHistoryPicks() },
                         cancel: { model.cancelHistoryPicks() })
            .padding(.trailing, 20)
        } else if !model.modifierChips.isEmpty {
          HStack(spacing: 8) {
            ForEach(model.modifierChips, id: \.rawValue) { modifier in
              ModifierChip(modifier: modifier, locked: model.lockedModifiers.contains(modifier),
                           pressed: model.pressedModifiers.contains(modifier)) { model.toggleLock(modifier) }
            }
          }
          .padding(.trailing, 20)
        }
        if model.opensInMiniWindow {
          // ⌥⌘N's bar floats alone over another app: an × to close it, as Arc's search has (2026-10-29).
          CloseBarButton { model.env.modals.clickOut(keyboardShortcut: true) }
            .padding(.trailing, 16)
        }
      }
      .padding(.vertical, 3)
      .padding(.leading, -5)
    }
    .frame(height: 60)
    .padding(.leading, 20.5)
  }

  // MARK: List

  private var list: some View {
    let sections = model.sections
    let lazy = model.flatOptions.count > 20
    return ScrollViewReader { proxy in
      // As tall as the rows, up to `maxContentHeight`, sized in the same layout pass as the rows.
      ContentHeightCappedLayout(maxHeight: Self.maxContentHeight) {
        ScrollView(.vertical, showsIndicators: false) {
          if lazy {
            LazyVStack(alignment: .leading, spacing: 0) { sectionViews(sections) }
          } else {
            VStack(alignment: .leading, spacing: 0) { sectionViews(sections) }
          }
        }
      }
      // History: a removed row slides out to the right, then the rows under it close the gap; Undo reverses it
      // (2026-11-03). Only these edits animate, not typing. Off with Reduce Motion and "Allow Animations".
      .animationWrapper(reduceMotion ? nil : .smooth(duration: 0.3), value: model.historyEdits)
      // Then the gone rows leave: in a plain stack the card shrinks smoothly (layout and slide cancel out); a lazy
      // stack doesn't animate layout, so there the swap is instant, and seamless.
      .animationWrapper(reduceMotion || lazy ? nil : .smooth(duration: 0.3), value: model.historyLeavesFinished)
      .onAppear { highlight.blockHoverBriefly() }
      .onChange(of: model.highlightedIndex) { previous, index in
        guard !highlight.byMouse else { highlight.byMouse = false; return }
        let options = model.flatOptions
        guard !options.isEmpty else { return }
        let target = index > previous ? min(index + 1, options.count - 1) : max(index - 1, 0)
        highlight.blockHoverBriefly()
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

  @ViewBuilder private func sectionViews(_ sections: [LazySearchSection]) -> some View {
    let actionText = model.activeModifiers.actionDescription(actionVerb: model.verb(for: model.selectedOption))
    let slides = historySlides()
    // A row going: the next one has the highlight from the start of its slide.
    let highlighted = model.leavingHistoryURLs.isEmpty ? model.highlightedIndex : model.highlightPastClosingRows
    ForEach(Array(sections.enumerated()), id: \.element.id) { sectionIndex, section in
      let offset = sections[..<sectionIndex].reduce(0) { $0 + $1.options.count }
      if !section.title.isEmpty {
        LazySearchSectionHeader(title: section.title)
          .offset(y: slides.isEmpty ? 0 : -slides[offset])
      }
      ForEach(Array(section.options.enumerated()), id: \.element.id) { rowIndex, option in
        let index = offset + rowIndex
        let isHighlighted = index == highlighted
        Group {
          if option.style == .history {
            LazySearchHistoryRow(model: model, option: option, highlighted: isHighlighted,
                                 highlightColor: isHighlighted ? highlightColor(for: option) : .clear,
                                 actionText: isHighlighted ? actionText : "", picked: model.isHistoryPicked(option),
                                 picking: model.isPickingHistory, pickedTint: theme.accent.opacity(0.14), wantsAccent: theme.isMagic,
                                 slidOut: model.isHistorySlidOut(option))
              .equatable()
              .offset(y: slides.isEmpty ? 0 : -slides[index])
          } else if option.style == .passage {
            LazySearchPassageRow(model: model, option: option, highlighted: isHighlighted,
                                 highlightColor: isHighlighted ? highlightColor(for: option) : .clear,
                                 actionText: isHighlighted ? actionText : "", wantsAccent: theme.isMagic)
              .equatable()
          } else {
            LazySearchRow(model: model, option: option, highlighted: isHighlighted,
                          highlightColor: isHighlighted ? highlightColor(for: option) : .clear, actionText: isHighlighted ? actionText : "",
                          highlight: highlight, wantsAccent: theme.isMagic)
              .equatable()
          }
        }
          .id(option.id)
          // History: ⌘-click picks; once something is picked, a click picks and ⇧-click picks the range.
          .onTapGesture { if !option.disabled && !model.pickOnClick(option) { model.choose(at: index) } }
          .onHover { hovering in
            guard hovering, !highlight.blockHover, model.highlightedIndex != index else { return }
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
/// height back through state.
struct ContentHeightCappedLayout: Layout {
  var maxHeight: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let child = subviews.first else { return .zero }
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
    .onHover { hovering = $0 }
    // No tooltip: this is ⌥⌘N's bar, where none shows (`ToolTipGate`).
    .accessibilityLabel("Close")
    .accessibilityIdentifier("lazySearch.close")
    .e2eFrame("lazySearch.close")
  }
}
