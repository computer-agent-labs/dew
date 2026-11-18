import SwiftUI

/// A sheet over the Settings sheet. Settings stays open under it, blurred, dimmed and out of reach; closing the sheet
/// leaves Settings on the same tab. Any tab opens one through `\.settingsSheets`. It's the one way Settings shows a
/// sub-view: Waypoints, Website data, Site Search, Agent access, and every question a Settings row asks.
///
/// It's Settings' own layer (`PreferencesModalView`), not a second modal in `ModalCenter`: `ModalCenter` keeps one modal,
/// and Settings is it. Esc and a click on the window's backdrop reach the sheet first through
/// `ModalCenter.childClickOut`, which Settings sets while a sheet is up.
public struct SettingsSheet: Identifiable {
  public enum Kind {
    /// A panel of rows: a title and ✕ on top, `content` under them (it scrolls itself when it needs to), then `footer`.
    case panel(title: String, content: AnyView, footer: AnyView?)
    /// A confirmation, in the app's alert look (`PreferencesModalView.dialog`). Like the alert it replaces, a click
    /// outside does nothing and Esc runs its Cancel button.
    case dialog(SensitiveOperation)
    /// Dew's sign-in card (`PreferencesModalView.signIn`, from the app), over Settings: it replaced Settings
    /// (Sign in as a sheet, Import stays its own window). Esc and a click outside close it, as they closed
    /// the card before.
    case signIn
  }

  public let id: String
  public let kind: Kind
  /// This presentation of the sheet (another of the same `id` is another token).
  public let token = UUID()
  /// A grey line under the title: what the sheet is for (it was each sub-page's intro line).
  public var subtitle: String?
  /// The sub-page it shows, for `dew ui state` (`ModalCenter.shownPreferencesCategory`).
  public var category: PreferencesCategory?
  /// Runs after the sheet closes, however it closes (✕, Esc, a click outside, a dialog's button).
  public var onClose: (() -> Void)?

  public init(id: String, kind: Kind, onClose: (() -> Void)? = nil) {
    self.id = id
    self.kind = kind
    self.onClose = onClose
  }

  /// A panel whose content and footer are views.
  public static func panel(id: String, title: String, subtitle: String? = nil, category: PreferencesCategory? = nil,
                           onClose: (() -> Void)? = nil, @ViewBuilder content: () -> some View) -> SettingsSheet {
    var sheet = SettingsSheet(id: id, kind: .panel(title: title, content: AnyView(content()), footer: nil), onClose: onClose)
    sheet.subtitle = subtitle
    sheet.category = category
    return sheet
  }

  public static func panel(id: String, title: String, subtitle: String? = nil, onClose: (() -> Void)? = nil,
                           @ViewBuilder content: () -> some View, @ViewBuilder footer: () -> some View) -> SettingsSheet {
    var sheet = SettingsSheet(id: id, kind: .panel(title: title, content: AnyView(content()), footer: AnyView(footer())), onClose: onClose)
    sheet.subtitle = subtitle
    return sheet
  }
}

/// Opens and closes the sheet over Settings. Nil outside Settings.
@MainActor
public struct SettingsSheetPresenter {
  public let present: (SettingsSheet) -> Void
  public let close: () -> Void
}

extension SettingsSheetPresenter {
  /// Dew's sign-in card over Settings.
  public func signIn() {
    present(SettingsSheet(id: "signIn", kind: .signIn))
  }

  /// A question over Settings (it used to be an alert that closed Settings). `onClose` runs after any of its buttons.
  public func ask(_ id: String, _ operation: SensitiveOperation, onClose: (() -> Void)? = nil) {
    present(SettingsSheet(id: id, kind: .dialog(operation), onClose: onClose))
  }
}

extension EnvironmentValues {
  @Entry public var settingsSheets: SettingsSheetPresenter? = nil
  /// Inside a sheet's content: a sub-page leaves out what the sheet shows itself (its intro line moves to the subtitle).
  @Entry var settingsInSheet = false
}

enum SettingsSheetMetrics {
  /// Every panel is one size, so they read as one family: as wide as Settings' cards, and as
  /// tall as the page less 14 pt. Lists scroll inside; a footer sits at the bottom.
  static let panelWidth: CGFloat = 744
  static let panelHeight: CGFloat = 456
  /// Settings behind a sheet: blurred so its text can't be read, then dimmed a little.
  static let blurRadius: CGFloat = 7  // reduced a little (was 12)
  static let dimOpacity: CGFloat = 0.12
}

/// A panel sheet: title and ✕, the content, the footer, on Settings' surface.
struct SettingsPanelSheet: View {
  @Environment(Palette.self) private var palette: Palette?
  let title: String
  let content: AnyView
  let footer: AnyView?
  var subtitle: String?
  let surface: AnyView?
  let close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top, spacing: 10) {
        VStack(alignment: .leading, spacing: 3) {
          Text(title)
            .font(.system(size: 15, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
          if let subtitle {
            Text(subtitle)
              .font(.system(size: 12))
              .foregroundColor(SettingsMetrics.secondaryText)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        Spacer(minLength: 8)
        Button(action: close) {
          Image(systemName: "xmark")
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(.secondary)
            // On the cards' right edge, mirroring the title's left inset.
            .frame(width: 24, height: 24, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dewPlain)
        .dewToolTip("Close")
        .accessibilityLabel("Close")
        .accessibilityIdentifier("preferences.sheet.close")
        .e2eFrame("preferences.sheet.close")
      }
      .padding(.horizontal, 20)
      .padding(.top, 16)
      .padding(.bottom, 12)
      content
        .environment(\.settingsInSheet, true)
        .padding(.horizontal, 20)
        .frame(maxHeight: .infinity, alignment: .top)
      if let footer {
        footer
          .padding(.horizontal, 20)
          .padding(.top, 12)
      }
      // Content that doesn't fill the sheet (no stretching card) keeps the footer at the bottom.
    }
    .padding(.bottom, 20)
    .frame(width: SettingsSheetMetrics.panelWidth, height: SettingsSheetMetrics.panelHeight, alignment: .top)
    .background { if let surface { surface } else { CommandTheme(palette).background } }
    .panelOverlay(showOverlay: true, cornerRadius: SettingsMetrics.sheetRadius)
    // An edge that holds against the blurred Settings in dark mode too.
    .overlay(RoundedRectangle(cornerRadius: SettingsMetrics.sheetRadius, style: .continuous)
      .strokeBorder(Color.primary.opacity(0.12)).allowsHitTesting(false))
    .compositingGroup()
    .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
    .e2eFrame("preferences.sheet")
  }
}

