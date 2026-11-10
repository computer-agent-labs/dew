import DewCore
import SwiftUI

/// `.help`. Ask how to do anything opens Dew Agent in Help mode;
/// Report a problem, Dew is slow right now, Suggest an idea and Your reports open
/// Dew's own report sheets; "Shortcuts cheat sheet" toggles the cheat sheet side view;
/// "Restart walkthrough" restarts the walkthrough; "Search all Dew functions" presents Lazy Search filtered to commands.
struct HelpModalView: View {
  @Environment(\.commandEnvironment) private var env

  /// "2 new answers" while the Dew team has said something the person hasn't read.
  private var reportsSubtitle: String {
    let unread = env?.backend?.reports.unread ?? 0
    if unread == 0 { return "See what you've sent and the Dew team's answers." }
    return unread == 1 ? "1 report has news. Open it to read." : "\(unread) reports have news. Open them to read."
  }

  private var options: [ModalOption] {
    [
      ModalOption(title: "Ask how to do anything", subtitle: "Dew Agent answers from Dew's own Help, and can change settings for you.",
                  icon: .symbol("questionmark.bubble.fill"), shortcutLabels: ["1"]) {
        env?.run(.askHowTo)
      },
      ModalOption(title: "Report a problem", subtitle: "Tell the Dew team what went wrong.",
                  icon: .symbol("exclamationmark.bubble.fill"), shortcutLabels: ["2"]) {
        env?.run(.openFeedbackForm)
      },
      ModalOption(title: "Dew is slow right now", subtitle: "Catch what Dew is doing, and send it with a report.",
                  icon: .symbol("tortoise.fill"), shortcutLabels: ["3"]) {
        env?.run(.reportSlow)
      },
      ModalOption(title: "Suggest an idea", subtitle: "Tell the Dew team what you'd like Dew to do.", icon: .symbol("lightbulb.fill"),
                  shortcutLabels: ["4"]) {
        env?.run(.suggestIdea)
      },
      ModalOption(title: "Your reports", subtitle: reportsSubtitle, icon: .symbol("tray.full.fill"), shortcutLabels: ["5"]) {
        env?.run(.showReports)
      },
      ModalOption(title: "Shortcuts cheat sheet", icon: .symbol("keyboard"), shortcutLabels: ["6"]) {
        env?.run(.toggleCheatSheet)
      },
      ModalOption(title: "Restart walkthrough", icon: .symbol("checklist"), shortcutLabels: ["7"]) {
        env?.run(.restartWalkthrough)
      },
      ModalOption(title: "Search all Dew functions", icon: .symbol("square.2.stack.3d"),
                  shortcutLabels: env?.shortcuts.keycaps(for: .lazySearchCommands) ?? []) {
        env?.run(.lazySearchCommands)
      },
    ]
  }

  var body: some View {
    ModalSearchList(placeholder: "What are you looking for?", iconName: "questionmark.circle.fill",
                    celebratingCompletion: true, maxContentHeight: 500, options: options)
  }
}
