import AppKit
import DewCore
import SwiftUI

/// Pinned section header of the Preferences tabs.
struct PrefSectionHeader: View {
  var title: String
  var background: Color

  var body: some View {
    Text(title)
      .font(SettingsMetrics.groupLabelFont)
      .foregroundColor(SettingsMetrics.secondaryText)
      .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
      .padding(.top, 4)
      .padding(.bottom, SettingsMetrics.labelSpacing)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(background)
  }
}

/// Old `ToggleView(alignment: .fillSpace, titleSide: .left, smallToggle: true)`: icon + title (+ subtitle), switch on
/// the right at 0.8 scale.
struct PrefToggleRow: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }

  var icon: String?
  var iconRotation: Angle = .zero
  let title: String
  var subtitle: String?
  var disabled = false
  @Binding var isOn: Bool

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      VStack(alignment: .leading, spacing: 3) {
        HStack {
          if let icon {
            IconGlyph(icon: .symbol(icon), size: nil)
              .frame(width: 15, alignment: .leading)
              .rotationEffect(iconRotation)
          }
          Text(title)
            .foregroundColor(.primary)
            .fontWeight(.regular)
        }
        if let subtitle, !subtitle.isEmpty {
          Text(subtitle)
            .foregroundColor(.secondary)
            .padding(.leading, 23)
        }
      }
      Spacer()
      Toggle(isOn: $isOn) {}
        .toggleStyle(.switch)
        .accentColor(disabled ? .secondary : theme.accent)
        .tint(disabled ? .secondary : theme.accent)
        .scaleEffect(0.8, anchor: .trailing)
        .disabled(disabled)
    }
  }
}

/// Old `PreferencePickerView`: icon + title/subtitle on the left, a menu picker on the right.
struct PrefPickerRow<Selection: Hashable, Content: View>: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }

  let icon: String
  let title: String
  var subtitle: String = ""
  var pickerWidth: CGFloat = 200
  @Binding var selection: Selection
  @ViewBuilder let content: () -> Content

  var body: some View {
    HStack(spacing: 0) {
      HStack(alignment: .firstTextBaseline) {
        IconGlyph(icon: .symbol(icon), size: nil)
          .frame(width: 15, alignment: .leading)
        VStack(alignment: .leading, spacing: 3) {
          Text(title)
          if !subtitle.isEmpty {
            Text(subtitle).foregroundColor(.secondary)
          }
        }
      }
      Spacer(minLength: 0)
      Picker("", selection: $selection, content: content)
        .accentColor(theme.accent)
        .pickerStyle(.menu)
        .frame(width: pickerWidth)
    }
  }
}

/// 13 pt search field with a magnifier and a clear button.
struct PrefSearchField: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let placeholder: String
  @Binding var text: String
  var cornerRadius: CGFloat = 5

  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: "magnifyingglass").foregroundColor(.primary)
      TextField(placeholder, text: $text)
        .textFieldStyle(.plain)
        .font(.system(size: 13))
    }
    .overlay(alignment: .trailing) {
      Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
        .padding(.horizontal, 3)
        .buttonStyle(.basic)
        .opacity(text.isEmpty ? 0 : 1)
    }
    .padding(5)
    .padding(.leading, 3)
    .padding(.vertical, 3)
    .background(theme.background.highlighted(.low))
    .smoothCornerRadius(cornerRadius)
  }
}

/// Grid tile of the Customize tab / onboarding.
struct PrefGridTile: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let icon: IconSpec
  let title: String
  /// Shown as a "?" help popover (Customize) rather than inline text.
  var help: String?
  let selected: Bool
  let action: () -> Void
  @State private var hovered = false
  @State private var showHelp = false

  var body: some View {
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
        Text(title)
          .font(.system(size: 14, weight: .medium))
          .multilineTextAlignment(.center)
          .foregroundColor(.primary)
      }
      .overlay(alignment: .topTrailing) {
        if let help, !help.isEmpty {
          Image(systemName: "questionmark.circle\(showHelp ? ".fill" : "")")
            .foregroundColor(.secondary)
            .font(.system(size: 16))
            .cmdHover { showHelp = $0 }
            .popover(isPresented: $showHelp, arrowEdge: .bottom) {
              Text(LocalizedStringKey(help))
                .lineLimit(nil)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(width: 300, alignment: .center)
                .padding(.horizontal, 15)
                .padding(.vertical, 10)
                .background(theme.background.padding(-20))
            }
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
    .buttonStyle(.plain)
    .cmdHover { hovered = $0 }
  }
}

/// Red close circle of the Preferences header (old `AppVisibilityButton(color: .mildDanger, style: .colored, size: 12)`).
struct PrefCloseButton: View {
  let action: () -> Void
  @State private var hovered = false
  var body: some View {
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
    .buttonStyle(.plain)
    .cmdHover { hovered = $0 }
  }
}
