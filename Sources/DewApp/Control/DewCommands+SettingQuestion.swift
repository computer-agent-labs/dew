import DewCore

/// `dew settings set` from an outside agent while Full access is off: Dew asks the person about that one change
/// (`AgentSettingQuestion`) instead of refusing it. Everything else Full access holds stays refused, and so does this for
/// a caller Dew can't name, Dew Agent's own steps (it has its own card) and a Dew that doesn't ask.
extension DewCommands {
  var canAskToChangeSettings: Bool { isAsking && !Self.isDewAgentCall && Self.caller?.canBeNamed == true }

  /// This change waits for the person: an agent's, with Full access off.
  var asksToChangeSettings: Bool { Self.fromAgent && !agentsFullAccess }

  /// Asks the person about one change (a setting, a shortcut, a button) and waits: returns once they said yes, throws for
  /// anything else. The caller checks that what the card said still holds, and changes that alone.
  func askToChange(_ proposal: AgentChangeProposal) async throws {
    // Checked again here: it's what makes the change, whatever let the command in.
    guard canAskToChangeSettings, let agent = Self.caller, let permissions = delegate?.agentPermissions else {
      try refuseHeld(.settings)
      throw Failure("Dew can't ask the person about this change now")
    }
    // The card has to be in sight: the app open and past its setup, no password manager's popup over the window.
    try requireBrowser()
    if passwordManagerPopupHidesCards() {
      throw Failure("Your password manager is open in this window. Try again after it's closed.", code: Self.unansweredCode)
    }
    let notice = Self.notice ?? { _ in }
    // Their clicks meanwhile are theirs (`AgentInput.outside`).
    let place = proposal.place, them = "Ask them in your chat"
    switch await AgentInput.outside({ await permissions.askToChange(proposal, for: agent, notice: { notice($0) }) }) {
    case .answered(.allowed): break
    case .answered(.denied):
      throw Failure("the person said no to changing \(place), so nothing changed. Don't retry. \(them)", code: Self.notAllowedCode)
    case .answered(.closed):
      throw Failure("the person closed Dew's question without answering, so \(place) didn't change. \(them) before trying again",
                    code: Self.notAllowedCode)
    case .answered(.unanswered):
      throw Failure("Dew asked the person to change \(place) and they didn't answer in \(Int(AgentPermissions.waitLimit)) s, so nothing changed "
                    + "and the question is gone. \(them) to look at Dew, then try again", code: Self.unansweredCode)
    case .busy:
      throw Failure("Dew is already asking the person about another change, so it didn't ask about \(place). Try again once they've answered",
                    code: Self.unansweredCode)
    case .quiet(let left):
      let wait = left > 90 ? "\(Int((left / 60).rounded(.up))) minutes" : "\(Int(left.rounded(.up))) seconds"
      throw Failure("the person didn't say yes to the last change \(agent.name) asked for, so Dew won't ask them again for \(wait). \(them)",
                    code: Self.notAllowedCode)
    }
    // The agent not stopped meanwhile.
    if let caller = DewCaller.current { try checkNotStopped(caller) }
  }

  /// Checks the change, asks the person and waits. Returns the change they said yes to, which is all the caller may set;
  /// throws for anything else.
  func askToChangeSetting(_ key: String, item: String?, to value: String, env: CommandEnvironment) async throws -> HelpSettingChange {
    guard canAskToChangeSettings else {
      try refuseHeld(.settings)
      throw Failure("Dew can't ask the person about this setting now")
    }
    let asked: AgentSettingChange
    do { asked = try DewSettings.agentChange(key, item: item, to: value, env: env) } catch let error as DewSettingError {
      throw Failure(error.description, code: 2)
    }
    if asked.isAlreadySo { return asked.change }
    try await askToChange(asked.proposal)
    // As they saw it: the same account, and the setting still what the card said.
    guard try self.env === env, let now = try? DewSettings.agentChange(asked.change.key, item: asked.change.item, to: asked.change.to, env: env),
          now == asked else {
      throw Failure("\(asked.place) changed while Dew was asking, so nothing was set. Read it again (dew settings get \(asked.change.key)) before asking once more")
    }
    return asked.change
  }
}
