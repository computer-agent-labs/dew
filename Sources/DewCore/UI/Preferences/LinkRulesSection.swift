import SwiftUI

/// Preferences › External links › "Always open in" (Air Traffic, 2026-10-28/29; every rule in one list):
/// each rule is "contains" or "is exactly" a text → a workspace, edited in place; a rule whose workspace is archived is
/// greyed and says it's paused. Under them, a row adds one. The mini-window's "Remember" adds them too.
struct LinkRulesSection: View {
  let env: CommandEnvironment
  @State private var match: LinkRule.Match = .contains
  @State private var text = ""
  @State private var workspaceID: UUID?

  var body: some View {
    let context = env.context
    let choices = Self.choices(context)
    let archived = Dictionary(context.archivedWorkspaces.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    VStack(alignment: .leading, spacing: 6) {
      SettingsRowText(title: "Always open in", subtitle: "Links that match a rule open in its workspace.")
      let rules = context.linkRules
      if rules.isEmpty {
        Text("No rules yet. Add one below, or switch on “Remember” in a link’s mini-window.")
          .font(SettingsMetrics.subtitleFont)
          .foregroundColor(.secondary)
      }
      ForEach(rules) { rule in
        LinkRuleRow(rule: rule, choices: choices, pausedIn: archived[rule.workspaceID], context: context)
          .id("\(rule.id.uuidString)|\(rule.text)")
      }
      addRow(choices: choices)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func addRow(choices: [WorkspaceSummary]) -> some View {
    let target = workspaceID.flatMap { id in choices.first { $0.id == id } }
      ?? choices.first { $0.id == env.context.currentWorkspaceID } ?? choices.first
    let canAdd = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && target != nil
    return HStack(spacing: 8) {
      LinkRuleMatchPicker(match: $match)
      ZStack(alignment: .leading) {
        if text.isEmpty {
          Text("A site or a link, like github.com/openclaw")
            .font(SettingsMetrics.titleFont)
            .foregroundColor(Color.primary.opacity(0.3))
            .padding(.horizontal, 8)
            .allowsHitTesting(false)
        }
        TextField("", text: $text)
          .textFieldStyle(.plain)
          .font(SettingsMetrics.titleFont)
          .padding(.horizontal, 8)
          .onSubmit { add(to: target) }
          .accessibilityLabel("A site or a link")
          .accessibilityIdentifier("preferences.linkRules.new.text")
      }
      // The example text is ours (a field's own prompt keeps the system colour), dim like a placeholder.
      .frame(height: 24)
      .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      .dewToolTip("“Is exactly” wins over “contains”, then the longest text")
      .e2eFrame("preferences.linkRules.new.text")
      Image(systemName: "arrow.right").foregroundColor(.secondary)
      LinkRuleWorkspacePicker(selection: Binding(get: { target?.id }, set: { workspaceID = $0 }), choices: choices, paused: nil)
      Button("Add") { add(to: target) }
        .disabled(!canAdd)
        .accessibilityIdentifier("preferences.linkRules.add")
        .e2eFrame("preferences.linkRules.add")
    }
  }

  private func add(to target: WorkspaceSummary?) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let target else { return }
    env.context.saveLinkRule(LinkRule(match: match, text: trimmed, workspaceID: target.id))
    text = ""
  }

  /// The workspaces a rule can name: the open ones but incognito ones, then "Shared with me".
  static func choices(_ context: any CommandContext) -> [WorkspaceSummary] {
    let open = context.workspaces.filter { !$0.isPrivate }
    return open.filter { !$0.isSpecial } + open.filter(\.isSpecial)
  }
}

/// One rule, edited in place: its match, its text (saved on ↩ or when the field loses focus; emptied, it comes back),
/// its workspace, ✕. Paused (`pausedIn`: its workspace is archived): greyed, with why.
private struct LinkRuleRow: View {
  let rule: LinkRule
  let choices: [WorkspaceSummary]
  let pausedIn: WorkspaceSummary?
  let context: any CommandContext
  @State private var text: String
  @FocusState private var focused: Bool

  init(rule: LinkRule, choices: [WorkspaceSummary], pausedIn: WorkspaceSummary?, context: any CommandContext) {
    self.rule = rule
    self.choices = choices
    self.pausedIn = pausedIn
    self.context = context
    _text = State(initialValue: rule.text)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 8) {
        LinkRuleMatchPicker(match: Binding(get: { rule.match }, set: { save(match: $0) }))
        TextField("", text: $text)
          .textFieldStyle(.roundedBorder)
          .font(SettingsMetrics.titleFont)
          .focused($focused)
          .onSubmit(commit)
          .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
          .accessibilityIdentifier("preferences.linkRules.text.\(rule.text)")
          .e2eFrame("preferences.linkRules.text.\(rule.text)")
        Image(systemName: "arrow.right").foregroundColor(.secondary)
        LinkRuleWorkspacePicker(selection: Binding(get: { rule.workspaceID }, set: { save(workspace: $0) }), choices: choices, paused: pausedIn)
        Button { context.removeLinkRule(id: rule.id) } label: {
          Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
        }
        .buttonStyle(.dewPlain)
        .dewToolTip("Remove this rule")
        .accessibilityIdentifier("preferences.linkRules.remove.\(rule.text)")
        .e2eFrame("preferences.linkRules.remove.\(rule.text)")
      }
      .opacity(pausedIn == nil ? 1 : 0.5)
      if let pausedIn {
        Text("Paused: \(IconText.titleWithIcon(pausedIn)) is archived. Bring it back and this rule works again.")
          .font(.caption)
          .foregroundColor(.secondary)
          .accessibilityIdentifier("preferences.linkRules.paused.\(rule.text)")
          .e2eFrame("preferences.linkRules.paused.\(rule.text)")
      }
    }
    .e2eFrame("preferences.linkRules.row.\(rule.text)")
  }

  private func save(match: LinkRule.Match) {
    var edited = rule
    edited.match = match
    context.updateLinkRule(edited)
  }

  private func save(workspace: UUID?) {
    guard let workspace else { return }
    var edited = rule
    edited.workspaceID = workspace
    context.updateLinkRule(edited)
  }

  private func commit() {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { text = rule.text; return }
    guard trimmed != rule.text else { return }
    var edited = rule
    edited.text = trimmed
    context.updateLinkRule(edited)
  }
}

private struct LinkRuleMatchPicker: View {
  @Binding var match: LinkRule.Match

  var body: some View {
    Picker("", selection: $match) {
      ForEach(LinkRule.Match.allCases, id: \.self) { Text($0.title).tag($0) }
    }
    .labelsHidden()
    .pickerStyle(.menu)
    .frame(width: 105)
  }
}

/// The open workspaces a rule can name, and a paused rule's archived one.
private struct LinkRuleWorkspacePicker: View {
  @Binding var selection: UUID?
  let choices: [WorkspaceSummary]
  let paused: WorkspaceSummary?

  var body: some View {
    Picker("", selection: $selection) {
      ForEach(choices) { workspace in
        Text(IconText.titleWithIcon(workspace)).tag(Optional(workspace.id))
      }
      if let paused {
        Text("\(IconText.titleWithIcon(paused)) (archived)").tag(Optional(paused.id))
      }
    }
    .labelsHidden()
    .pickerStyle(.menu)
    .frame(width: 170)
  }
}
