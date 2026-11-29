import DewCore
import SwiftUI

/// "Let Claude Code use Dew?" (`AgentSwitchQuestion`): asked in the window in front while Settings › AI "Allow AI
/// agents and the dew command" is off. Allow turns that switch on, for every agent, so the text says so; each site still
/// asks after (`AgentPermissionModalView`). No button answers Return: the question comes up on its own, maybe while the
/// person is typing. Esc is Not now.
struct AgentSwitchModalView: View {
  let question: AgentSwitchQuestion
  let answer: (_ allow: Bool) -> Void
  /// Inside a corner card (`NeedsYouCornerView`): clicks only, no Esc.
  var inline = false

  static let text = "Turns on AI agents and the dew command for every agent. Each site still asks first."

  private var buttons: [ContentModalButton] {
    // The button says what it does.
    [ContentModalButton(title: "Turn on AI agents", role: .mainAction, shortcutEnabled: false) { answer(true) },
     ContentModalButton(title: "Not now", role: .cancelAction, shortcutEnabled: !inline) { answer(false) }]
  }

  var body: some View {
    AgentDialogCard(icon: AgentAskIcon.icon(for: question.agent), iconColor: AgentAskIcon.colour(for: question.agent),
                    title: AgentSwitchQuestion.title(question.agent), text: Self.text, buttons: buttons, inline: inline)
      .accessibilityIdentifier("modal.agentSwitch")
  }
}
