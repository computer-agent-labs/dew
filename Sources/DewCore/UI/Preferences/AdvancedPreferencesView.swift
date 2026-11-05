import AppKit
import SwiftUI

/// Settings › Advanced (settings redesign, 2026-10-30): only what tunes speed and battery, and the experiments. The rows
/// it used to hold now live with their families: look rows in General, website rows in Websites, the keychain in
/// Passwords, the override modifier in Shortcuts, the translation language in Dew Agent. "Use Legacy Lazy Search" (never
/// available in this build) is gone. "Unload unused pages" and "Fade unloaded icons" stay side by side
/// (the fade shows what the unloading did).
struct AdvancedPreferencesView: View {
  let env: CommandEnvironment
  @State private var revision = 0
  @State private var install = DewCommandInstall()
  @State private var connect = DewConnectModel()
  @State private var showsConnect = false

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
      SettingsGroup("Command line") {
        SettingsToggle("Control Dew from the command line",
                       subtitle: "The dew command, and agents you run with it, can open and read your pages, change settings and take screenshots.",
                       isOn: pref(.allowCommandLineControl))
        if revision >= 0, ctx.boolPreference(.allowCommandLineControl), install.isAvailable {
          DewCommandRow(install: install)
          if connect.isAvailable {
            SettingsRow("Connect your AI agents", subtitle: "So Claude Code, Codex, Claude Desktop and others can use Dew.") {
              SettingsButton(showsConnect ? "Hide" : "Connect…", id: "dewConnect") {
                showsConnect.toggle()
                if showsConnect { Task { await connect.load() } }
              }
            }
          }
        }
      }
      if showsConnect, ctx.boolPreference(.allowCommandLineControl) {
        DewConnectGroup(model: connect) { install.refresh() }
      }
    }
  }
}

/// Settings › Advanced › Command line: gets `dew` onto the PATH, or says how in Terminal when the button can't.
struct DewCommandRow: View {
  let install: DewCommandInstall

  private func shown(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

  var body: some View {
    switch install.state {
    case .notInstalled:
      SettingsRow("Install the dew command", subtitle: "So you can run it in Terminal. Or run this there: \(install.terminalCommand)") {
        SettingsButton("Install", id: "dewInstall") { Task { await install.install() } }
      }
    case .installed(let link, let pathLine?, _):
      SettingsRow("The dew command is installed at \(shown(link))", subtitle: "Add this to your shell profile, then open a new Terminal window: \(pathLine)") {
        SettingsButton("Copy", id: "dewCopyPathLine") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(pathLine, forType: .string)
        }
      }
    case .installed(let link, nil, let checkedPATH):
      SettingsRow("The dew command is installed at \(shown(link))",
                  subtitle: checkedPATH ? "Try dew status in Terminal." : "Try dew status in Terminal. If it isn't found, add \(shown(link.deletingLastPathComponent())) to your PATH.")
    case .failed(let message):
      SettingsRow("Couldn't install the dew command", subtitle: "\(message) Run this in Terminal to choose what to do: \(install.terminalCommand)") {
        SettingsButton("Try again", id: "dewInstall") { Task { await install.install() } }
      }
    }
  }
}

/// Settings › Advanced › "Connect your AI agents": a switch per agent found, saying what Connect does for it, the MCP
/// switch, and Connect / Disconnect (`DewConnectModel`).
struct DewConnectGroup: View {
  let model: DewConnectModel
  /// After a change: the dew command may be installed now.
  let changed: () -> Void

  var body: some View {
    SettingsGroup("AI agents") {
      if model.isLoading && model.machine == nil {
        SettingsRow("Looking for agents…")
      } else if model.detected.isEmpty {
        SettingsRow("No AI agents found on this Mac", subtitle: "Dew looks for Claude Code, Codex, Cursor, Gemini CLI, OpenCode, Windsurf, VS Code and Claude Desktop.")
      } else {
        ForEach(model.detected, id: \.self) { agent in
          SettingsToggle(agent.displayName, subtitle: model.summary(for: agent), id: "connect.\(agent.rawValue)",
                         isOn: Binding(get: { model.chosen.contains(agent) }, set: { on in
                           if on { model.chosen.insert(agent) } else { model.chosen.remove(agent) }
                         }))
        }
        SettingsToggle("MCP server for every agent", subtitle: model.mcpNote, id: "connect.mcp",
                       isOn: Binding(get: { model.mcpEverywhere }, set: { model.mcpEverywhere = $0 }))
        SettingsRow(model.result == nil ? "The dew command" : "Done", subtitle: model.status) {
          HStack(spacing: 8) {
            if model.canDisconnect {
              SettingsButton("Disconnect", id: "dewDisconnect") { model.disconnect(); changed() }
            }
            SettingsButton("Connect", prominent: true, id: "dewConnectApply") { model.connect(); changed() }
              .settingsUnavailable(!(model.plan?.changes ?? false) || (model.plan?.blocked ?? true))
          }
        }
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
