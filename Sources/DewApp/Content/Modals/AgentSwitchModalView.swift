import DewCore
import SwiftUI

/// "Let Claude Code use Dew?" (`AgentSwitchQuestion`): asked in the window in front while Settings › Advanced "Allow AI
/// agents and the dew command" is off. Allow turns that switch on, for every agent, so the text says so; each site still
/// asks after (`AgentPermissionModalView`). No button answers Return: the question comes up on its own, maybe while the
/// person is typing. Esc is Not now.
struct AgentSwitchModalView: View {
  let question: AgentSwitchQuestion
  let answer: (_ allow: Bool) -> Void

  static let text = "This turns on AI agents in Dew. Each site still asks first."

  private var buttons: [ContentModalButton] {
    [ContentModalButton(title: "Allow", role: .mainAction, shortcutEnabled: false) { answer(true) },
     ContentModalButton(title: "Not now", role: .cancelAction) { answer(false) }]
  }

  var body: some View {
    ContentModalCard(title: AgentSwitchQuestion.title(question.agent), icon: .icon("terminal"), text: Self.text, buttons: buttons)
      .modalKeyHandling(buttons)
      .accessibilityIdentifier("modal.agentSwitch")
  }
}
