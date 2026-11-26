import SwiftUI

/// The words for link rules in Settings: Waypoints, a name from aviation (Air Traffic in code and docs).
enum LinkRulesCopy {
  static let title = "Waypoints"
  static let subtitle = "Send matching links from other apps to the workspace you pick."
  static let empty = "No waypoints yet. Add one below, or switch on “Remember” in a link’s mini-window."

  /// "None yet", "1 waypoint", "3 waypoints · 1 paused" (a waypoint is one rule: a site, a whole link or any text).
  static func summary(count: Int, paused: Int) -> String {
    guard count > 0 else { return "None yet" }
    let rules = count == 1 ? "1 waypoint" : "\(count) waypoints"
    return paused > 0 ? "\(rules) · \(paused) paused" : rules
  }

  @MainActor static func summary(_ context: any CommandContext) -> String {
    let archived = Set(context.archivedWorkspaces.map(\.id))
    return summary(count: context.linkRules.count, paused: context.linkRules.filter { archived.contains($0.workspaceID) }.count)
  }
}

/// Settings › Pages & Links › Waypoints, closed: what it does, how many rules (and paused ones), and the button that
/// opens the rules.
struct LinkRulesRow: View {
  let env: CommandEnvironment
  let buttonTitle: String
  /// Off while the rules show under the row: the list says it.
  var showsSummary = true
  let action: () -> Void

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      SettingsRowText(title: LinkRulesCopy.title, subtitle: LinkRulesCopy.subtitle)
      Spacer(minLength: 8)
      if showsSummary {
        Text(LinkRulesCopy.summary(env.context))
          .font(SettingsMetrics.titleFont)
          .foregroundColor(.secondary)
          .accessibilityIdentifier("preferences.linkRules.summary")
      }
      SettingsButton(buttonTitle, id: "linkRules.manage", action: action)
        .uiAnchor("preferences.waypoints")
    }
    .settingsRowPadding()
  }
}

/// The rules (Air Traffic, 2026-10-28/29; every rule in one list): each rule is "contains" or "is
/// exactly" a text → a workspace, edited in place; a rule whose workspace is archived is greyed and says it's paused.
/// Under them, a row adds one. The mini-window's "Remember" adds them too. Shown from `LinkRulesRow`'s button.
struct LinkRulesEditor: View {
  let env: CommandEnvironment
  /// The new rule being typed, kept by Settings' tab so it survives the rules closing and opening again; nil, the editor's own.
  var draft: Binding<LinkRuleDraft>?
  /// The new rule's field takes the focus when there's no rule yet.
  var focusesEmpty = true
  /// Which part to show: a sheet scrolls the rules and pins the add row under them.
  var parts: Parts = .all
  enum Parts { case all, rules, addRow }
  @State private var ownDraft = LinkRuleDraft()
  @FocusState private var newFocused: Bool

  private var match: Binding<LinkRule.Match> { (draft ?? $ownDraft).match }
  private var text: Binding<String> { (draft ?? $ownDraft).text }
  private var workspaceID: Binding<UUID?> { (draft ?? $ownDraft).workspaceID }

  var body: some View {
    let context = env.context
    let choices = Self.choices(context)
    let archived = Dictionary(context.archivedWorkspaces.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let rules = context.linkRules
    VStack(alignment: .leading, spacing: LinkRuleMetrics.rowSpacing) {
      if parts != .addRow {
      if rules.isEmpty {
        Text(LinkRulesCopy.empty)
          .font(SettingsMetrics.subtitleFont)
          .foregroundColor(SettingsMetrics.secondaryText)
          .accessibilityIdentifier("preferences.linkRules.empty")
      }
      ForEach(rules) { rule in
        LinkRuleRow(rule: rule, choices: choices, pausedIn: archived[rule.workspaceID], context: context)
          .id("\(rule.id.uuidString)|\(rule.text)")
      }
      }
      if parts != .rules {
        addRow(choices: choices)
          .padding(.top, parts == .all ? LinkRuleMetrics.addRowGap - LinkRuleMetrics.rowSpacing : 0)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onAppear { if focusesEmpty, parts != .rules, rules.isEmpty { newFocused = true } }
  }

  private func addRow(choices: [WorkspaceSummary]) -> some View {
    let target = workspaceID.wrappedValue.flatMap { id in choices.first { $0.id == id } }
      ?? choices.first { $0.id == env.context.currentWorkspaceID } ?? choices.first
    let canAdd = !text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && target != nil
    return HStack(spacing: LinkRuleMetrics.gap) {
      LinkRuleMatchPicker(match: match)
      ZStack(alignment: .leading) {
        if text.wrappedValue.isEmpty {
          Text("Like github.com/acme")
            .font(SettingsMetrics.titleFont)
            .foregroundColor(Color.primary.opacity(0.3))
            .padding(.horizontal, 8)
            .allowsHitTesting(false)
        }
        TextField("", text: text)
          .textFieldStyle(.plain)
          .font(SettingsMetrics.titleFont)
          .padding(.horizontal, 8)
          .focused($newFocused)
          .onSubmit { add(to: target) }
          .accessibilityLabel("A site or a link")
          .accessibilityIdentifier("preferences.linkRules.new.text")
      }
      // The example text is ours (a field's own prompt keeps the system colour), dim like a placeholder.
      .linkRuleFieldBox()
      .dewToolTip("“Is exactly” wins over “contains”, then the longest text")
      .e2eFrame("preferences.linkRules.new.text")
      Image(systemName: "arrow.right").foregroundColor(.secondary)
          .padding(.horizontal, LinkRuleMetrics.arrowGap - LinkRuleMetrics.gap)
      LinkRuleWorkspacePicker(selection: Binding(get: { target?.id }, set: { workspaceID.wrappedValue = $0 }), choices: choices, paused: nil)
      // As wide as its column, so it ends on the card's right edge with the menus above, and ✕ centres on it.
      Button { add(to: target) } label: { Text("Add").font(SettingsMetrics.titleFont).lineLimit(1).frame(maxWidth: .infinity) }
        .buttonStyle(.simple(.secondary, slim: true))
        .disabled(!canAdd)
        .frame(width: LinkRuleMetrics.trailingWidth)
        .accessibilityIdentifier("preferences.linkRules.add")
        .e2eFrame("preferences.linkRules.add")
    }
  }

  private func add(to target: WorkspaceSummary?) {
    let trimmed = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let target else { return }
    env.context.saveLinkRule(LinkRule(match: match.wrappedValue, text: trimmed, workspaceID: target.id))
    text.wrappedValue = ""
  }

  /// The workspaces a rule can name: the open ones but incognito ones and the tour's Playground, then "Shared with me".
  static func choices(_ context: any CommandContext) -> [WorkspaceSummary] {
    let open = context.workspaces.filter { !$0.isPrivate }
    return open.filter { !$0.isBuiltIn } + open.filter(\.isSpecial)
  }
}

/// The new rule being typed: its match, text and workspace (nil: the one in front).
struct LinkRuleDraft: Equatable {
  var match: LinkRule.Match = .contains
  var text = ""
  var workspaceID: UUID?
}

/// One grid for every rule row and the add row (the parts lined up on no edge).
enum LinkRuleMetrics {
  static let matchWidth: CGFloat = 105
  static let workspaceWidth: CGFloat = 170
  /// The last column: a rule's ✕, the add row's Add.
  static let trailingWidth: CGFloat = 48
  /// Either side of a row's →.
  static let arrowGap: CGFloat = 12
  static let gap: CGFloat = 8
  static let rowSpacing: CGFloat = 8
  /// Above the add row.
  static let addRowGap: CGFloat = 12
}

/// Whether a link from another app previews in the mini-window first (always / links without a rule / never): on
/// Pages & Links and in Waypoints' footer, one setting (`linkPreviewMode`). `id` names each for E2E.
struct LinkPreviewModePicker: View {
  let env: CommandEnvironment
  let id: String

  var body: some View {
    let ctx = env.context
    SettingsPicker(LinkPreviewMode.settingTitle, subtitle: LinkPreviewMode.settingSubtitle, id: id,
                   selection: Binding(get: { ctx.linkPreviewMode }, set: { ctx.linkPreviewMode = $0 }),
                   choices: LinkPreviewMode.allCases.map { DewChoice($0.title, $0) })
  }
}

/// Where links that match no rule go (was Pages & Links' own "Preferred workspace" row): with the rules, never split
/// from them. Same choices as before: no incognito workspace, then "Shared with me".
struct LinkRulesFallback: View {
  let env: CommandEnvironment
  let editor: SitePreferenceEditor?

  var body: some View {
    // Quick too (pages without a home yet), as a workspace like the person's.
    let choices = WorkspaceSummary.linkFallbackChoices(env.context.workspaces)
    SettingsPicker("Other links open in", subtitle: "Links that match no waypoint.", id: "Preferred workspace",
                   // A workspace that's gone shows Shared with me, where its links go (`externalLinkPlan`).
                   selection: Binding(get: {
                                        let open = editor?.openIn ?? .sharedWithMe
                                        return choices.contains { $0.place == open } ? open : .sharedWithMe
                                      }, set: { editor?.setOpenIn($0) }),
                   choices: choices.map { DewChoice($0.title, $0.place) })
  }
}

extension View {
  /// A rule's text field: the filled 24 pt box every rule row and the new rule's row share.
  func linkRuleFieldBox() -> some View {
    frame(height: 24)
      .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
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
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: LinkRuleMetrics.gap) {
        Group {
          LinkRuleMatchPicker(match: Binding(get: { rule.match }, set: { save(match: $0) }))
          TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(SettingsMetrics.titleFont)
            .padding(.horizontal, 8)
            .lineLimit(1)
            .truncationMode(.middle)
            .linkRuleFieldBox()
            .dewToolTip(rule.text)
            .focused($focused)
            .onSubmit(commit)
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
            .accessibilityIdentifier("preferences.linkRules.text.\(rule.text)")
            .e2eFrame("preferences.linkRules.text.\(rule.text)")
          Image(systemName: "arrow.right").foregroundColor(.secondary)
          .padding(.horizontal, LinkRuleMetrics.arrowGap - LinkRuleMetrics.gap)
          LinkRuleWorkspacePicker(selection: Binding(get: { rule.workspaceID }, set: { save(workspace: $0) }), choices: choices, paused: pausedIn)
        }
        // Greyed while paused, but its ✕ stays at full strength: a paused rule can still go.
        .opacity(pausedIn == nil ? 1 : 0.5)
        Button { context.removeLinkRule(id: rule.id) } label: {
          Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
            .frame(width: LinkRuleMetrics.trailingWidth, height: 24, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dewPlain)
        .dewToolTip("Remove this rule")
        .accessibilityIdentifier("preferences.linkRules.remove.\(rule.text)")
        .e2eFrame("preferences.linkRules.remove.\(rule.text)")
      }
      if let pausedIn {
        Text("Paused: \(IconText.titleWithIcon(pausedIn)) is archived. Unarchive it to use this rule.")
          .font(SettingsMetrics.subtitleFont)
          .foregroundColor(SettingsMetrics.secondaryText)
          .padding(.bottom, 4)
          // Under the rule's text, where the note's subject is.
          .padding(.leading, LinkRuleMetrics.matchWidth + LinkRuleMetrics.gap)
          .accessibilityIdentifier("preferences.linkRules.paused.\(rule.text)")
          .e2eFrame("preferences.linkRules.paused.\(rule.text)")
      }
    }
    .e2eFrame("preferences.linkRules.row.\(rule.text)")
    // Closing the rules (Done, the sheet's ✕, Esc) doesn't always take the focus first: an edit typed there is kept.
    .onDisappear { if focused || text != rule.text { commit() } }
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
    DewPopUpPicker(selection: $match, choices: LinkRule.Match.allCases.map { DewChoice($0.title, $0) })
    .frame(width: LinkRuleMetrics.matchWidth)
  }
}

/// The open workspaces a rule can name, and a paused rule's archived one.
private struct LinkRuleWorkspacePicker: View {
  @Binding var selection: UUID?
  let choices: [WorkspaceSummary]
  let paused: WorkspaceSummary?

  var body: some View {
    DewPopUpPicker(selection: $selection, choices: choices.map { DewChoice(IconText.titleWithIcon($0), Optional($0.id)) }
                     // The note under the rule says it's archived; the menu keeps its width and its name whole.
                     + [paused].compactMap { $0 }.map { DewChoice(IconText.titleWithIcon($0), Optional($0.id)) })
    .frame(width: LinkRuleMetrics.workspaceWidth)
  }
}
