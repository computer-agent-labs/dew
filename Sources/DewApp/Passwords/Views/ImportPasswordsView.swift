import AppKit
import DewCore
import SwiftUI
import UniformTypeIdentifiers

/// `.importView(.passwords)`: "Import your passwords into Dew!" with export instructions
/// for Chrome (its own icon, as in the import grid) / Safari & the Passwords app (the Apple logo) / other, "Select file"
/// → open panel → "Importing N passwords to Dew" → "Passwords imported" + offer to delete the CSV.
struct ImportPasswordsView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: PasswordsSystem

  enum Source: String, CaseIterable { case chrome, safari, other }

  /// DevTools only (`--ui-scenario=importpasswords…`): the tab the dialog opens on.
  @MainActor static var scenarioSource: Source?

  @State private var source: Source = Self.scenarioSource ?? .safari
  @State private var hovered: Source?
  @State private var errorMessage: String?

  static func instructions(_ source: Source) -> String {
    switch source {
    case .chrome:
      return "Open Chrome and go to **Settings > Autofill and passwords > Google Password Manager > Settings > Export passwords**.\nReturn to Dew and select the file for import."
    case .safari:
      return "Open the **Passwords** app and in the menu bar choose **File > Export All Passwords to File…**\nReturn to Dew and select the file for import."
    case .other:
      return "If you have an **existing .csv** file containing your passwords, you can select it for import."
    }
  }

  static func note(_ source: Source) -> String? {
    switch source {
    case .other: return "For all Chromium based browsers (e.g. Brave, Vivaldi, Opera, Arc, Edge), see the Chrome instructions."
    case .chrome, .safari: return nil
    }
  }

  var body: some View {
    ModalDialogView(
      title: "Import your passwords into Dew!",
      icon: .symbol("key.fill"),
      buttons: [ModalButton(title: errorMessage ?? "Select file", style: .mainAction) { chooseFile() }]
    ) {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 3) {
          Text("Instructions for:").foregroundColor(.secondary).padding(.trailing, 2)
          sourceButton(.chrome, icon: chromeIcon)
          sourceButton(.safari, icon: .symbol("apple.logo"))
          sourceButton(.other, icon: .symbol("ellipsis"))
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 8)
        .animationWrapper(.easeInOut(duration: 0.1), value: hovered)
        .animationWrapper(.easeInOut(duration: 0.1), value: source)

        VStack(alignment: .leading, spacing: 7) {
          Text(LocalizedStringKey(Self.instructions(source)))
          if let note = Self.note(source) { Text(LocalizedStringKey(note)) }
        }
        .foregroundColor(.secondary)
      }
    }
  }

  /// Chrome's own icon, as the import grid shows it (`ImportSystem.icon(for:)`: the installed app's, else Dew's copy, else
  /// the stand-in symbol).
  private var chromeIcon: IconSpec {
    system.commands.importer?.icon(for: .chrome) ?? .symbol(ImportBrowser.chrome.iconFallback)
  }

  /// An app icon's artwork fills only about 80% of its canvas (the macOS icon grid's margin), so at the symbols' 23 pt
  /// box Chrome's logo looked ~3 pt smaller than the Apple logo and "…": 27 pt brings it to their optical size.
  static let chromeIconSize: CGFloat = 27

  private func sourceButton(_ value: Source, icon: IconSpec) -> some View {
    IconGlyph(icon: icon, font: .system(size: 20), size: value == .chrome ? Self.chromeIconSize : 23)
      .frame(width: 35, height: 35)
      .background(source == value ? theme.accent.opacity(0.3) : hovered == value ? theme.accent.opacity(0.1) : .clear)
      .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
      .contentShape(Rectangle())
      .onTapGesture { source = value }
      .cmdHover { hovered = $0 ? value : nil }
      .dewToolTip(value == .safari ? "Safari & Passwords app" : value.rawValue.capitalized)
      // Only an icon: VoiceOver reads the source's name.
      .accessibilityLabel(value == .safari ? "Safari & Passwords app" : value.rawValue.capitalized)
  }

  private func flash(_ text: String) {
    errorMessage = text
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(2))
      errorMessage = nil
    }
  }

  private func chooseFile() {
    let panel = NSOpenPanel()
    panel.title = "Choose your passwords .csv file"
    panel.message = "Please choose exported passwords file"
    panel.prompt = "Select file"
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.commaSeparatedText]
    panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    panel.isFloatingPanel = true
    panel.begin { response in
      MainActor.assumeIsolated {
        guard response == .OK, let url = panel.url else { return }
        load(url)
      }
    }
  }

  static func passwordCount(_ count: Int) -> String { "\(count) password\(count == 1 ? "" : "s")" }

  private func load(_ url: URL) {
    guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
      flash("Could not read file. Try again?")
      return
    }
    let parsed: PasswordCSV.Parsed
    do {
      parsed = try PasswordCSV.credentials(fromCSV: text)
    } catch {
      flash("File is invalid. Try again?")
      return
    }
    let rows = parsed.rows
    guard !rows.isEmpty else {
      flash("No passwords found in this file")
      return
    }
    let env = system.env
    env.modals.present(.sensitiveOperation(SensitiveOperation(
      title: nil, message: "Importing \(Self.passwordCount(rows.count)) to Dew", icon: nil,
      buttons: [ModalButton(title: "Continue?", style: .mainAction) { [system] in
        system.context.showToast(ToastRequest(title: "Importing credentials…", icon: "seal.fill", importance: .critical))
        Task { @MainActor in
          let result = await system.importLogins(rows)
          guard result.failed == 0 else {
            // Some didn't save: the file may be the only copy of those, so it stays.
            env.modals.present(.sensitiveOperation(SensitiveOperation(
              title: result.saved == 0 ? "Couldn't import passwords" : "Imported \(result.saved) of \(Self.passwordCount(rows.count))",
              message: result.firstFailure ?? "Keychain error",
              icon: .symbol("exclamationmark.triangle.fill"),
              buttons: [ModalButton(title: "OK", style: .mainAction) {}])))
            return
          }
          env.modals.present(.sensitiveOperation(SensitiveOperation(
            title: "Passwords imported",
            message: "Imported \(Self.passwordCount(result.saved)).\n\nWould you like to remove this file [\(url.lastPathComponent)]?",
            icon: .symbol("key.icloud"),
            buttons: [
              ModalButton(title: "Yes, please!", style: .mainAction) { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) },
              ModalButton(title: "Keep it for now", style: .cancelAction) {},
            ])))
        }
      }])))
  }
}
