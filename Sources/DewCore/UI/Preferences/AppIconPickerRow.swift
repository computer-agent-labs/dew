import AppKit
import SwiftUI

/// Settings › General › Look's App icon choices, from the app (`AppIconController`): the Dew icon set's default and its
/// alternates, each a picture for Light mode and one for Dark mode.
public struct AppIconChoices {
  public struct Option: Identifiable {
    public let id: String
    public let title: String
    /// One short line under the title.
    public let detail: String
    public let light: NSImage?
    public let dark: NSImage?

    public init(id: String, title: String, detail: String, light: NSImage?, dark: NSImage?) {
      self.id = id
      self.title = title
      self.detail = detail
      self.light = light
      self.dark = dark
    }
  }

  public var options: [Option]
  /// The picked option's id.
  public var selected: () -> String
  public var select: (String) -> Void

  public init(options: [Option], selected: @escaping () -> String, select: @escaping (String) -> Void) {
    self.options = options
    self.selected = selected
    self.select = select
  }
}

/// The App icon row (2026-11-05): Theme's cards, 5 across, under Theme. Each card shows the icon's Light look over
/// a light half and its Dark look over a dark half, as the Dock shows it with the Mac in Light or Dark mode.
struct AppIconPickerRow: View {
  let choices: AppIconChoices
  @State private var selection: String
  @State private var hovered: String?

  init(choices: AppIconChoices) {
    self.choices = choices
    _selection = State(initialValue: choices.selected())
  }

  /// 5 across Theme's 716 pt, 10 pt apart.
  static let tileWidth: CGFloat = 135
  static let tilePadding: CGFloat = ThemePickerRow.tilePadding
  static var pictureWidth: CGFloat { tileWidth - 2 * tilePadding }
  /// Theme's pictures' height, so both rows' cards are as tall.
  static var pictureHeight: CGFloat { ThemePickerRow.pictureWidth * 69 / 130 }
  /// The icon's canvas in each half: the art is Apple's 824 / 1024 of it.
  static let iconSize: CGFloat = 56

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      SettingsRowText(title: "App icon", subtitle: "Dew's icon in the Dock while it's open, light or dark with your Mac.")
      HStack(spacing: 10) {
        ForEach(choices.options) { option in
          Button {
            selection = option.id
            choices.select(option.id)
          } label: { tile(option) }
            .buttonStyle(.dewPlain)
            .cmdHover { hovered = $0 ? option.id : nil }
            .accessibilityLabel("\(option.title) app icon")
            .accessibilityAddTraits(selection == option.id ? .isSelected : [])
            .accessibilityIdentifier("preferences.appIcon.\(option.id)")
            .e2eFrame("preferences.appIcon.\(option.id)")
        }
      }
    }
    .settingsRowPadding()
  }

  private func tile(_ option: AppIconChoices.Option) -> some View {
    let on = selection == option.id
    return VStack(alignment: .leading, spacing: 2) {
      picture(option)
      HStack(spacing: 0) {
        Text(option.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
        Spacer(minLength: 0)
        if on { SettingsChoiceCheck() }
      }
      .frame(height: 18)
      .padding(.top, 5)
      Text(option.detail).font(SettingsMetrics.subtitleFont).foregroundStyle(SettingsMetrics.secondaryText).lineLimit(1)
    }
    .padding(Self.tilePadding)
    .frame(width: Self.tileWidth)
    .settingsChoiceTile(on: on, hovered: hovered == option.id)
  }

  /// Light | Dark, as Theme's "Follows your Mac" swatch.
  private func picture(_ option: AppIconChoices.Option) -> some View {
    let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
    return HStack(spacing: 0) {
      half(option.light, Color(red: 0.95, green: 0.95, blue: 0.94))
      half(option.dark, Color(red: 0.13, green: 0.14, blue: 0.15))
    }
    .frame(width: Self.pictureWidth, height: Self.pictureHeight)
    .clipShape(shape)
    .overlay { shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) }
  }

  private func half(_ image: NSImage?, _ backdrop: Color) -> some View {
    ZStack {
      backdrop
      if let image {
        Image(nsImage: image).resizable().interpolation(.high).frame(width: Self.iconSize, height: Self.iconSize)
      }
    }
  }
}
