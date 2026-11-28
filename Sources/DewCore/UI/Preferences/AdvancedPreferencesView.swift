import AppKit
import SwiftUI

/// Settings › Advanced (settings redesign, 2026-10-30): only what tunes speed and battery, and the experiments. The rows
/// it used to hold now live with their families: look rows in General, website rows in Websites, the keychain in
/// Passwords, the override modifier in Shortcuts, the translation language and the AI agents in AI. "Use Legacy Lazy Search" (never
/// available in this build) is gone. "Unload unused pages" and "Fade unloaded icons" stay side by side
/// (the fade shows what the unloading did).
struct AdvancedPreferencesView: View {
  let env: CommandEnvironment
  @State private var revision = 0
  @Environment(\.settingsSheets) private var sheets

  private func pref(_ key: AppPreference) -> Binding<Bool> {
    Binding(get: { _ = revision; return env.context.boolPreference(key) }, set: { env.context.setBoolPreference(key, $0); revision += 1 })
  }

  var body: some View {
    let ctx = env.context
    SettingsPage(id: "advanced") {
      SettingsGroup("Performance") {
        SettingsToggle("Unload unused pages", subtitle: "Pages you haven't used in a while unload to free up memory.",
                       isOn: pref(.enableAutomaticPageSuspension))
          .uiAnchor("settings.unload-unused-pages")
        SettingsToggle("Fade icons of unloaded pages", subtitle: "So you can see which pages are loaded.", isOn: pref(.onlyColorLoadedTabIcons))
          .uiAnchor("settings.fade-unloaded-icons")
        // Off, Always or When plugged in (`HighRefreshRate`). It switches at once on an engine with Chromium patch 0027;
        // otherwise it asks for a restart, as the switch did.
        SettingsPicker("High refresh rate (120 FPS)", subtitle: "On ProMotion displays. When plugged in uses 60 FPS on battery.",
                       id: "High refresh rate (120 FPS)",
                       selection: Binding(get: { _ = revision; return ctx.highRefreshRate }, set: { mode in
                         guard mode != ctx.highRefreshRate else { return }
                         let live = ctx.setHighRefreshRate(mode)
                         revision += 1
                         if !live {
                           if let sheets {
                             sheets.ask("preferencesChanged", AlertCatalogue.preferencesChangedQuestion(env: env))
                           } else {
                             env.modals.present(.modalAlert(AlertCatalogue.preferencesChanged(env: env, laterReturnsTo: .advanced), large: false))
                           }
                         }
                       }),
                       choices: HighRefreshRate.allCases.map { DewChoice($0.title, $0) })
          .uiAnchor("settings.high-refresh-rate")
        let hardwareAV1 = YouTubeVideoCodec.cachedHardwareDecodesAV1 ?? YouTubeVideoCodec.hardwareDecodesAV1
        SettingsToggle("Hardware video on YouTube",
                       subtitle: hardwareAV1 ? "This Mac already plays YouTube's AV1 in hardware."
                         : "Uses less battery. Reload YouTube to apply.",
                       disabled: hardwareAV1, isOn: pref(.preferHardwareVideoOnYouTube))
          .uiAnchor("settings.hardware-video-on-youtube")
        SettingsToggle("Preload top sites while typing",
                       subtitle: "Starts loading your top match in Lazy Search before you press Return. Off in private browsing.",
                       isOn: pref(.preloadTopSites))
          .uiAnchor("settings.preload-top-sites")
      }
      SettingsGroup("Experimental") {
        // Only for the accounts with its flag (`DewFlag.classicSidebar`).
        if ctx.showsClassicSidebar {
          SettingsToggle("Classic sidebar",
                         subtitle: "Keeps the sidebar as it is. Turn it off to try what's new: workspaces in a row under the title, and locked pages in their own section above Tidy and Clear.",
                         isOn: pref(.classicSidebar))
            .uiAnchor("settings.classic-sidebar")
        }
        SettingsToggle("Play protected video with WebKit",
                       subtitle: "Streaming sites open in a WebKit page, like Safari, so their protected video plays. If it can't play there, Dew tries Chromium, then offers Safari or Chrome.",
                       isOn: pref(.playProtectedVideoWithWebKit))
          .uiAnchor("settings.play-protected-video-with-webkit")
      }
      // Developer mode (`DeveloperMode`): only where its switch shows (a dev build, or an account with the flag).
      if ctx.showsDeveloperMode {
        SettingsGroup("Developer") {
          SettingsToggle("Developer mode", subtitle: "Adds a Developer menu and command bar section with tools for testing pages and extensions.",
                         isOn: pref(.developerMode))
            .uiAnchor("settings.developer-mode")
        }
        // Opened for the switch (`settingsScrollTarget`): the page scrolls to it, as General does to Theme.
        .overlay(alignment: .top) {
          SettingsScrollMark(active: env.settingsScrollTarget == "settings.developer-mode") { env.settingsScrollTarget = nil }
        }
      }
    }
  }
}

/// Settings › AI › "Your agents", under its switch (`DewConnectModel`): the dew command, then a switch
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
      // For E2E: once Dew has looked for agents, the rows here are in place (until then, rows below them move down).
      .e2eFrame(model.machine == nil ? "preferences.agents.notLooked" : "preferences.agents.found")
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

/// Settings › General › "Save downloads to": the folder (or "Ask each time") in a menu with "Other".
struct DownloadLocationRow: View {
  @Environment(Palette.self) private var palette: Palette?
  @Binding var folder: URL?
  let save: (URL?) -> Void

  private enum Choice: Hashable { case folder, other, ask }

  var body: some View {
    SettingsRow("Save downloads to") {
      DewPopUpPicker("Save downloads to", selection: Binding<Choice>(get: { folder != nil ? .folder : .ask }, set: choose), choices: [
        DewChoice((folder ?? Preferences.defaultDownloadsFolder).lastPathComponent, .folder, systemImage: "folder"),
        DewChoice("Other", .other),
        DewChoice("Ask each time", .ask, dividerBefore: true),
      ])
      .fixedSize()
      .frame(width: SettingsMetrics.pickerWidth, alignment: .trailing)
      .accessibilityLabel("Save downloads to")
      .accessibilityIdentifier("preferences.advanced.downloadLocation")
    }
    .uiAnchor("settings.downloads-folder")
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

