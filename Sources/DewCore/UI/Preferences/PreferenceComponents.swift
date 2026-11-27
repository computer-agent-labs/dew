import AppKit
import SwiftUI

/// A group label over a hand-built list (Settings › Shortcuts), in the same style as `SettingsGroup`'s label.
public struct PrefSectionHeader: View {
  public var title: String

  public init(title: String) {
    self.title = title
  }

  public var body: some View {
    Text(title)
      .font(SettingsMetrics.groupLabelFont)
      .foregroundColor(SettingsMetrics.secondaryText)
      .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
      .padding(.top, 4)
      .padding(.bottom, SettingsMetrics.labelSpacing)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Old `ToggleView(alignment: .fillSpace, titleSide: .left, smallToggle: true)`: icon + title (+ subtitle), a small
/// switch on the right, centred on the title's line. The subtitle starts under the title, in Settings' smaller grey.
/// `disabled` is the old `disabled:` argument (the switch shows `disabledValue` in grey); a `.disabled(_:)` modifier on
/// the row greys it but keeps the accent.
public struct PrefToggleRow: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }

  public var icon: String?
  public var iconRotation: Angle = .zero
  public let title: String
  public var subtitle: String?
  public var disabled = false
  public var disabledValue = false
  /// Grey label after the title, on its baseline (e.g. a count, or "Not available in this build").
  public var note: String?
  @Binding public var isOn: Bool

  public init(icon: String? = nil, iconRotation: Angle = .zero, title: String, subtitle: String? = nil, disabled: Bool = false,
              disabledValue: Bool = false, note: String? = nil, isOn: Binding<Bool>) {
    self.icon = icon
    self.iconRotation = iconRotation
    self.title = title
    self.subtitle = subtitle
    self.disabled = disabled
    self.disabledValue = disabledValue
    self.note = note
    _isOn = isOn
  }

  public var body: some View {
    HStack(alignment: .prefToggleTitle, spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        HStack(alignment: .firstTextBaseline) {
          if let icon {
            IconGlyph(icon: .symbol(icon), size: nil)
              .frame(width: 15, alignment: .leading)
              .rotationEffect(iconRotation)
          }
          Text(title)
            .font(SettingsMetrics.titleFont)
            .foregroundColor(.primary)
          if let note {
            Text(note)
              .font(SettingsMetrics.titleFont)
              .foregroundColor(SettingsMetrics.secondaryText)
          }
        }
        .alignmentGuide(.prefToggleTitle) { $0[VerticalAlignment.center] }
        if let subtitle, !subtitle.isEmpty {
          Text(subtitle)
            .font(SettingsMetrics.subtitleFont)
            .foregroundColor(SettingsMetrics.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, icon == nil ? 0 : 23)
        }
      }
      // All the width left of the switch (with a Spacer, a subtitle could wrap at half of it).
      .frame(maxWidth: .infinity, alignment: .leading)
      Toggle(isOn: Binding(get: { disabled ? disabledValue : isOn }, set: { isOn = $0 })) {}
        .toggleStyle(.switch)
        .controlSize(.small)
        .labelsHidden()
        .accentColor(disabled ? .secondary : theme.accent)
        .tint(disabled ? .secondary : theme.accent)
        .disabled(disabled)
        .alignmentGuide(.prefToggleTitle) { $0[VerticalAlignment.center] }
        .accessibilityLabel(title)
        .accessibilityIdentifier("preferences.toggle.\(title)")
        .e2eFrame("preferences.toggle.\(title)")
    }
  }
}

private extension VerticalAlignment {
  /// The middle of a `PrefToggleRow`'s title line, where its switch sits.
  enum PrefToggleTitle: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
  }

  static let prefToggleTitle = VerticalAlignment(PrefToggleTitle.self)
}

/// Icon + title / subtitle of a picker row: the icon sits on the title's first baseline, 15 pt wide.
public struct PrefRowLabel: View {
  public let icon: String
  public let title: String
  public var subtitle: String
  public var spacing: CGFloat?

  public init(icon: String, title: String, subtitle: String = "", spacing: CGFloat? = 3) {
    self.icon = icon
    self.title = title
    self.subtitle = subtitle
    self.spacing = spacing
  }

  public var body: some View {
    HStack(alignment: .firstTextBaseline) {
      IconGlyph(icon: .symbol(icon), size: nil)
        .frame(width: 15, alignment: .leading)
      VStack(alignment: .leading, spacing: spacing) {
        Text(title)
        if !subtitle.isEmpty {
          Text(subtitle).foregroundColor(.secondary)
        }
      }
    }
  }
}

/// Old `PreferencePickerView`: icon + title/subtitle on the left, a menu picker on the right.
public struct PrefPickerRow<Selection: Hashable, Content: View>: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }

  public let icon: String
  public let title: String
  public var subtitle: String = ""
  public var pickerWidth: CGFloat = 200
  @Binding public var selection: Selection
  @ViewBuilder public let content: () -> Content

  public init(icon: String, title: String, subtitle: String = "", pickerWidth: CGFloat = 200, selection: Binding<Selection>,
              @ViewBuilder content: @escaping () -> Content) {
    self.icon = icon
    self.title = title
    self.subtitle = subtitle
    self.pickerWidth = pickerWidth
    _selection = selection
    self.content = content
  }

  public var body: some View {
    HStack(spacing: 0) {
      PrefRowLabel(icon: icon, title: title, subtitle: subtitle)
      Spacer(minLength: 0)
      Picker("", selection: $selection, content: content)
        .accentColor(theme.accent)
        .pickerStyle(.menu)
        .frame(width: pickerWidth)
        .accessibilityLabel(title)
        .accessibilityIdentifier("preferences.picker.\(title)")
    }
  }
}

/// 13 pt search field with a magnifier and a clear button.
public struct PrefSearchField: View {
  public let placeholder: String
  @Binding public var text: String
  public var cornerRadius: CGFloat = 5
  /// The sheets' field: 24 pt, in the filled box Waypoints' and Site Search's fields use.
  public var compact = false

  public init(placeholder: String, text: Binding<String>, cornerRadius: CGFloat = 5, compact: Bool = false) {
    self.placeholder = placeholder
    _text = text
    self.cornerRadius = cornerRadius
    self.compact = compact
  }

  public var body: some View {
    if compact { compactBody } else { regularBody }
  }

  private var compactBody: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 12))
        .foregroundColor(.secondary)
        .accessibilityHidden(true)
      TextField(placeholder, text: $text)
        .textFieldStyle(.plain)
        .font(.system(size: 13))
      if !text.isEmpty {
        Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }
          .buttonStyle(.dewPlain)
          .accessibilityLabel("Clear")
      }
    }
    .padding(.horizontal, 8)
    .frame(height: 24)
    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
  }

  private var regularBody: some View {
    HStack(spacing: 5) {
      Image(systemName: "magnifyingglass").foregroundColor(.primary).accessibilityHidden(true)
      TextField(placeholder, text: $text)
        .textFieldStyle(.plain)
        .font(.system(size: 13))
    }
    .overlay(alignment: .trailing) {
      Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
        .padding(.horizontal, 3)
        .buttonStyle(.basic)
        .opacity(text.isEmpty ? 0 : 1)
        .accessibilityLabel("Clear")
        .accessibilityHidden(text.isEmpty)
    }
    .padding(5)
    .padding(.leading, 3)
    .padding(.vertical, 3)
    // The primary at 7 %, as Settings' own search box: the theme's background a step lighter read as a peach or blue
    // slab on Settings' glass under Magic (2026-11-26).
    .background(Color.primary.opacity(0.07))
    .smoothCornerRadius(cornerRadius)
  }
}

/// Grid tile of the Customize tab / onboarding.
public struct PrefGridTile: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  public let icon: IconSpec
  public let title: String
  /// Shown as the "?" icon's tooltip (Customize) rather than inline text. Markdown.
  public var help: String?
  /// Inline secondary text under the title (e.g. Syncing).
  public var text: String?
  /// Set: every tile is the same size whatever its text. It fills its grid column, the title takes one line and the
  /// text this many (kept free when there is none, longer text ends in "…"), so a row of tiles lines up (import grid).
  public var textLines: Int?
  /// Set: the title takes this many lines in every tile, kept free when it needs fewer, so the texts under titles of
  /// different lengths share a line (Account's narrower Sync tiles).
  public var titleLines: Int?
  public let selected: Bool
  public let action: () -> Void
  @State private var hovered = false

  public init(icon: IconSpec, title: String, help: String? = nil, text: String? = nil, textLines: Int? = nil,
              titleLines: Int? = nil, selected: Bool, action: @escaping () -> Void) {
    self.icon = icon
    self.title = title
    self.help = help
    self.text = text
    self.textLines = textLines
    self.titleLines = titleLines
    self.selected = selected
    self.action = action
  }

  @ViewBuilder private var titleText: some View {
    // Kept lines are the narrow tiles' (Account beside the card): a point smaller, so more titles take one line.
    let text = Text(title).font(.system(size: titleLines == nil ? 14 : 13, weight: .medium)).foregroundColor(.primary)
    if let titleLines {
      text.multilineTextAlignment(.center).lineLimit(titleLines, reservesSpace: true)
    } else {
      text.multilineTextAlignment(.center).lineLimit(textLines == nil ? nil : 1)
    }
  }

  public var body: some View {
    Button(action: action) {
      VStack(alignment: .center, spacing: 8) {
        HStack(spacing: 0) {
          Spacer()
          // Glyphs keep their natural size (a 28 pt emoji or `key.icloud.fill` is
          // wider and taller than 28 pt), images are 28 × 28 with rounded corners. Putting glyphs in a
          // 28 × 28 box and clipping it cut every emoji and symbol tile.
          IconGlyph(icon: icon, font: .system(size: 28), size: icon.isIconLike ? nil : 28, imageCornerRadius: 3)
            .frame(height: 28)
            .rotationEffect(.degrees(icon == .symbol("safari") ? -90 : 0))
          Spacer()
        }
        titleText
        if let textLines {
          // An empty Text takes no height even with reservesSpace, so a tile without text keeps its lines with a space.
          Text(text.flatMap { $0.isEmpty ? nil : $0 } ?? " ")
            .fontWeight(.light)
            .multilineTextAlignment(.center)
            .lineLimit(textLines, reservesSpace: true)
            .foregroundColor(.secondary)
        } else if let text, !text.isEmpty {
          Text(text)
            .fontWeight(.light)
            .multilineTextAlignment(.center)
            .foregroundColor(.secondary)
        }
      }
      .frame(maxWidth: textLines == nil ? nil : .infinity)
      .overlay(alignment: .topTrailing) {
        if let help, !help.isEmpty {
          Image(systemName: "questionmark.circle")
            .foregroundColor(.secondary)
            .font(.system(size: 16))
            .dewToolTip([DewToolTip(help, markdown: true)], kind: .info)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 15)
      .background(
        ZStack {
          theme.background.opacity(0.7)
          if hovered || selected { theme.accent.opacity(selected ? 0.4 : 0.2) }
        }
      )
      .smoothCornerRadius(10)
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .cmdHover { hovered = $0 }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// Red close circle of the Preferences header (old `AppVisibilityButton(color: .mildDanger, style: .colored, size: 12)`).
public struct PrefCloseButton: View {
  public let action: () -> Void
  @State private var hovered = false

  public init(action: @escaping () -> Void) { self.action = action }

  public var body: some View {
    Button(action: action) {
      ZStack {
        Circle().fill(Color.mildDanger).frame(width: 12, height: 12)
        Image(systemName: "multiply")
          .font(.system(size: 8, weight: .bold))
          .foregroundColor(.black.opacity(0.5))
          .blendMode(.multiply)
          .opacity(hovered ? 1 : 0)
      }
    }
    .buttonStyle(.dewPlain)
    .cmdHover { hovered = $0 }
    .accessibilityLabel("Close")
    .accessibilityIdentifier("preferences.close")
    .uiAnchor("preferences.close")
  }
}

/// "loading…" with the old animated ellipsis.
public struct LoadingEllipsisText: View {
  public let text: String
  public init(text: String) { self.text = text }
  public var body: some View {
    TimelineView(.periodic(from: .now, by: 0.4)) { context in
      let count = Int(context.date.timeIntervalSinceReferenceDate / 0.4) % 4
      Text(text + String(repeating: ".", count: count))
        .foregroundColor(.secondary)
    }
  }
}
