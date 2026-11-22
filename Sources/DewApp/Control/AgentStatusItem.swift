import AppKit
import DewCore
import SwiftUI

/// The agents active lately, with Stop: an item in the menu bar, there only while
/// an agent has acted in the last `AgentPresence.listedFor`, is stopped, or has a question open. The menu bar because
/// agents mostly drive Dew while the person works in another app, with Dew covered or hidden: it's the one place that's
/// on screen then, without bringing Dew forward. Its panel is `AgentsPanel`. Test launches don't show it: the menu bar is
/// the Mac's screen (the panel is tested on its own).
@MainActor
final class AgentStatusItem: NSObject {
  static let shared = AgentStatusItem()
  private var item: NSStatusItem?
  private var popover: DewPopover?
  private var installed = false

  func install() {
    guard !installed, !AppActivation.neverActivates else { return }
    installed = true
    AgentPresence.shared.onChange = { [weak self] in self?.update() }
  }

  func update() {
    let presence = AgentPresence.shared
    let listed = presence.listed
    guard !listed.isEmpty else {
      popover?.close()
      if let item { NSStatusBar.system.removeStatusItem(item) }
      item = nil
      return
    }
    let item = self.item ?? makeItem()
    let asking = !presence.questions.isEmpty
    let symbol = asking ? "hand.raised.fill" : presence.stopped.isEmpty ? "cursorarrow.rays" : "pause.circle"
    item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Agents in Dew")
    let running = listed.filter { $0.running > 0 }.count
    item.button?.title = running > 1 ? " \(running)" : ""
    item.button?.imagePosition = .imageLeading
  }

  private func makeItem() -> NSStatusItem {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.button?.target = self
    item.button?.action = #selector(toggle)
    item.button?.toolTip = "Agents in Dew"
    self.item = item
    return item
  }

  @objc private func toggle() {
    if let popover, popover.isShown { popover.close(); return }
    guard let button = item?.button else { return }
    let popover = self.popover ?? DewPopover()
    popover.behavior = .transient
    popover.contentViewController = DewPopoverHostingController(rootView: AgentsPanel().dewPopoverFallbackFill())
    // The person's click on the menu-bar icon, over whatever app is in front: it takes the keyboard.
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY, personAsked: true)
    self.popover = popover
  }
}

/// The agents active lately: each with its colour, what it's doing, and Stop (or Resume once stopped); a question it
/// asked shows its message and Show, which brings its page forward.
struct AgentsPanel: View {
  private var presence: AgentPresence { AgentPresence.shared }

  var body: some View {
    let listed = presence.listed
    VStack(alignment: .leading, spacing: 0) {
      Text("Agents")
        .font(.system(size: 13, weight: .semibold))
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
      if listed.isEmpty {
        Text("No agent has used Dew lately.")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 14)
          .padding(.bottom, 12)
      }
      ForEach(listed) { agent in
        AgentsPanelRow(agent: agent)
        if agent.id != listed.last?.id { Divider().padding(.leading, 34) }
      }
      Divider().padding(.top, 4)
      Text("Stop refuses an agent's commands until you resume it here.")
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
    .frame(width: 320, alignment: .leading)
    .accessibilityIdentifier("agents.panel")
    .e2eFrame("agents.panel")
  }
}

private struct AgentsPanelRow: View {
  let agent: AgentPresence.Agent
  private var presence: AgentPresence { AgentPresence.shared }
  private var isStopped: Bool { presence.isStopped([agent.key]) }
  private var question: AgentPresence.Question? { presence.questions.values.first { $0.key == agent.key } }
  private var colour: Color { AgentPresence.colour(of: agent.key, agent.colour, else: .accentColor) }

  private var status: String {
    if isStopped { return "Stopped" }
    if let question { return "Asks: \(question.message)" }
    if agent.running > 0 {
      let keys = presence.related(agent.key)
      let pages = presence.marks.values.filter { keys.contains($0.key) && $0.running > 0 }.count
      return pages > 0 ? "Acting on \(pages == 1 ? "a page" : "\(pages) pages") now" : "Working now"
    }
    let now = max(presence.clock, Date())
    guard now.timeIntervalSince(agent.lastActive) >= 60 else { return "Active just now" }
    return "Active " + RelativeDateTimeFormatter().localizedString(for: agent.lastActive, relativeTo: now)
  }

  var body: some View {
    HStack(alignment: .center, spacing: 10) {
      Circle()
        .fill(isStopped ? Color.secondary.opacity(0.5) : colour)
        .frame(width: 9, height: 9)
        .padding(.leading, 4)
      VStack(alignment: .leading, spacing: 2) {
        Text(agent.label)
          .font(.system(size: 12.5, weight: .medium))
          .lineLimit(1)
        Text(status)
          .font(.system(size: 11))
          .foregroundStyle(isStopped ? AnyShapeStyle(Color.alertRed) : AnyShapeStyle(.secondary))
          .lineLimit(2)
      }
      Spacer(minLength: 8)
      if let question, !isStopped {
        Button("Show") { presence.showPage?(question.tabID) }
          .controlSize(.small)
          .accessibilityIdentifier("agents.show")
      }
      if isStopped {
        Button("Resume") { presence.resume(agent.key) }
          .controlSize(.small)
          .accessibilityIdentifier("agents.resume")
          .e2eFrame("agents.resume.\(agent.key)")
      } else {
        Button("Stop") { presence.stop(agent.key) }
          .controlSize(.small)
          .tint(.red)
          .accessibilityIdentifier("agents.stop")
          .e2eFrame("agents.stop.\(agent.key)")
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .e2eFrame("agents.row.\(agent.key)")
  }
}
