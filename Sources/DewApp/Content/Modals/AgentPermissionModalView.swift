import DewCore
import SwiftUI

/// "Claude Code wants to control github.com", or "… wants to use tools from shop.example" (`AgentPermissions`): the
/// site-permission prompt's card, asked in the main window whichever page is in front, since the agent's page may be
/// behind another or in another workspace. No button answers Return: the question comes up on its own, maybe while the
/// person is typing. Esc is Don't allow.
///
/// Above the buttons the person picks what an allow covers: only this site (the default) or every site. "Allow once"
/// is about the one command waiting, which is on this site anyway, so it's offered for this site only. A site's tools are
/// asked about for that site alone.
struct AgentPermissionModalView: View {
  let question: AgentQuestion
  /// The answer, and whether "Every site" was chosen.
  let answer: (AgentAnswer, Bool) -> Void
  @State private var everySite = false

  private var buttons: [ContentModalButton] {
    let deny = ContentModalButton(title: "Don't allow", role: .cancelAction) { answer(.deny, false) }
    let once = ContentModalButton(title: "Allow once", role: .secondaryAction) { answer(.once, false) }
    // Nothing lasting to tie an answer to: once, or not.
    guard question.allowsLastingAnswers else {
      return [ContentModalButton(title: "Allow once", role: .mainAction, shortcutEnabled: false) { answer(.once, false) }, deny]
    }
    let everySite = everySite
    // A workspace's endpoint lasts as long as the agent runs: no answer for one command.
    if question.kind == .workspace {
      return [ContentModalButton(title: "Allow for this session", role: .mainAction, shortcutEnabled: false) { answer(.session, false) },
              ContentModalButton(title: "Always allow", role: .secondaryAction) { answer(.always, false) }, deny]
    }
    return [ContentModalButton(title: "Allow for this session", role: .mainAction, shortcutEnabled: false) { answer(.session, everySite) },
            ContentModalButton(title: "Always allow", role: .secondaryAction) { answer(.always, everySite) }]
      + (everySite ? [] : [once]) + [deny]
  }

  static func title(_ question: AgentQuestion, everySite: Bool = false) -> String {
    "\(question.agent.name) wants to \(everySite && question.allowsEverySite ? "control every site" : question.wants)"
  }

  /// What "this session" is for this caller (`AgentIdentity.SessionKind`).
  static func sessionText(_ agent: AgentIdentity) -> String {
    // What `signerText` says first: until it's reopened it can only be allowed once.
    if agent.isUpdatedApp { return "Until then Dew can only allow it once." }
    if agent.sessionIsShortcutRun && agent.sessionKind != .none { return "A session lasts for this run of the shortcut." }
    switch (agent.sessionKind, agent.kind) {
    case (.own, _): return "A session lasts until \(agent.name) quits."
    case (.started, .app): return "A session lasts until that \(agent.name) window or tab closes."
    case (.started, _): return "A session lasts until the \(agent.name) tab or connection that asked closes."
    case (.none, _): return "Dew can't tell this program apart from others, so it can only allow it once."
    }
  }

  /// For an app that isn't signed, or only ad hoc, whose name is only what its Info.plist says: that it isn't signed
  /// (said only for unsigned apps; 2026-11-14: without where it is, which stays in its key and in
  /// Settings). For an updated app: why it's allowed only once. Nil for a developer's app, macOS's own and agents.
  static func signerText(_ agent: AgentIdentity) -> String? {
    // An updated app's card says where it is: a fake can rewrite its own program after it starts to look updated, and
    // the person should still see which app on disk is asking.
    if agent.isUpdatedApp, let place = agent.place {
      return "\(agent.name) was updated since it opened, so Dew can't check who made it: \(place). Reopen it to allow it for longer."
    }
    return agent.isUnsignedApp ? "Not signed." : nil
  }

  /// The card's text: what `signerText` says first, on a line of its own, then what the answer allows.
  static func text(_ question: AgentQuestion, everySite: Bool = false) -> String {
    let allows = allowsText(question, everySite: everySite)
    guard let signer = signerText(question.agent) else { return allows }
    // The card's text is markdown: a path's `_` or `*` is shown as typed.
    let plain = signer.reduce(into: "") { text, character in
      if "\\`*_[]<>#~".contains(character) { text.append("\\") }
      text.append(character)
    }
    return plain + "\n\n" + allows
  }

  static func allowsText(_ question: AgentQuestion, everySite: Bool) -> String {
    if question.kind == .workspace {
      return "It could open **any site** in this workspace, signed in as you, and read and change those pages. "
        + "Your other workspaces stay out of its reach. " + sessionText(question.agent)
    }
    if question.kind == .tools {
      let unknown = question.site == AgentSite.unloadedPage
      return "\(unknown ? "The page" : question.site) describes its tools and runs them itself, as you. "
        + (unknown ? "Dew can't tell which site it's from, so it can only allow it once." : sessionText(question.agent))
    }
    if question.site == AgentSite.unloadedPage {
      return "It could read the page and click, type and run scripts in it, as you. Dew can't tell which site it's from, so it can only allow it once."
    }
    if everySite && question.allowsEverySite {
      return "It could read and control **every site** you're signed in to, your mail and bank included: click, type and run scripts in them, as you. "
        + sessionText(question.agent)
    }
    return "It could read your \(question.site) pages and click, type and run scripts in them, as you. " + sessionText(question.agent)
  }

  /// "Only github.com" for the site itself.
  static func onlyLabel(_ site: String) -> String { site == "files" ? "Only files" : "Only \(site)" }

  var body: some View {
    ContentModalCard(title: Self.title(question, everySite: everySite), icon: .icon("terminal"), text: Self.text(question, everySite: everySite),
                     buttons: buttons) {
      if question.allowsEverySite {
        AgentScopeChooser(only: Self.onlyLabel(question.site), everySite: $everySite)
      }
    }
    .modalKeyHandling(buttons)
    .accessibilityIdentifier("modal.agentPermission")
  }
}

/// Only this site, or every site: two side-by-side choices, the selected one filled.
private struct AgentScopeChooser: View {
  @Environment(Palette.self) private var palette
  let only: String
  @Binding var everySite: Bool

  var body: some View {
    HStack(spacing: 2) {
      option(only, selected: !everySite, id: "site") { everySite = false }
      option("Every site", selected: everySite, id: "everySite") { everySite = true }
    }
    .padding(2)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Allow on")
  }

  private func option(_ title: String, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title)
        .font(.callout.weight(selected ? .semibold : .regular))
        .lineLimit(1)
        .truncationMode(.middle)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .frame(maxWidth: .infinity, minHeight: 24)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? palette.accent : Color.clear))
        .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("agentPermission.scope.\(id)")
    .e2eFrame("agentPermission.scope.\(id)")
  }
}
