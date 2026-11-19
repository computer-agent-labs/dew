import SwiftUI

/// The picker for a default whose extension Dew installs (Settings › Websites' ad blocker, Passwords & AutoFill's
/// password manager). Normal while nothing waits. Installing for the first time: the subtitle says so. Didn't install
/// (offline, the store or Chrome said no): the subtitle turns orange with ⚠︎ ("uBlock Origin Lite didn't install"), and
/// a slim orange strip under it, in the same row, says what happens meanwhile, with Try again; while that runs, a
/// spinner and "Installing…". Orange, not red: nothing is lost, and Dew tries again at the next launch.
public struct SettingsDefaultPicker: View {
  private let title: String
  private let subtitle: String
  private let install: DefaultExtensionInstall?
  private let meanwhile: String
  private let id: String
  @Binding private var selection: String
  private let choices: [DewChoice<String>]
  private let retry: () -> Void

  /// `meanwhile`: what happens until it's in ("Ads show until it's in."). `id`: E2E frames (`preferences.<id>`,
  /// `preferences.<id>.problem`, `preferences.button.<id>.retry`).
  public init(_ title: String, subtitle: String, install: DefaultExtensionInstall?, meanwhile: String, id: String,
              selection: Binding<String>, choices: [DewChoice<String>], retry: @escaping () -> Void) {
    self.title = title
    self.subtitle = subtitle
    self.install = install
    self.meanwhile = meanwhile
    self.id = id
    _selection = selection
    self.choices = choices
    self.retry = retry
  }

  public var body: some View {
    let problem = install?.hasFailed == true
    VStack(alignment: .leading, spacing: 0) {
      SettingsPicker(title, subtitle: rowSubtitle, warning: problem, selection: $selection, choices: choices)
        .e2eFrame("preferences.\(id)")
      if let install, problem {
        SettingsInstallProblem(meanwhile, isRetrying: install.isInstalling, id: id, retry: retry)
          .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
          .padding(.top, -2)
          .padding(.bottom, SettingsMetrics.rowVerticalPadding)
      }
    }
  }

  private var rowSubtitle: String {
    guard let install else { return subtitle }
    if install.hasFailed { return "\(install.name) didn't install" }
    return install.isInstalling ? "Installing \(install.name)…" : subtitle
  }
}

/// The strip under a default's row whose extension didn't install: what happens meanwhile and when Dew tries again,
/// with Try again (a spinner while it runs).
struct SettingsInstallProblem: View {
  let meanwhile: String
  let isRetrying: Bool
  let id: String
  let retry: () -> Void

  init(_ meanwhile: String, isRetrying: Bool, id: String, retry: @escaping () -> Void) {
    self.meanwhile = meanwhile
    self.isRetrying = isRetrying
    self.id = id
    self.retry = retry
  }

  var body: some View {
    HStack(alignment: .center, spacing: 10) {
      Text("\(meanwhile) Dew tries again next time it opens.")
        .font(SettingsMetrics.subtitleFont)
        .foregroundColor(Color.primary.opacity(0.75))
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 8)
      if isRetrying {
        HStack(spacing: 6) {
          ProgressView().controlSize(.mini)
          Text("Installing…").font(SettingsMetrics.subtitleFont).foregroundColor(SettingsMetrics.secondaryText)
        }
        .frame(minHeight: 22)
        .e2eFrame("preferences.\(id).installing")
      } else {
        SettingsButton("Try again", id: "\(id).retry", action: retry)
      }
    }
    .padding(.leading, 10)
    .padding(.trailing, 6)
    .padding(.vertical, 5)
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(SettingsMetrics.warningText.opacity(0.12)))
    .e2eFrame("preferences.\(id).problem")
  }
}
