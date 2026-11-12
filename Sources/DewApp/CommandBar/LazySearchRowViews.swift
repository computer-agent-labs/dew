import DewCore
import SwiftUI

/// Command-bar row: 45 pt, glyph fitted in a 20 × 17 box (`CommandRowIcon`), 13 pt
/// title/subtitle, keycaps, and — when highlighted — the ⌘ secondary-action pill and the action text.
struct LazySearchRow: View {
  let model: LazySearchModel
  let option: LazySearchOption
  let highlighted: Bool
  let highlightColor: Color
  let actionText: String
  let highlight: HighlightState
  /// Magic colour scheme: the highlight uses the favicon's accent, extract it as soon as the favicon loads.
  var wantsAccent = false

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

      }
      .frame(maxWidth: .infinity, alignment: .leading)

      HStack(spacing: 0) {
        if let rightText = option.rightText {
          Text(rightText).foregroundColor(option.disabled ? .secondary.opacity(0.8) : .primary)
        }
        if let keycaps = option.keycaps {
          HStack(spacing: 0) {
            ForEach(Array(ShortcutModifiers.menuOrdered(keycaps).enumerated()), id: \.offset) { _, key in
              KeycapView(token: key, highlighted: highlighted, size: option.style.keycapSize, style: option.shiftOption ? .secondary : .plain,
                         filled: highlighted)
                // Unselected rows' caps are quieter, not gone (at 50 % of a 70 % secondary outline: about 1.4:1).
                .opacity(highlighted ? 1 : 0.8)
            }
          }
          .padding(.leading, 5)
        }
        if option.style == .standard, !option.disabled, highlighted {
          if let secondary = option.secondaryAction {
            secondaryPill(secondary)
          }
          HStack(spacing: 4) {
            Text(actionText)
              .foregroundColor(highlightColor.opacity(secondarySelected ? 0.3 : 1))
              .fontWeight(.medium)
            Image(systemName: "chevron.right")
              .font(.body.weight(.semibold))
              .foregroundColor(highlightColor.opacity(secondarySelected ? 0.3 : 1))
              .frame(width: 16, height: 16)
          }
          .padding(.leading, 15)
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
        HoveredSurface(tint: highlightColor).smoothCornerRadius(ModalOptionRow.highlightRadius)
      }
    }
    .padding(.horizontal, 8)
    .contentShape(Rectangle())
  }

  private func secondaryPill(_ secondary: LazySearchSecondaryAction) -> some View {
    HStack(spacing: 4) {
      // Not chosen: the row's secondary ink on the pill's accent tint. 40 % of the highlight colour sank into the tinted
      // row (a green New Page wallpaper in Magic).
      Text(model.secondaryText(secondary))
        .foregroundColor(secondarySelected ? .primary : .secondary)
        .fontWeight(.medium)
      // ⌘↩ runs it: ⌘ alone read as a key with nothing after it (dogfood, 2026-11-06).
      HStack(spacing: 1) {
        Image(systemName: "command")
        Image(systemName: "return")
      }
      .font(.body.weight(.semibold))
      .foregroundColor(secondarySelected ? .primary : .secondary)
      .frame(height: 16)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Command Return")
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(highlightColor.opacity(secondarySelected ? 0.5 : 0.1).smoothCornerRadius(5))
    .compositingGroup()
    .cmdHover { model.manualUseSecondaryAction = $0 }
    .padding(.leading, 5)
  }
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
      if highlighted { HoveredSurface(tint: highlightColor).smoothCornerRadius(ModalOptionRow.highlightRadius) }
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

/// Rows whose inputs are unchanged skip re-rendering when the list updates (their observed model state still updates
/// them).
extension LazySearchRow: Equatable {
  nonisolated static func == (lhs: LazySearchRow, rhs: LazySearchRow) -> Bool {
    MainActor.assumeIsolated {
      lhs.model === rhs.model && lhs.highlight === rhs.highlight && lhs.option == rhs.option && lhs.highlighted == rhs.highlighted
        && lhs.highlightColor == rhs.highlightColor && lhs.actionText == rhs.actionText && lhs.wantsAccent == rhs.wantsAccent
    }
  }
}

/// Section header (body, `secondary 0.8`, h20 / top 12 / bottom 5).
struct LazySearchSectionHeader: View {
  let title: String
  var body: some View {
    Text(verbatim: title)
      .foregroundColor(Color.secondary.opacity(0.8))
      .font(.body)
      .fontWeight(.regular)
      .padding(.horizontal, 20)
      .padding(.top, 12)
      .padding(.bottom, 5)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// "⌥ Replace" / "⇧ Split Screen" chip.
struct ModifierChip: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let modifier: LazySearchModifiers
  let locked: Bool
  let pressed: Bool
  let toggle: () -> Void
  @State private var hovered = false

  private var color: Color { modifier == .side ? theme.accentAlt : theme.accentHereModifier }

  private var backgroundOpacity: Double {
    if locked && pressed { return 1 }
    if locked { return 0.8 }
    if pressed { return 0.35 }
    if hovered { return 0.25 }
    return 0
  }

  /// The label's ink, made to read on what's under it: the modifier's colour on its tint, the frame colour on the locked
  /// fill (a light accent under a light frame colour in Magic), and the idle hint at secondary (it was 30 % of it, about
  /// 1.3:1).
  private var ink: Color {
    guard hovered || locked || pressed else { return .secondary }
    let fill = color.opacity(backgroundOpacity).flattened(over: theme.background)
    return (locked ? theme.background : color).readable(on: fill)
  }

  var body: some View {
    Button(action: toggle) {
      Text("\(modifier.symbol) \(modifier.shortText)")
        .font(.system(.body, design: .default).weight(.medium))
        .kerning(0.3)
        .lineLimit(1)
        .foregroundColor(ink)
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .padding(2)
        .background(color.opacity(backgroundOpacity))
        .smoothCornerRadius(6)
        // The whole chip takes the click, also at rest when its fill is clear.
        .contentShape(Rectangle())
    }
    .buttonStyle(.modifier)
    .cmdHover { hovered = $0 }
    .scaleEffect(pressed ? 0.97 : 0.9999)
    .animationWrapper(.fastSnap, value: locked)
    .animationWrapper(.fastSnap, value: pressed)
    .animationWrapper(.fastSnap, value: hovered)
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

