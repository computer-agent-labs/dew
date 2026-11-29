import AppKit
import DewCore
import SwiftUI

/// Command-bar row: 45 pt, glyph fitted in a 20 × 17 box (`CommandRowIcon`), 13 pt
/// title/subtitle, tags, keycaps, and — when highlighted — "Duplicate ⌘⏎" for an open page and the action text.
struct LazySearchRow: View {
  let model: LazySearchModel
  let option: LazySearchOption
  let highlighted: Bool
  /// A modifier's tint on the highlight (⌥ Replace, ⇧ Split), else nil: one neutral pill in every state. It took the
  /// favicon's colour (blue, pink, grey by page); and well-liked bars all use
  /// a soft grey pill.
  let highlightColor: Color?
  let actionText: String
  let highlight: HighlightState
  /// Magic colour scheme: the highlight uses the favicon's accent, extract it as soon as the favicon loads.
  var wantsAccent = false
  /// What kind of row it is ("Page", "Command", "Workspace"), on its right in place of a group name above
  /// (2026-11-11). Not on the highlighted row, which says what Enter does there instead.
  var label: String? = nil

  @State private var rowHovered = false

  private var secondarySelected: Bool { highlighted && option.secondaryAction != nil && model.useSecondaryAction }

  private var icon: IconSpec {
    if secondarySelected, let secondary = option.secondaryAction { return model.secondaryIcon(secondary) }
    return option.icon
  }

  private var subtitle: String? {
    if secondarySelected, let secondary = option.secondaryAction { return "– \(model.secondaryShortDescription(secondary))" }
    guard let subtitle = option.subtitle else { return nil }
    return option.style == .command ? "– \(subtitle)" : subtitle
  }

  private var iconColor: Color? {
    switch option.iconTint {
    case .dewAgent: return .accentSide
    case nil: return nil
    }
  }


  var body: some View {
    HStack(spacing: 12) {
      CommandRowIcon(icon: icon, color: iconColor, wantsAccent: wantsAccent)
        .background { DarkFaviconPlate(icon: icon) }
        .overlay { AgentLogoRim(icon: icon) }

      HStack(spacing: 5) {
        Text(verbatim: option.title)
          .lineLimit(1)
          .font(.system(size: 13, weight: .regular))
          .foregroundColor(option.disabled ? .secondary.opacity(0.4) : .primary)

        if let subtitle, !subtitle.isEmpty {
          HStack(spacing: 3) {
            Text(verbatim: subtitle)
              .lineLimit(1)
              .font(.system(size: 13, weight: .regular))
              .foregroundColor(option.disabled ? .secondary.opacity(0.4) : .secondary)
            if let subtitleIcon = option.subtitleIcon {
              IconGlyph(icon: subtitleIcon, color: .secondary, font: .system(size: 12, weight: .regular), size: 16)
            }
          }
        }

        if let shelfPath = option.shelfPath {
          ShelfPathChip(path: shelfPath, selected: highlighted)
            .opacity(highlighted ? 1 : 0.7)
            .allowsHitTesting(false)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      // Room between every hint.
      HStack(spacing: 16) {
        if let label, !highlighted {
          Text(label)
            .font(.system(size: 12, weight: .regular))
            .foregroundColor(Color.secondary.opacity(0.6))
            .lineLimit(1)
        }
        if let rightText = option.rightText {
          Text(rightText).foregroundColor(option.disabled ? .secondary.opacity(0.8) : .primary)
        }
        if let keycaps = option.keycaps?.filter({ $0 != "tab" }), !keycaps.isEmpty {
          // Unselected rows' caps are quieter, not gone.
          BarKeys(tokens: ShortcutModifiers.menuOrdered(keycaps), emphasized: highlighted)
        }
        if option.style == .standard, !option.disabled, highlighted {
          highlightedHints
        }
      }
    }
    .padding(.vertical, 3)
    .frame(height: 45)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 16)
    .background {
      // Only the highlighted row builds the (blend-mode heavy) hovered surface.
      if highlighted {
        LazySearchHighlight(tint: highlightColor)
      }
    }
    .padding(.horizontal, 8)
    .contentShape(Rectangle())
    // Pointer action: none — the hover look
    .onHover { rowHovered = $0 }
  }

  // MARK: The highlighted row's hints (2026-11-12)

  private var pointerOver: Bool { rowHovered || LazySearchRow.forceHover }

  /// An open page that ⌘⏎ duplicates: the row says so itself (it was a "⌘ Duplicate" chip in the field, where what Tab
  /// does now shows).
  private var duplicable: Bool { option.secondaryAction == .duplicate && !option.disabled && option.closableTabID != nil }

  /// "Duplicate ⌘⏎" on an open page's row, then Enter's verb with its chevron ("Switch to Page ›"), the ✕ on the far
  /// right. ⌘ held, the hint's ⌘ is down; its other rows' secondary action takes Enter's verb ("Copy Link ›").
  @ViewBuilder private var highlightedHints: some View {
    if duplicable {
      DuplicateHint(active: model.useSecondaryAction) { model.chooseSecondary(option) }
    }
    actionChevron(secondarySelected && !duplicable ? option.secondaryAction.map(model.secondaryText) ?? actionText : actionText)
    removeButton
  }

  /// The ✕ under the pointer only (⌥⌘⌫ from the keyboard, ⌘⌫ with nothing typed before the caret): one less thing on the
  /// row while typing.
  @ViewBuilder private var removeButton: some View {
    if pointerOver, option.shelfItemID != nil {
      // ★ Bookmarks: a saved page's ✕ takes it off Shelves (⌥⌘⌫ too), Undo in the toast.
      RemoveSuggestionButton(help: "Remove from Shelves", shortcut: Shortcut(.delete, [.command, .option]).strings) { model.removeBookmark(option) }
    } else if pointerOver, option.isRemovablePage {
      // Arc's ✕ on a suggestion: removes the page from history (⌥⌘⌫ does the same), Undo in the toast.
      RemoveSuggestionButton(help: "Remove from history", shortcut: Shortcut(.delete, [.command, .option]).strings) { model.removePage(option) }
    } else if pointerOver, case .suggestion = option.action {
      // A suggestion: not now (it doesn't come back).
      RemoveSuggestionButton(help: "Not now", shortcut: []) { model.dismissSuggestion(option) }
    } else if pointerOver, option.isClosablePage {
      // An open page: closes it (Chrome's tab search has the same ✕), Undo with ⌘Z.
      RemoveSuggestionButton(help: "Close page", shortcut: []) { model.closePage(option) }
    }
  }

  /// "Jump ›": Enter's verb and a chevron (no keycap).
  private func actionChevron(_ verb: String) -> some View {
    HStack(spacing: 4) {
      Text(verb)
        .foregroundColor(.secondary)
        .fontWeight(.medium)
      Image(systemName: "chevron.right")
        .font(.body.weight(.semibold))
        .foregroundColor(.secondary)
        .frame(width: 16, height: 16)
    }
  }

  /// The climb suite's captures of a row under the pointer.
  @MainActor static var forceHover = false
}

/// "From pages you read": 56 pt, two lines. The title and the
/// site, then the passage around the words with the typed words marked, and when it was read at the end ("Open ›" when
/// highlighted).
struct LazySearchPassageRow: View {
  let model: LazySearchModel
  let option: LazySearchOption
  let highlighted: Bool
  let highlightColor: Color
  let actionText: String
  var wantsAccent = false

  /// The passage with each typed word marked where it starts a word (case and accents ignored, as Hindsight matches).
  private var passage: AttributedString {
    var text = AttributedString(option.passage ?? "")
    let words = HindsightWords.query(model.searchText).allWords.filter { $0.count >= 2 }
    guard !words.isEmpty else { return text }
    let plain = String(text.characters)
    for word in words {
      var from = plain.startIndex
      while let found = plain.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: from..<plain.endIndex) {
        let startsWord = found.lowerBound == plain.startIndex || !plain[plain.index(before: found.lowerBound)].isLetter
        if startsWord, let range = Range(found, in: text) {
          text[range].foregroundColor = .primary
          text[range].backgroundColor = Color.yellow.opacity(0.28)
        }
        from = found.upperBound
      }
    }
    return text
  }

  var body: some View {
    HStack(spacing: 12) {
      CommandRowIcon(icon: option.icon, color: nil, wantsAccent: wantsAccent)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 5) {
          Text(verbatim: option.title).lineLimit(1).font(.system(size: 13)).foregroundColor(.primary)
          if let site = option.subtitle, !site.isEmpty {
            Text(verbatim: "– \(site)").lineLimit(1).font(.system(size: 13)).foregroundColor(.secondary).layoutPriority(-1)
          }
        }
        Text(passage).lineLimit(1).truncationMode(.tail).font(.system(size: 12)).foregroundColor(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if highlighted {
        HStack(spacing: 4) {
          Text(actionText).foregroundColor(highlightColor).fontWeight(.medium)
          Image(systemName: "chevron.right").font(.body.weight(.semibold)).foregroundColor(highlightColor).frame(width: 16, height: 16)
        }
        .padding(.leading, 15)
      } else if let time = option.rightText {
        Text(verbatim: time).lineLimit(1).font(.system(size: 12)).foregroundColor(.secondary)
      }
    }
    .padding(.vertical, 6)
    .frame(height: 56)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 16)
    .background {
      // The highlighted row is Lazy Search's raised key, as every other row of it; the action keeps its accent.
      if highlighted { LazySearchHighlight() }
    }
    .padding(.horizontal, 8)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .e2eFrame("lazySearch.passage.\(option.url?.absoluteString ?? option.id)")
  }
}

extension LazySearchPassageRow: Equatable {
  nonisolated static func == (lhs: LazySearchPassageRow, rhs: LazySearchPassageRow) -> Bool {
    MainActor.assumeIsolated {
      lhs.model === rhs.model && lhs.option == rhs.option && lhs.highlighted == rhs.highlighted && lhs.highlightColor == rhs.highlightColor
        && lhs.actionText == rhs.actionText && lhs.wantsAccent == rhs.wantsAccent && lhs.model.searchText == rhs.model.searchText
    }
  }
}

/// An answer worked out on the Mac, as Spotlight and Raycast show a sum: 52 pt,
/// its kind's glyph, what it answers small and muted, then the answer large and bold at the end, before Copy.
struct LazySearchAnswerRow: View {
  @Environment(Palette.self) private var palette: Palette?
  let option: LazySearchOption
  let highlighted: Bool
  let actionText: String
  var wantsAccent = false
  /// Its credit (`option.credit`) is open under it (`LazySearchModel.openCredit`).
  var creditOpen = false
  /// The ⓘ: opens or closes the credit (`LazySearchModel.toggleCredit`).
  var toggleCredit: () -> Void = {}
  /// A click on the line chooses the row (Copy); the credit under it keeps its clicks for its link.
  var choose: () -> Void = {}
  /// Over the bar (`LazySearchAnswerAboveBar`): "Copy" and its keys (⌘C) always on the right, as no ⏎ reaches it; the
  /// credit opens above the line (the line stays by the bar, its ⓘ under the pointer), at most `creditRoom` tall, then
  /// scrolled.
  var copyKeys = false
  var creditRoom: CGFloat?
  @State private var creditHeight: CGFloat = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if copyKeys { creditView }
      line
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
        .onTapGesture(perform: choose)
      if !copyKeys { creditView }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background {
      if highlighted { LazySearchHighlight(tint: nil) }
    }
    .padding(.horizontal, 8)
    .e2eFrame("lazySearch.answer")
  }

  @ViewBuilder private var creditView: some View {
    if creditOpen, let credit = option.credit {
      // The credit as the source asks: names and days, and a licence's link where it asks for one (OGL's), in Dew's
      // accent so it reads as a link.
      let text = LazySearchLocalAnswer.creditText(credit, links: option.creditLinks)
      let words = Text(text)
        .font(.system(size: 12))
        .foregroundColor(.secondary)
        .tint(CommandTheme(palette).accent)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 48)
        .padding(.trailing, 16)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { creditHeight = $0 }
      Group {
        if let creditRoom, creditHeight + 10 > creditRoom {
          ScrollView { words }.frame(height: max(0, creditRoom - 10))
        } else {
          words
        }
      }
      // VoiceOver already reads the credit with the row (`spoken`): the open credit only for a link to reach.
      .accessibilityHidden(!text.runs.contains { $0.link != nil })
      .e2eFrame("lazySearch.answer.credit")
      .padding(copyKeys ? .top : .bottom, 10)
    }
  }

  private var line: some View {
    HStack(spacing: 12) {
      CommandRowIcon(icon: option.icon, color: nil, wantsAccent: wantsAccent)
      HStack(spacing: 6) {
        Text(verbatim: option.subtitle ?? "")
          .lineLimit(1)
          .truncationMode(.tail)
          .font(.system(size: 13))
          .foregroundColor(.secondary)
        if option.credit != nil {
          // Quiet, beside what was asked, clear of the result: where the rates are from. Its own click: the row isn't
          // chosen and the bar stays.
          Button(action: toggleCredit) {
            Image(systemName: creditOpen ? "info.circle.fill" : "info.circle")
              .font(.system(size: 12))
              // 0.8 closed: at 0.6 it fell under 3:1 in dark and in the Magic theme.
              .foregroundColor(.secondary.opacity(creditOpen ? 1 : 0.8))
              .frame(width: 18, height: 18)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityHidden(true)
          .e2eFrame("lazySearch.answer.creditButton")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Text(verbatim: option.title)
        .lineLimit(1)
        .font(.system(size: 22, weight: .semibold).monospacedDigit())
        // A long conversion shrinks rather than being cut: a cut number reads as another value.
        .minimumScaleFactor(0.5)
        .foregroundColor(.primary)
        .layoutPriority(1)
      if copyKeys {
        // The key first, then what it does, as the bar's own chips say "⌥ Replace".
        HStack(spacing: 8) {
          BarKeys(tokens: ["command", "c"], emphasized: highlighted)
          Text(actionText).foregroundColor(.secondary).fontWeight(.medium)
        }
        .padding(.leading, 15)
      } else if highlighted {
        // "Copy ›" in grey, as every highlighted row says what Enter does.
        HStack(spacing: 4) {
          Text(actionText).foregroundColor(.secondary).fontWeight(.medium)
          Image(systemName: "chevron.right").font(.body.weight(.semibold)).foregroundColor(.secondary).frame(width: 16, height: 16)
        }
        .padding(.leading, 15)
      }
    }
    .padding(.vertical, 4)
    // Over the bar, a list row's height (45 pt), not the field's.
    .frame(height: copyKeys ? LazySearchView.rowHeight : 52)
    // VoiceOver says the row and its credit (`spoken`) as one button; the ⓘ is for the eye.
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(option.spoken ?? "\(option.title), \(option.subtitle ?? "")")
    .accessibilityAddTraits(.isButton)
    .accessibilityHint(option.action.verb)
    // VoiceOver's press copies it, as a click does (the click is a gesture, not a button).
    .accessibilityAction { choose() }
  }
}

extension LazySearchAnswerRow: Equatable {
  nonisolated static func == (lhs: LazySearchAnswerRow, rhs: LazySearchAnswerRow) -> Bool {
    MainActor.assumeIsolated {
      lhs.option == rhs.option && lhs.highlighted == rhs.highlighted && lhs.actionText == rhs.actionText
        && lhs.copyKeys == rhs.copyKeys && lhs.creditRoom == rhs.creditRoom
        && lhs.wantsAccent == rhs.wantsAccent && lhs.creditOpen == rhs.creditOpen
    }
  }
}

/// Lazy Search's answer over the bar: the answer row on its own glass, the bar's width, where the tour's line shows.
/// Out of the list, so ⏎ and the arrows stay with the top rows; a click on it, or ⌘C in the field with nothing
/// selected, copies it and the bar closes (`LazySearchModel.copyAnswerAboveBar`).
struct LazySearchAnswerAboveBar: View {
  /// The room over the bar in its window (`CommandModalLayer`): an open credit scrolls rather than leaving it.
  @Environment(\.lazySearchRoomAboveBar) private var roomAboveBar
  let model: LazySearchModel
  let option: LazySearchOption
  var wantsAccent = false
  @State private var hovering = false

  /// What VoiceOver says once the answer settles (said again when the answer or its question changes).
  private var announcement: String {
    let said = option.spoken ?? "\(option.title), \(option.subtitle ?? "")"
    return "\(said.hasSuffix(".") ? String(said.dropLast()) : said). Command C copies it."
  }

  /// The answer's line (45 pt and 2 above and below) and the 8 pt gap to the bar, and 8 pt from the window's edge.
  private static let lineRoom: CGFloat = 49 + 8 + 8

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    LazySearchAnswerRow(option: option, highlighted: hovering, actionText: "Copy", wantsAccent: wantsAccent,
                        creditOpen: model.openCredit == option.id, toggleCredit: { model.toggleCredit(option) },
                        choose: { _ = model.copyAnswerAboveBar() }, copyKeys: true,
                        creditRoom: roomAboveBar.isFinite ? max(24, roomAboveBar - Self.lineRoom) : nil)
      .padding(.vertical, 2)
      // Its keys' right edge on the bar's chips' (4.5 pt further right).
      .padding(.trailing, 4)
      // The bar's own glass (no solid fill under it in light, as the bar), so it reads as one of its rows; its own
      // shadow, as the bar draws its own (`GlassPanelShadow`).
      .background(PanelGlass(rimInset: 1, reportsFrame: false))
      .clipShape(shape)
      .panelOverlay(showOverlay: true, cornerRadius: 14)
      .background {
        if LiquidGlass.isAvailable { GlassPanelShadow(shape: RoundedRectangle(cornerRadius: 13, style: .continuous)).padding(1) }
      }
      // Pointer action: none — highlights the answer as a row is (its click is `LazySearchAnswerRow.choose`'s)
      .onHover { hovering = $0 }
      .e2eFrame("lazySearch.answerAboveBar")
      // Out of the list, the arrows never reach it: VoiceOver says it once it settles, and how to copy it.
      .task(id: announcement) {
        try? await Task.sleep(nanoseconds: 700_000_000)
        guard !Task.isCancelled, NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApp.keyWindow ?? NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: announcement, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
      }
  }
}

/// Rows whose inputs are unchanged skip re-rendering when the list updates (their observed model state still updates
/// them).
extension LazySearchRow: Equatable {
  nonisolated static func == (lhs: LazySearchRow, rhs: LazySearchRow) -> Bool {
    MainActor.assumeIsolated {
      lhs.model === rhs.model && lhs.highlight === rhs.highlight && lhs.option == rhs.option && lhs.highlighted == rhs.highlighted
        && lhs.highlightColor == rhs.highlightColor && lhs.actionText == rhs.actionText && lhs.wantsAccent == rhs.wantsAccent
        && lhs.label == rhs.label
    }
  }
}

/// Section header (body, `secondary 0.8`, h20 / top 12 / bottom 5).
struct LazySearchSectionHeader: View {
  let title: String
  var body: some View {
    // Small and quiet, as well-liked bars label groups (Figma, Notion): 12 pt medium at 70 %.
    Text(verbatim: title)
      .foregroundColor(Color.secondary.opacity(0.7))
      .font(.system(size: 12, weight: .medium))
      .padding(.horizontal, 24)
      .padding(.top, 10)
      .padding(.bottom, 4)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// "⌥ Replace" / "⇧ Side Page" chip in the field: its key as a glass keycap, then the word. Held or locked,
/// the key is pressed in and takes the modifier's colour as a tint; the chip itself gets no glass. Its size never
/// changes, so nothing beside it moves.
struct ModifierChip: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let modifier: LazySearchModifiers
  let locked: Bool
  let pressed: Bool
  let toggle: () -> Void
  @State private var hovered = false

  private var tint: Color { modifier == .side ? theme.accentAlt : theme.accentHereModifier }
  private var active: Bool { locked || pressed }

  /// The key its chip shows.
  static func token(_ modifier: LazySearchModifiers) -> String {
    modifier == .side ? "shift" : modifier == .here ? "option" : "command"
  }

  var body: some View {
    Button(action: toggle) {
      // (The tint shows on the key only while it's down: `BarKeys`.)
      ChipKeyLabel(token: Self.token(modifier), word: modifier.shortText,
                   down: active, tint: tint, locked: locked)
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background {
          RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(hovered ? 0.06 : 0))
        }
        // The whole chip takes the click, also at rest when its fill is clear.
        .contentShape(Rectangle())
    }
    .buttonStyle(.modifier)
    .cmdHover { hovered = $0 }
    .animationWrapper(.fastSnap, value: hovered)
    .accessibilityIdentifier("lazySearch.modifier.\(modifier.rawValue)")
    .accessibilityValue(locked ? "locked" : pressed ? "held" : "")
  }
}

/// A modifier chip that doesn't apply here (Replace in ⌘K): its room only, nothing drawn, read or clicked, as
/// `ModifierChip` at opacity 0 kept it, without the button, its keycap and its state (about 1 ms each at every
/// opening). `ModifierChip` with `DEW_COMMAND_ROWS_OLD=1`.
struct ModifierChipRoom: View {
  @Environment(\.displayScale) private var displayScale
  let modifier: LazySearchModifiers

  var body: some View {
    // `ChipKeyLabel`'s layout: the key (`BarKeys`, one token), 7 pt, the word; in the chip's padding.
    HStack(spacing: 7) {
      let glyph = CommandBarKeys.GlyphSizes.size(KeyGlyph.face(for: ModifierChip.token(modifier)), scale: displayScale)
      let cap = CommandBarKeys.capSize(glyph)
      Color.clear.frame(width: cap.width, height: cap.height + CommandBarKeys.travel)
      ChipKeyLabel.word(modifier.shortText, down: false)
    }
    .padding(.vertical, 4)
    .padding(.horizontal, 8)
    .hidden()
  }
}

/// A mode in the field (Site Search, Commands, History, Agents, Ask Dew, an agent, an extension's keyword): the selected
/// page row's glass, embossed, tinted with what was picked: the site's or the agent's colour, else the accent for Dew's
/// own lists (2026-11-11). Hovered, an ✕ to leave it (⌫ on an empty field does too).
struct ModeChip: View {
  @Environment(\.colorScheme) private var colorScheme
  let name: String
  let icon: IconSpec?
  let tint: Color
  let remove: () -> Void
  @State private var hovering = false

  var body: some View {
    HStack(spacing: 6) {
      if let icon {
        IconGlyph(icon: icon, font: .system(size: 13, weight: .medium), size: 16, imageCornerRadius: 3)
          .frame(width: 16, height: 16)
      }
      Text(name)
        .font(.system(size: 15, weight: .medium))
        .lineLimit(1)
        .fixedSize()
    }
    // The ✕ takes no room at rest: hovered, the chip grows to the right and it slides in.
    .overlay(alignment: .trailing) {
      Image(systemName: "xmark")
        .font(.system(size: 9, weight: .bold))
        .foregroundStyle(.secondary)
        .opacity(hovering ? 1 : 0)
        .offset(x: hovering ? 16 : 6)
        .allowsHitTesting(false)
    }
    .padding(.trailing, hovering ? 16 : 0)
    .foregroundColor(.primary)
    .padding(.horizontal, 8)
    .frame(height: 28)
    .background {
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(tint.opacity(colorScheme == .dark ? 0.32 : 0.22))
        .embossed(cornerRadius: 8)
    }
    .contentShape(Rectangle())
    // Pointer action: none — the hover look
    .onHover { over in
      withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : Motion.scaled(.spring(response: 0.26, dampingFraction: 0.86))) {
        hovering = over
      }
    }
    .onTapGesture(perform: remove)
    .dewButtonPointer()
    .dewToolTip("Leave \(name)", shortcut: ["\u{7F}"])
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityIdentifier("lazySearch.modeChip")
  }
}

/// An agent's own colour, for its chip (from its logo).
func agentBrandColor(_ name: String) -> Color? {
  switch LazySearchAgent.logoAsset(forName: name) {
  case "agent-claude": return Color(red: 0.85, green: 0.47, blue: 0.34)
  case "agent-codex": return Color(red: 0.06, green: 0.64, blue: 0.5)
  case "agent-openclaw": return Color(red: 0.9, green: 0.28, blue: 0.3)
  case "agent-muse": return Color(red: 0.18, green: 0.42, blue: 1)
  case "agent-hermes", "agent-grokbot": return Color.gray
  default: return nil
  }
}

/// Filter chip before the field ("Commands ›", ✕ on hover).
struct FilterChip: View {
  let name: String
  let remove: () -> Void
  @State private var hovering = false

  var body: some View {
    HStack(spacing: 0) {
      Text("\(name) ")
        .font(.system(size: 20).weight(.light))
        .padding(.leading, 1)
      Image(systemName: hovering ? "xmark.circle.fill" : "chevron.right")
        .font(.body)
        .frame(width: 15, alignment: .trailing)
        .transition(.opacity)
    }
    .padding(.vertical, 6)
    .background(
      RoundedRectangle(cornerRadius: 5, style: .continuous)
        .fill(Color.secondary.opacity(hovering ? 0.1 : 0))
        .padding(.horizontal, -8)
    )
    .cmdHover { hovering = $0 }
    .foregroundColor(Color.secondary.opacity(hovering ? 0.8 : 1))
    .frame(height: 30)
    .contentShape(Rectangle())
    .onTapGesture(perform: remove)
  }
}

/// "★ Recipes › Baking": where a row's page is on Shelves, in the tag chip's shape and the
/// accent colour.
struct ShelfPathChip: View {
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme
  private var theme: CommandTheme { CommandTheme(palette) }
  let path: String
  let selected: Bool

  /// The mode chip's look, small: the accent's tint, embossed (as "★ Recipes › Baking" reads in the field once Tab
  /// steps into it).
  var body: some View {
    HStack(spacing: 3) {
      Image(systemName: "star.fill").font(.system(size: 8, weight: .bold))
      Text(path).lineLimit(1).truncationMode(.head)
    }
    .font(.system(size: 11, weight: .medium))
    .foregroundColor(.primary.opacity(selected ? 0.9 : 0.75))
    .padding(.horizontal, 6)
    .frame(height: 18)
    .background {
      RoundedRectangle(cornerRadius: 5, style: .continuous)
        .fill(theme.accent.opacity(colorScheme == .dark ? 0.32 : 0.2))
        .embossed(cornerRadius: 5)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("On \(path)")
  }
}

/// The highlighted row's pill: a raised glass key (`LazySearchRaisedRow`). Only an active modifier tints it.
struct LazySearchHighlight: View {
  @Environment(\.colorScheme) private var colorScheme
  var tint: Color?
  var body: some View {
    // Held ⌥ / ⇧ (or locked): the row is what Enter opens in place or beside, so it takes the selected page row's glass,
    // tinted with the modifier and embossed (2026-11-11).
    if let tint {
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(tint.opacity(colorScheme == .dark ? 0.26 : 0.18))
        .embossed(cornerRadius: 8)
    } else {
      // The highlighted row is a raised glass key (glass only, then the landing page's key edge, "7",
      // in light and dark): glass a step lighter than the panel, so it stands off it, with the page rows' emboss and a
      // key's bottom under it (`KeyEdge`: its 1.5 pt side and pressed foot).
      LazySearchRaisedRow()
    }
  }
}

/// Lazy Search's highlighted row: glass a step up from the panel it sits on. The contrast work's step (cards at 0.8 over
/// a 0.65 frame, `EmbossedCardBackground`) is a step off the window's frame, and this panel already is that step: at
/// it the row measured the panel's own brightness. So light fills the theme's tint at 0.92 (232 on a 223 panel; the glass
/// caps how light it goes) and dark lifts the tint 10 levels (53 on 45, where at the panel's own it sank to 37).
private struct LazySearchRaisedRow: View {
  // Optional: Lazy Search is also drawn where no palette is set (a launch with a real profile trapped on a required one).
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    Group {
      // The panel's own rule (`PanelGlass`): live glass from macOS 26, also in full screen, where the frame turns solid.
      if let palette, LiquidGlass.isAvailable {
        FrameGlass(fill: dark && !palette.incognito ? palette.background.lighten(by: 10, invertInDarkMode: false) : palette.background,
                   shape: shape,
                   fillOpacity: palette.incognito ? InkGlass.glassFillOpacity : dark ? nil : 0.92)
      } else {
        shape.fill(Color.white.opacity(dark ? 0.08 : 0.6))
      }
    }
    .keyEdge(cornerRadius: 8)
    // Light: full white, a shade off the theme's warm face, so the top rim shows; the page rows' 55 % reads as nothing
    // on a neutral face. Dark keeps theirs.
    .embossed(cornerRadius: 8, peak: dark ? nil : 1)
  }
}

/// A near-black favicon (GitHub, many one-colour marks) vanished on the dark card: in dark mode it sits on a
/// light 20 pt plate (only near-black ones, luminance under 0.08: a dark-blue brand mark reads on its own).
/// Read from the favicon's accent (`CommandImageCache.accentColor`) once it's known.
struct DarkFaviconPlate: View {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.commandImageCache) private var imageCache
  let icon: IconSpec

  var body: some View {
    if colorScheme == .dark, let url = icon.imageURL, let accent = imageCache?.accentColor(for: url, offline: true),
       accent.relativeLuminance < 0.08 {
      RoundedRectangle(cornerRadius: 5, style: .continuous)
        .fill(Color.white.opacity(0.85))
        .frame(width: 20, height: 20)
    }
  }
}

private extension Color {
  /// sRGB relative luminance (0 black – 1 white).
  var relativeLuminance: Double {
    guard let rgb = NSColor(self).usingColorSpace(.sRGB) else { return 1 }
    func linear(_ c: CGFloat) -> Double { let c = Double(c); return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
  }
}


/// The ✕ on the highlighted (or hovered) page row: removes a page from history, or closes an open page. Always on a
/// soft round plate, so it reads as a button before the pointer reaches it.
private struct RemoveSuggestionButton: View {
  let help: String
  let shortcut: [String]
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      Image(systemName: "xmark")
        .font(.system(size: 9, weight: .bold))
        .foregroundStyle(Color.primary.opacity(hovering ? 0.9 : 0.6))
        .frame(width: 22, height: 22)
        // A squircle, as the rest of Dew's controls: circles stay rare (2026-11-12).
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(hovering ? 0.16 : 0.08)))
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
    .buttonStyle(.dewPlain)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .dewToolTip(help, shortcut: shortcut)
    .accessibilityLabel(help)
    .accessibilityIdentifier("lazySearch.removeSuggestion")
  }
}

/// The bar's keycaps: little mechanical keys made of glass, with room inside and between them, one style for every key
/// hint in the bar: ⌘ ⏎, tab, a command's shortcut. A key in `pressed` is down (⌘ while it's held).
struct BarKeys: View {
  let tokens: [String]
  var emphasized = false
  var pressed: Set<String> = []
  /// A colour on the glass of the pressed keys (a locked or held modifier: the accent); keys not in `pressed` never take
  /// it.
  var tint: Color? = nil

  var body: some View {
    // Drawn in one pass (`DrawnBarKeys`), unless `DEW_COMMAND_ROWS_OLD=1`.
    if CommandBarKeys.drawn {
      DrawnBarKeys(tokens: tokens, emphasized: emphasized, pressed: pressed, tint: tint)
    } else {
      HStack(spacing: 4) {
        ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
          BarKeycap(token: token, emphasized: emphasized, pressed: pressed.contains(token), tint: pressed.contains(token) ? tint : nil)
        }
      }
      // A key keeps its shape however tight its row is ("tab" stood on end in a crowded field).
      .fixedSize()
    }
  }
}

private struct BarKeycap: View {
  @Environment(\.colorScheme) private var colorScheme
  let token: String
  let emphasized: Bool
  let pressed: Bool
  let tint: Color?

  /// How tall the key's side shows under its top: the travel a press takes up.
  private static let travel: CGFloat = 2

  /// The shared key table (`KeyGlyph`): a saved "arrow.right" draws a right arrow, never the name.
  private var face: KeyGlyph.Face { KeyGlyph.face(for: token) }

  var body: some View {
    let dark = colorScheme == .dark
    let top = RoundedRectangle(cornerRadius: 5, style: .continuous)
    Group {
      switch face {
      case .symbol(let symbol):
        Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
      case .text(let text):
        Text(text).font(.system(size: 11, weight: .medium, design: .rounded))
      }
    }
    .foregroundStyle(emphasized ? Color.primary.opacity(0.85) : Color.secondary)
    .padding(.horizontal, 5)
    .frame(minWidth: 20, minHeight: 18)
    // The top: glass, lit from above and embossed as the selected page row.
    .background {
      top.fill(LinearGradient(colors: [Color.white.opacity(dark ? 0.17 : 0.95), Color.white.opacity(dark ? 0.06 : 0.55)],
                              startPoint: .top, endPoint: .bottom))
        // Tinted: the colour through the glass.
        .overlay { if let tint { top.fill(tint.opacity(dark ? 0.55 : 0.45)) } }
        .overlay { top.strokeBorder(Color.primary.opacity(dark ? 0.1 : 0.08), lineWidth: 0.5) }
        .embossed(!pressed, cornerRadius: 5)
    }
    // Pressed, the top travels down onto the side; nothing around it moves.
    .offset(y: pressed ? Self.travel : 0)
    .padding(.bottom, Self.travel)
    // The key's side, showing under its top.
    .background {
      RoundedRectangle(cornerRadius: 5.5, style: .continuous)
        .fill(Color.black.opacity(dark ? 0.4 : 0.14))
    }
    .opacity(emphasized ? 1 : 0.85)
    .animationWrapper(.spring(response: 0.22, dampingFraction: 0.82), value: pressed)
  }
}

/// A hairline round an agent's logo tile (`agent-…` assets), so a white or black tile keeps its edge on the card in
/// light and dark (the white tiles vanished in light mode).
private struct AgentLogoRim: View {
  let icon: IconSpec
  var body: some View {
    if case .asset(let name) = icon, name.hasPrefix("agent-") {
      RoundedRectangle(cornerRadius: 5, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
        .frame(width: 20, height: 20)
        .allowsHitTesting(false)
    }
  }
}

/// "Duplicate ⌘⏎" on the highlighted row of an open page: the word, then its keys. Held ⌘ presses its key in, tinted,
/// as ⌥ and ⇧ do in their chips; a click duplicates.
struct DuplicateHint: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let active: Bool
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Text("Duplicate")
          .font(.system(size: 12, weight: .regular))
          .foregroundColor(active || hovered ? .primary : .secondary)
          .lineLimit(1)
          .fixedSize()
        BarKeys(tokens: ["command", "\r"], emphasized: true, pressed: active ? ["command"] : [], tint: theme.accent)
      }
      .padding(.vertical, 3)
      .padding(.horizontal, 6)
      .background {
        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(hovered ? 0.06 : 0))
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.modifier)
    .cmdHover { hovered = $0 }
    // The hover fill reaches past the word; the word itself lines up with the row's other hints.
    .padding(.horizontal, -6)
    .accessibilityLabel("Duplicate")
    .accessibilityIdentifier("lazySearch.duplicate")
  }
}

/// What Tab does, in the field before ⌥ Replace and ⇧ Side Page and in their style: "⇥ Search Bookface" (as Arc has
/// "Search YouTube Tab" there). One hint for what Tab opens (`LazySearchModel.tabTarget`); a click does what Tab does.
struct FieldTabHint: View {
  let text: String
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      // Its key, then the word, as ⌥ Replace and ⇧ Side Page beside it.
      ChipKeyLabel(token: "tab", word: text, down: false, tint: nil)
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background {
          RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(hovered ? 0.06 : 0))
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(.modifier)
    .cmdHover { hovered = $0 }
    .animationWrapper(.fastSnap, value: hovered)
    .accessibilityLabel(text)
    .accessibilityIdentifier("lazySearch.tabHint")
  }
}

/// A field chip's label: its key as a glass keycap, then the word ("⌥ Replace"). Held or locked, the key is down and
/// tinted.
struct ChipKeyLabel: View {
  let token: String
  let word: String
  let down: Bool
  let tint: Color?
  /// Kept on (a double tap, a click): a little vibration as it locks.
  var locked = false
  @State private var shake: CGFloat = 0
  @State private var shaking: Task<Void, Never>?

  var body: some View {
    HStack(spacing: 7) {
      BarKeys(tokens: [token], emphasized: down, pressed: down ? [token] : [], tint: tint)
        .offset(x: shake)
        .onChange(of: locked) { _, isLocked in
          guard isLocked else { return }
          // Felt on a Force Touch trackpad, seen on the key.
          NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
          guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
          shaking?.cancel()
          shaking = Task { @MainActor in
            for x in [1.2, -1.0, 0.7, -0.4, 0] as [CGFloat] {
              withAnimation(Motion.scaled(.linear(duration: 0.03))) { shake = x }
              try? await Task.sleep(for: .seconds(Motion.duration(0.03)))
              guard !Task.isCancelled else { return }
            }
          }
        }
      Self.word(word, down: down)
    }
  }

  /// The chip's word.
  static func word(_ word: String, down: Bool) -> some View {
    Text(word)
      .kerning(0.3)
      .font(.system(.body, design: .default).weight(.medium))
      .lineLimit(1)
      // Never cut short: the typed text gives way first.
      .fixedSize()
      .foregroundColor(down ? .primary : .secondary)
  }
}
