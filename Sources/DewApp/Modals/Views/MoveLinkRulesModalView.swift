import DewCore
import SwiftUI

/// `.moveLinkRules(workspaceID:)`, the group move (2026-10-28/29): the "always open in" rules of the other
/// workspaces on this workspace's profile, by workspace, each with a tick box; a workspace's box ticks all its rules. The
/// archived workspaces' come ticked (their rules are paused anyway). "Move" points the ticked ones here, one ⌘Z puts
/// them back.
struct MoveLinkRulesModalView: View {
  let app: AppState
  let workspaceID: UUID
  @Environment(\.commandEnvironment) private var env
  @State private var ticked: Set<UUID>?
  /// The list's own height, so it's as tall as its rows up to 280 pt (a scroll view takes all it's offered: with few
  /// rules or none the card was ~280 pt of blank).
  @State private var listHeight: CGFloat?

  var body: some View {
    let workspace = app.library.workspace(withID: workspaceID)
    let groups = workspace.map(app.actions.linkRuleGroups(movableTo:)) ?? []
    let picked = ticked ?? app.actions.linkRulesTickedFirst(in: groups)
    let title = workspace?.titleWithIcon() ?? "this workspace"
    let profile = workspace.map { app.library.profile(of: $0).name } ?? "this profile"
    ModalDialogView(
      title: "Move links to \(title)?", icon: .symbol("arrow.triangle.branch"),
      text: "These links open in \(profile)’s other workspaces. Tick the ones that should open here.",
      buttons: [
        // Always the main action: with nothing ticked it's off (dimmed, no ⏎), never a second cancel beside Not now.
        ModalButton(title: picked.isEmpty ? "Move" : "Move \(picked.count) \("link".pluralize(count: picked.count))",
                    style: .mainAction, isEnabled: !picked.isEmpty) { [env] in
          guard let workspace, !picked.isEmpty else { return }
          app.actions.moveLinkRules(picked, to: workspace)
          env?.modals.dismiss()
        },
        ModalButton(title: "Not now", style: .cancelAction) { [env] in env?.modals.dismiss() },
      ],
      style: .wide
    ) {
      if groups.isEmpty {
        Text("No links to move right now.")
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
            ForEach(groups) { group in groupRows(group, picked: picked) }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
        }
        // At most its rows' height (and 280), and less in a short window, so Move and Not now stay on screen.
        .frame(maxHeight: listHeight.map { min(280, $0) } ?? 280)
      }
    }
  }

  private func groupRows(_ group: LinkRuleGroup, picked: Set<UUID>) -> some View {
    let ids = Set(group.rules.map(\.id))
    let all = ids.isSubset(of: picked)
    return VStack(alignment: .leading, spacing: 4) {
      Toggle(isOn: Binding(get: { all }, set: { on in ticked = on ? picked.union(ids) : picked.subtracting(ids) })) {
        HStack(spacing: 6) {
          Text(group.workspace.titleWithIcon()).fontWeight(.medium)
          if group.isArchived {
            Text("archived · its links are paused").font(.caption).foregroundColor(.secondary)
          }
        }
      }
      .toggleStyle(.checkbox)
      .accessibilityIdentifier("moveLinkRules.group.\(group.workspace.displayTitle)")
      .e2eFrame("moveLinkRules.group.\(group.workspace.displayTitle)")
      ForEach(group.rules) { rule in
        Toggle(isOn: Binding(get: { picked.contains(rule.id) },
                             set: { on in ticked = on ? picked.union([rule.id]) : picked.subtracting([rule.id]) })) {
          Text("\(rule.match.title) ").foregroundColor(.secondary) + Text(rule.text).font(.system(size: 12, design: .monospaced))
        }
        .toggleStyle(.checkbox)
        .padding(.leading, 22)
        .accessibilityIdentifier("moveLinkRules.rule.\(rule.text)")
      }
    }
  }
}
