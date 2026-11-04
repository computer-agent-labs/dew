import AppKit
import SwiftUI

/// Settings › Advanced (settings redesign, 2026-10-30): only what tunes speed and battery, and the experiments. The rows
/// it used to hold now live with their families: look rows in General, website rows in Websites, the keychain in
/// Passwords, the override modifier in Shortcuts, the translation language in Dew Agent. "Use Legacy Lazy Search" (never
/// available in this build) is gone. "Unload unused pages" and "Fade unloaded icons" stay side by side
/// (the fade shows what the unloading did).
struct AdvancedPreferencesView: View {
  let env: CommandEnvironment
  /// Opens a sub-page (Agent access).
  let navigate: (PreferencesCategory) -> Void
  @State private var revision = 0
  @State private var connect = DewConnectModel()

  private func pref(_ key: AppPreference) -> Binding<Bool> {
    Binding(get: { _ = revision; return env.context.boolPreference(key) }, set: { env.context.setBoolPreference(key, $0); revision += 1 })
  }

  var body: some View {
    let ctx = env.context
    SettingsPage(id: "advanced") {
      SettingsGroup("Performance") {
        SettingsToggle("Unload unused pages", subtitle: "Pages you haven't used in a while unload to free up memory.",
                       isOn: pref(.enableAutomaticPageSuspension))
        SettingsToggle("Fade icons of unloaded pages", subtitle: "So you can see which pages are loaded.", isOn: pref(.onlyColorLoadedTabIcons))
        SettingsToggle("High refresh rate (120 FPS)", subtitle: "On ProMotion displays. Takes effect after a restart.",
                       isOn: Binding(get: { _ = revision; return !ctx.boolPreference(.prefer60FPS) }, set: { value in
                         ctx.setBoolPreference(.prefer60FPS, !value)
                         revision += 1
                         env.modals.present(.modalAlert(AlertCatalogue.preferencesChanged(env: env, laterReturnsTo: nil), large: false))
                       }))
        SettingsToggle("Hardware video on YouTube",
                       subtitle: YouTubeVideoCodec.hardwareDecodesAV1 ? "This Mac already plays YouTube's AV1 in hardware."
                         : "Uses less battery. Reload YouTube to apply.",
                       disabled: YouTubeVideoCodec.hardwareDecodesAV1, isOn: pref(.preferHardwareVideoOnYouTube))
      }
      // One switch for the dew command and the agents that use it; on, the agents' rows under it (2026-11-04).
      SettingsGroup("AI agents") {
        SettingsToggle("Allow AI agents and the dew command",
                       subtitle: connect.switchSubtitle(isOn: revision >= 0 && ctx.boolPreference(.allowCommandLineControl)), id: "commandLine",
                       isOn: pref(.allowCommandLineControl))
        if revision >= 0, ctx.boolPreference(.allowCommandLineControl), connect.isAvailable {
          DewAgentRows(model: connect)
        }
        // Only once an agent has asked: with no answers there's nothing to see there.
        if revision >= 0, ctx.boolPreference(.allowCommandLineControl), let grants = AgentGrantStore.current, !grants.grants.isEmpty {
          SettingsLinkRow("Agent access", subtitle: AgentAccessView.summary(grants), id: "advanced.agentAccess") { navigate(.agentAccess) }
        }
      }
      .padding(.bottom, 16)
      // On: every agent's settings, and the login shell's variables. Off: only whether one is still connected.
      .task(id: ctx.boolPreference(.allowCommandLineControl)) {
        guard connect.isAvailable else { return }
        if ctx.boolPreference(.allowCommandLineControl) { await connect.load() } else { connect.glance() }
      }
    }
  }
}

/// Settings › Advanced › "AI agents", under its switch (`DewConnectModel`): the dew command, then a switch
/// per place Dew writes that connects or disconnects it at once, then the MCP server for the agents that have a shell.
struct DewAgentRows: View {
  let model: DewConnectModel

  var body: some View {
    if model.isLoading && model.machine == nil {
      SettingsRow("Looking for agents…")
    } else {
      SettingsRow("dew command", subtitle: model.commandStatus) {
        if model.canInstallCommand {
          SettingsButton("Install", id: "dewConnectInstall") { model.installCommand() }
        } else if let line = model.pathLine {
          SettingsButton("Copy", id: "dewCopyPathLine") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(line, forType: .string)
          }
        }
      }
      if model.rows.isEmpty {
        SettingsRow("No AI agents found", subtitle: "Dew looks for Claude Code, Codex, Cursor and others.")
      }
      ForEach(model.rows) { row in
        SettingsToggle(row.title, subtitle: model.subtitle(for: row), id: "connect.\(row.id)", disabled: row.problem != nil, disabledValue: row.connected,
                       isOn: Binding(get: { row.connected }, set: { model.set(row, connected: $0) }))
      }
      if model.rows.contains(where: { $0.kind == .skill }) {
        SettingsToggle("MCP server for all agents", subtitle: model.mcpNote, id: "connect.mcp",
                       isOn: Binding(get: { model.mcpEverywhere }, set: { model.setMCPEverywhere($0) }))
      }
    }
  }
}

/// Settings › General › "Save downloads to": the folder (or "Ask each time") in a menu with "Other…".
struct DownloadLocationRow: View {
  @Environment(Palette.self) private var palette: Palette?
  @Binding var folder: URL?
  let save: (URL?) -> Void

  private enum Choice: Hashable { case folder, other, ask }

  var body: some View {
    SettingsRow("Save downloads to") {
      Picker("", selection: Binding<Choice>(get: { folder != nil ? .folder : .ask }, set: choose)) {
        HStack {
          Image(systemName: "folder")
          Text((folder ?? Preferences.defaultDownloadsFolder).lastPathComponent)
        }
        .tag(Choice.folder)
        Text("Other…").tag(Choice.other)
        Divider()
        Text("Ask each time").tag(Choice.ask)
      }
      .pickerStyle(.menu)
      .labelsHidden()
      .fixedSize()
      .frame(width: SettingsMetrics.pickerWidth, alignment: .trailing)
      .accessibilityLabel("Save downloads to")
      .accessibilityIdentifier("preferences.advanced.downloadLocation")
    }
  }

  private func choose(_ choice: Choice) {
    switch choice {
    case .folder:
      let chosen = folder ?? Preferences.defaultDownloadsFolder
      folder = chosen
      save(chosen)
    case .ask:
      folder = nil
      save(nil)
    case .other:
      // An open panel with the message "Choose a new downloads folder".
      let panel = DownloadFolderPanel.make(message: "Choose a new downloads folder", directory: folder)
      panel.begin { response in
        MainActor.assumeIsolated {
          guard response == .OK, let url = panel.url else { return }
          folder = url
          save(url)
        }
      }
    }
  }
}

/// A folder chooser that opens on the current download folder.
public enum DownloadFolderPanel {
  @MainActor
  public static func make(message: String, directory: URL?) -> NSOpenPanel {
    let panel = NSOpenPanel()
    panel.message = message
    panel.prompt = "Select"
    panel.showsResizeIndicator = false
    panel.showsHiddenFiles = false
    panel.showsToolbarButton = false
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.directoryURL = directory ?? Preferences.defaultDownloadsFolder
    panel.canCreateDirectories = true
    panel.isFloatingPanel = true
    return panel
  }
}
