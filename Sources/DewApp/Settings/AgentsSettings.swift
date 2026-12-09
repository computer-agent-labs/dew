import AppKit
import DewCore

/// What Settings keeps for the outside agents' settings while its page is up (`AgentsSettings`): who's connected
/// (`DewConnectModel`), and which value of the switch it last looked for agents under.
@MainActor
final class AgentsSettingsState {
  let connect = DewConnectModel()
  var agentsLoadedFor: Bool?
}

/// The outside agents' settings, the same in both builds: "Let agents control Dew" (Manage, while it's on, opens
/// Connected agents, with Full access at its top), and Agent access once an agent has asked. Settings › AI shows them as its Outside agents group; a
/// build without AI, which has no AI tab, shows the same group in Advanced (`PreferencesCategory.agentAccessHost`).
@MainActor
enum AgentsSettings {
  /// The allow switch's line: off, who; on, how many are connected (or what's in the way).
  static func agentsLine(_ connect: DewConnectModel, allowed: Bool) -> String {
    guard allowed, connect.isAvailable else { return "Claude Code, Codex, Cursor and others, through the dew command." }
    if connect.isLoading && connect.machine == nil { return "Looking for agents…" }
    let connected = connect.rows.filter(\.connected).count
    if connected > 0 { return "\(connected) connected" }
    if connect.canInstallCommand { return "Install the dew command to connect." }
    return connect.pathLine != nil ? "Add the dew command to your PATH." : "None connected"
  }

  /// Let agents control Dew (Manage while it's on, and turning it on here: Full access and the agents,
  /// `connectedAgentsSheet`), then `extra`
  /// (Settings › AI's "Continue agents after restarts"), then Agent access once an agent has asked.
  static func group(env: CommandEnvironment, app: AppState, state: AgentsSettingsState, title: String?, footer: String?,
                    extra: [Settings.Row] = [], navigate: @escaping (PreferencesCategory) -> Void) -> Settings.Group {
    let ctx = env.context
    let connect = state.connect
    let allowed = ctx.boolPreference(.allowCommandLineControl)
    // `.task(id: allowCommandLineControl)`: on, every agent's settings; off, only whether one is still connected.
    if connect.isAvailable, state.agentsLoadedFor != allowed {
      state.agentsLoadedFor = allowed
      if allowed { Task { @MainActor in await connect.load() } } else { connect.glance() }
    }
    var allow = Settings.Row(title: AgentSwitchText.title, subtitle: agentsLine(connect, allowed: allowed),
                             control: .toggle(id: "commandLine", disabled: false, disabledValue: false, get: { ctx.boolPreference(.allowCommandLineControl) },
                                              set: { on in
                                                let was = ctx.boolPreference(.allowCommandLineControl)
                                                ctx.setBoolPreference(.allowCommandLineControl, on)
                                                // The person turned it on here: Connected agents opens at once, as Manage
                                                // does, to connect their agents. Set any other way (the dew command, Dew
                                                // Agent, a sync, at launch) it doesn't: those never come through this switch.
                                                // Read back after the write: a switch whose seal the Keychain won't take
                                                // goes back off, and nothing opens over it.
                                                guard !was, ctx.boolPreference(.allowCommandLineControl), !AgentInput.isActive else { return }
                                                PreferencesView.sheets(for: env)?.present(sheet: connectedAgentsSheet(app: app, state: state))
                                              }))
    // Manage whenever agents are let in: its sheet holds Full access, which must be reachable even where Dew can't look
    // for agents (no dew command of its own to offer).
    if allowed {
      // For E2E: once Dew has looked for agents, the line and Connected agents' rows are in place.
      if connect.isAvailable { allow.frameID = connect.machine == nil ? "preferences.agents.notLooked" : "preferences.agents.found" }
      allow.sideButton = .init(title: "Manage", id: "agents.manage") {
        PreferencesView.sheets(for: env)?.present(sheet: connectedAgentsSheet(app: app, state: state))
      }
    }
    var rows = [allow]
    rows += extra
    // Only once an agent has asked; Dew Agent's answers with Allow agents off too (they stay whatever that says).
    if let grants = AgentGrantStore.current, !grants.grants.isEmpty, allowed || grants.hasDewAgentAnswers {
      rows.append(Settings.Row(title: "Agent access", subtitle: "Choose which sites each agent can use.",
                               control: .link(value: nil, id: "advanced.agentAccess") { navigate(.agentAccess) }))
    }
    return Settings.Group(title: title, footer: footer, rows: rows, bottom: 16)
  }

  /// Full access's line, in Connected agents.
  static let fullAccessLine = "Agents can change settings, answer Dew's confirmations, go past certificate warnings and read cookies."
  /// Connected agents' first group's label: what agents may do beyond pages.
  static let whatAgentsCanDoGroup = "What agents can do"
  /// Its second group's label: the dew command and the agents found.
  static let agentsOnThisMacGroup = "Agents on this Mac"

  /// Connected agents (Manage on Let agents control Dew): first Full access, what agents may do beyond pages
  /// (`OutsideAgentAccess`, changed here alone, never from dew); then the dew command, each agent found with its switch
  /// (or that none was), Replace for a skill the person changed, and in a build with it the MCP server for every agent
  /// (`DewAgentRows`). Where Dew can't look for agents (`DewConnectModel.isAvailable`), Full access alone.
  static func connectedAgentsSheet(app: AppState, state: AgentsSettingsState) -> SettingsSheet {
    let connect = state.connect
    let content = SettingsPage(app: app, id: "connectedAgents") {
      let fullAccess = Settings.Row(title: "Full access", subtitle: fullAccessLine,
                                    control: .toggle(id: "agentsFullAccess", disabled: false, disabledValue: false,
                                                     get: { app.boolPreference(.agentsFullAccess) },
                                                     set: { app.setBoolPreference(.agentsFullAccess, $0) }))
      var groups = [Settings.Group(title: whatAgentsCanDoGroup, footer: nil, rows: [fullAccess])]
      guard connect.isAvailable else { return groups }
      var rows: [Settings.Row] = []
      if connect.isLoading && connect.machine == nil {
        rows.append(Settings.Row(title: "Looking for agents…"))
      } else {
        var control: Settings.Control = .none
        if connect.canInstallCommand {
          control = .button(title: "Install", prominent: false, id: "dewConnectInstall") { connect.installCommand() }
        } else if let line = connect.pathLine {
          control = .button(title: "Copy", prominent: false, id: "dewCopyPathLine") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(line, forType: .string)
          }
        }
        rows.append(Settings.Row(title: "dew command", subtitle: connect.commandStatus, control: control,
                                 frameID: "preferences.agents.command"))
        if connect.rows.isEmpty {
          rows.append(Settings.Row(title: "No AI agents found",
                                   subtitle: "Install an agent, then come back here. Or run dew skill install."))
        }
        for row in connect.rows {
          rows.append(Settings.Row(title: row.title, subtitle: connect.subtitle(for: row),
                                   control: .toggle(id: "connect.\(row.id)", disabled: row.problem != nil, disabledValue: row.connected,
                                                    get: { row.connected }, set: { connect.set(row, connected: $0) })))
        }
        // Plain copies of the skill the person changed: launches leave them, so Replace is here (`DewSkillCopies`).
        for copy in connect.editedCopies {
          rows.append(Settings.Row(title: connect.title(for: copy), subtitle: connect.subtitle(for: copy),
                                   control: .button(title: "Replace", prominent: false, id: "dewSkillReplace.\(connect.title(for: copy))") {
                                     connect.replace(copy)
                                   }))
        }
        if connect.rows.contains(where: { $0.kind == .skill }) {
          rows.append(Settings.Row(title: "MCP server for all agents", subtitle: connect.mcpNote,
                                   control: .toggle(id: "connect.mcp", disabled: false, disabledValue: false, get: { connect.mcpEverywhere },
                                                    set: { connect.setMCPEverywhere($0) })))
        }
      }
      groups.append(Settings.Group(title: agentsOnThisMacGroup, footer: nil, rows: rows))
      return groups
    }
    var sheet = SettingsSheet(id: AISettingsSheets.connectedAgents, kind: .panel(title: "Connected agents", content: content, footer: nil))
    // What to do here: turn an agent on. Where Dew can't look for agents, the sheet is Full access alone.
    sheet.subtitle = connect.isAvailable ? "Turn on an agent to give it Dew's skill. Each asks before it uses a page."
      : "Agents can open, read and control pages. Each asks first."
    return sheet.sized(to: content)
  }
}
