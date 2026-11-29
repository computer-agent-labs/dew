import DewCore
import SwiftUI

/// "Claude Code wants to control github.com", or "… wants to use tools from shop.example" (`AgentPermissions`): the
/// site-permission prompt's card, asked in the main window whichever page is in front, since the agent's page may be
/// behind another or in another workspace. No button answers Return: the question comes up on its own, maybe while the
/// person is typing. Esc is Don't allow.
///
/// Every answer in one view (no "More choices" fold; then "3 buttons at the bottom right"): "Don't
/// allow" (esc), where it applies ("This site ⌄", or every site), and the main answer, "Allow this session", with the
/// rarer lengths in its list ("Allow once", "Always allow"), as the mini-window's "Keep in ⌄". Every site is its own
/// pick, and then the title, the text (in bold) and the buttons all say "every site". "Allow once" is about the one
/// command waiting, which is on this site anyway, so it's offered for this site only. A site's tools are asked about for
/// that site alone; a workspace's endpoint has no once. A caller whose answer can't last gets "Allow once" alone.
struct AgentPermissionModalView: View {
  /// How long an answer lasts.
  enum Length: Hashable { case once, session, always }

  let question: AgentQuestion
  /// In its thread's chat (`AgentDialogCard.inline`): clicks only.
  var inline = false
  /// The answer, and whether "Every site" was chosen.
  let answer: (AgentAnswer, Bool) -> Void
  @State private var everySite = false
  /// Inside a card at a window's top right: where it applies is in the main button's list, not a second menu beside it
  /// (the corner cards' climb). Its chat card and dialog keep the "This site ⌄" button.
  @Environment(\.agentDialogBare) private var bare

  /// Where it applies can be chosen here.
  private var asksScope: Bool { question.allowsLastingAnswers && question.allowsEverySite }
  private var wide: Bool { everySite && question.allowsEverySite }

  /// The lengths this caller can have (every site and a workspace: no once).
  static func lengths(_ question: AgentQuestion, everySite: Bool) -> [Length] {
    guard question.allowsLastingAnswers else { return [.once] }
    if question.kind == .workspace || (everySite && question.allowsEverySite) { return [.session, .always] }
    return [.once, .session, .always]
  }

  /// The main button's: this session where it can last, else once.
  static func mainLength(_ lengths: [Length]) -> Length { lengths.contains(.session) ? .session : .once }

  /// A button's or a row's words: what it grants, every site said out loud. Dew Agent's "this session" is Dew's own run
  /// (2026-11-25): its main button is "Allow", with "Until Dew quits" in its tooltip (`sessionHint`), and its row
  /// says so (`inList`), as the chat's card does (`DewAgentAccessCard.title`).
  static func allowTitle(_ length: Length, everySite: Bool, dewAgent: Bool = false, inList: Bool = false) -> String {
    switch length {
    case .once: return "Allow once"
    case .session where dewAgent:
      return (everySite ? "Allow every site" : "Allow") + (inList ? " until Dew quits" : "")
    case .session: return everySite ? "Allow every site" : "Allow this session"
    case .always: return everySite ? "Always allow every site" : "Always allow"
    }
  }

  /// Dew Agent's main button's tooltip, where it lasts until Dew quits.
  static let sessionHint = "Until Dew quits"

  /// What another agent's input hears when it tries the main button's list.
  static let onlyYou = "Only you can choose how long an agent may control a site."

  private static func answer(_ length: Length) -> AgentAnswer {
    switch length {
    case .once: return .once
    case .session: return .session
    case .always: return .always
    }
  }

  /// Don't allow, and the main answer with every length in its list (each row answers at once): the main one ticked
  /// first, as the where list ticks its choice, then once, then always on its own past a line, so the broadest is a
  /// deliberate pick.
  private var buttons: [ContentModalButton] {
    let wide = wide, lengths = Self.lengths(question, everySite: wide), main = Self.mainLength(lengths)
    let dewAgent = AgentPermissions.isDewAgent(question.agent)
    let row = { (length: Length) in
      AgentDialogDropdown.item(Self.allowTitle(length, everySite: wide, dewAgent: dewAgent, inList: true), checked: length == main) {
        answer(Self.answer(length), wide)
      }
    }
    let hint = dewAgent && main == .session ? Self.sessionHint : nil
    let lengthRows = lengths.count < 2 ? [] : [row(main)] + lengths.filter { $0 != main && $0 != .always }.map(row)
      + (lengths.contains(.always) ? [DewMenuItem.divider, row(.always)] : [])
    // In a corner card, where it applies ends the list ("Where": this site or every site), ticked as its button was.
    let more = bare && inline && asksScope ? lengthRows + (lengthRows.isEmpty ? [] : [.divider]) + [DewMenuItem.section("Where", scopeItems)]
      : lengthRows
    return [ContentModalButton(title: Self.allowTitle(main, everySite: wide, dewAgent: dewAgent), role: .mainAction, shortcutEnabled: false,
                               more: more, moreLabel: "More ways to allow", morePersonOnly: more.isEmpty ? nil : Self.onlyYou,
                               toolTip: hint, hint: hint) {
              answer(Self.answer(main), wide)
            },
            ContentModalButton(title: "Don't allow", role: .cancelAction, shortcutEnabled: !inline) { answer(.deny, false) }]
  }

  /// Where it applies: this site or every site, beside the main answer; only where every site can be chosen.
  @ViewBuilder private var scope: some View {
    if asksScope, !(bare && inline) {
      // The person's alone, wherever it's drawn (a needs-you card's included: H).
      AgentDialogDropdown(title: wide ? "Every site" : "This site", id: "agentPermission.scope", label: "Where", items: scopeItems,
                          personOnly: Self.onlyYou)
    }
  }

  /// This site or every site, the current one ticked: the person's alone.
  private var scopeItems: [DewMenuItem] {
    [AgentDialogDropdown.item("This site", checked: !wide) { if !AgentInput.refuse(Self.onlyYou) { everySite = false } },
     AgentDialogDropdown.item("Every site", checked: wide) { if !AgentInput.refuse(Self.onlyYou) { everySite = true } }]
  }

  static func title(_ question: AgentQuestion, everySite: Bool = false) -> String {
    "\(asker(question.agent)) wants to \(everySite && question.allowsEverySite ? "control every site" : question.wants)"
  }

  /// Who asks, in every agent ask's title, the menu bar and the notification: a known agent by
  /// its name; anything else as the program it is, never as if the app or the program that ran it were the agent.
  static func asker(_ agent: AgentIdentity, startsSentence: Bool = true) -> String {
    // Dew's own assistant, by its name: never "a program in Dew Agent".
    if AgentPermissions.isDewAgent(agent) { return agent.name }
    let phrase: String
    switch agent.kind {
    case .agent: return agent.name
    case .app: phrase = agent.name.isEmpty || agent.name == AgentIdentity.unknownAppName ? "A program in an unknown app" : "A program in \(agent.name)"
    case .unknown:
      phrase = agent.name.isEmpty || agent.name == AgentIdentity.unknownProgramName ? "An unknown program" : "A program from \(agent.name)"
    }
    return startsSentence ? phrase : phrase.prefix(1).lowercased() + phrase.dropFirst()
  }

  /// What "this session" is for this caller (`AgentIdentity.SessionKind`), said only where it isn't what anyone would
  /// guess: a program Dew found above the command (sshd, tmux, cron) is the one process it tracks, which may outlive the
  /// connection or job that asked. Nil otherwise: "Allow this session" and "Allow once" say
  /// the rest (no explainer lines under the buttons).
  static func sessionText(_ agent: AgentIdentity) -> String? {
    guard !agent.isUpdatedApp, !agent.sessionIsShortcutRun, agent.sessionKind == .own, agent.kind == .unknown else { return nil }
    return "Lasts while this \(agent.name) process runs."
  }

  /// For an app that isn't signed, or only ad hoc, whose name is only what its Info.plist says: that it isn't signed
  /// (said only for unsigned apps; 2026-11-14: without where it is, which stays in its key and in
  /// Settings). For an updated app: why Dew can't check it (without where it is either; "Allow once" alone
  /// says the rest). Nil for a developer's app, macOS's own and agents.
  static func signerText(_ agent: AgentIdentity) -> String? {
    if agent.isUpdatedApp { return "\(agent.name) changed since it opened, so Dew can't check who made it." }
    return agent.isUnsignedApp ? "This app isn't signed." : nil
  }

  /// The card's text: what `signerText` says first, on a line of its own, then what the answer allows, then how long
  /// where that's said. (`dew`'s refusals and the tests read it whole; the card shows the three apart.)
  static func text(_ question: AgentQuestion, everySite: Bool = false) -> String {
    let allows = [allowsText(question, everySite: everySite), durationText(question)].compactMap { $0 }.joined(separator: " ")
    guard let signer = signerText(question.agent) else { return allows }
    return escaped(signer) + "\n\n" + allows
  }

  /// The card's markdown shows a path's `_` or `*` as typed.
  static func escaped(_ text: String) -> String {
    text.reduce(into: "") { out, character in
      if "\\`*_[]<>#~".contains(character) { out.append("\\") }
      out.append(character)
    }
  }

  /// What an answer lets it do.
  static func allowsText(_ question: AgentQuestion, everySite: Bool) -> String {
    if question.kind == .workspace {
      return "It can open and control **any site** in this workspace as you. Other workspaces stay private."
    }
    if question.kind == .tools {
      return "\(question.site == AgentSite.unloadedPage ? "This page" : "This site") defines and runs those tools as you."
    }
    if question.site == AgentSite.unloadedPage {
      return "It can read this page, click, type, and run scripts as you."
    }
    if everySite && question.allowsEverySite {
      return "It can read, click, type, and run scripts as you. **That includes your mail and bank.**"
    }
    return "It can read pages, click, type, and run scripts as you."
  }

  /// How long a session lasts, where that needs saying (`sessionText`); a page that hasn't loaded is "Allow once" alone.
  static func durationText(_ question: AgentQuestion) -> String? {
    question.site == AgentSite.unloadedPage ? nil : sessionText(question.agent)
  }


  var body: some View {
    AgentDialogCard(icon: AgentAskIcon.icon(for: question.agent), iconColor: AgentAskIcon.colour(for: question.agent),
                    // How long a session lasts, on its own line, where that's said. Every site chosen: the title says
                    // what would be granted (a title still naming the site under an every-site button
                    // contradicted itself).
                    title: Self.title(question, everySite: wide), notice: Self.signerText(question.agent),
                    text: Self.allowsText(question, everySite: wide),
                    buttons: buttons, footnote: Self.durationText(question), inline: inline) {
      scope
    }
    .accessibilityIdentifier("modal.agentPermission")
    // The card's own tag under `agentPermission.` (UIAnchors.personOnlyPrefixes): only the person answers it.
    .e2eFrame("agentPermission.card")
  }
}

/// A button in the card's row that opens Dew's list of choices ("This site ⌄"; Dew's lists are its menus everywhere:
/// drawn by Dew, hidden from agents), the current one ticked: a pop-up's outline on no fill, so it never reads as a
/// second way out beside "Don't allow", the mini-window's ⌄ after its words.
struct AgentDialogDropdown: View {
  let title: String
  let id: String
  /// What VoiceOver calls it, before its value.
  let label: String
  let items: [DewMenuItem]
  /// Another agent's input can't open it (`AgentInput.refuse`, with these words).
  var personOnly: String?
  @State private var open = false
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Button {
      if let personOnly, AgentInput.refuse(personOnly) { return }
      open.toggle()
    } label: {
      HStack(spacing: 6) {
        // Short words ("This site", "Every site"), never cut: the title names the site whole (2026-11-22).
        Text(verbatim: title).font(.system(size: 13, weight: .medium)).lineLimit(1)
          .centeredOnLetters(title, size: 13, weight: .medium)
        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 28, maxHeight: .infinity)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(open ? 0.06 : 0)))
      .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.24 : 0.18), lineWidth: 1))
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .fixedSize(horizontal: true, vertical: false)
    .opensMenu()
    .dewMenuList(isPresented: $open, items: items, id: "\(id).list", label: label, hiddenFromAgents: true)
    .accessibilityLabel(label)
    .accessibilityValue(title)
    .accessibilityIdentifier(id)
    .e2eFrame(id)
  }

  /// A choice in its list. An unticked one carries a blank 16 pt image, so every title starts after the tick's column
  /// (the list leaves no column for a row with neither: a handoff).
  static func item(_ title: String, checked: Bool, action: @escaping @MainActor () -> Void) -> DewMenuItem {
    DewMenuItem.button(title, image: checked ? nil : NSImage(size: NSSize(width: 16, height: 16)), checked: checked, action: action)
  }
}
