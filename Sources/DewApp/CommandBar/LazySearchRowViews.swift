import DewCore
import SwiftUI

/// Command-bar row: 45 pt, 16 pt glyph in a 20 pt box, 13 pt title/subtitle, keycaps,
/// and — when highlighted — the ⌘ secondary-action pill and the action text.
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
      IconGlyph(icon: icon, color: iconColor, font: .system(size: 16), size: 20,
                overrideHeight: icon.isIconLike ? 17 : nil, templateRendering: true, wantsAccent: wantsAccent)
        .smoothCornerRadius(option.icon.isIconLike ? 0 : 3)
        .rotationEffect(.degrees(icon == .symbol("safari") ? -90 : 0))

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
            ForEach(Array(keycaps.enumerated()), id: \.offset) { _, key in
              KeycapView(token: key, highlighted: highlighted, size: option.style.keycapSize, style: option.shiftOption ? .secondary : .plain,
                         filled: highlighted)
                .opacity(highlighted ? 1 : 0.5)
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
        HoveredSurface(tint: highlightColor).smoothCornerRadius(8)
      }
    }
    .padding(.horizontal, 8)
    .contentShape(Rectangle())
  }

  private func secondaryPill(_ secondary: LazySearchSecondaryAction) -> some View {
    HStack(spacing: 4) {
      Text(model.secondaryText(secondary))
        .foregroundColor(secondarySelected ? .primary : highlightColor.opacity(0.4))
        .fontWeight(.medium)
      Image(systemName: "command")
        .font(.body.weight(.semibold))
        .foregroundColor(secondarySelected ? .primary : highlightColor.opacity(0.4))
        .frame(width: 16, height: 16)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(highlightColor.opacity(secondarySelected ? 0.5 : 0.1).smoothCornerRadius(5))
    .compositingGroup()
    .cmdHover { model.manualUseSecondaryAction = $0 }
    .padding(.leading, 5)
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

  var body: some View {
    Button(action: toggle) {
      Text("\(modifier.symbol) \(modifier.shortText)")
        .font(.system(.body, design: .default).weight(.medium))
        .kerning(0.3)
        .lineLimit(1)
        .foregroundColor(hovered || locked || pressed ? (locked ? theme.background : color) : Color.secondary.opacity(0.3))
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .padding(2)
        .background(color.opacity(backgroundOpacity))
        .smoothCornerRadius(6)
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

