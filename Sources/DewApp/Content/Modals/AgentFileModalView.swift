import DewCore
import SwiftUI

/// "Codex wants to send example.com a file" (`AgentFileQuestion`): a `dew cdp` client handing a page local
/// files (Playwright's `setInputFiles`). Names each file and its folder; Allow covers that one command. No button answers
/// Return: the question comes up on its own, maybe while the person is typing. Esc is Don't allow.
struct AgentFileModalView: View {
  let question: AgentFileQuestion
  /// In its thread's chat (`AgentDialogCard.inline`): clicks only.
  var inline = false
  let answer: (_ allow: Bool) -> Void

  /// The most files named; the rest are counted.
  static let shown = 4

  /// "report.pdf in ~/Documents" a line, then "and 3 more" (`dew`'s refusals and the tests read it whole). The button
  /// says the rest ("Send 1 file").
  static func text(_ question: AgentFileQuestion) -> String { list(question) }

  /// The files, up to four, then how many more; their folder said once when they share one ("From ~/Desktop/Shots").
  static func listed(_ question: AgentFileQuestion) -> AgentDialogList {
    let folder: (String) -> String = { ((($0 as NSString).deletingLastPathComponent) as NSString).abbreviatingWithTildeInPath }
    let folders = Set(question.files.map(folder))
    let shared = folders.count == 1 && question.files.count > 1 ? folders.first.flatMap { $0.isEmpty ? nil : $0 } : nil
    let items = question.files.prefix(shown).map { path -> String in
      let name = (path as NSString).lastPathComponent
      return shared != nil || folder(path).isEmpty ? name : "\(name) in \(folder(path))"
    }
    return AgentDialogList(heading: shared.map { "From \($0)" }, items: items,
                           more: question.files.count > shown ? "and \(question.files.count - shown) more" : nil)
  }

  /// The list as text, for `dew`'s refusals and the tests.
  static func list(_ question: AgentFileQuestion) -> String {
    let listed = listed(question)
    return ([listed.heading].compactMap { $0 } + listed.items + [listed.more].compactMap { $0 }).joined(separator: "\n")
  }

  private var buttons: [ContentModalButton] {
    // The button says what it does.
    [ContentModalButton(title: AgentFileQuestion.sendTitle(question.files.count), role: .mainAction, shortcutEnabled: false) { answer(true) },
     ContentModalButton(title: "Don't allow", role: .cancelAction, shortcutEnabled: !inline) { answer(false) }]
  }

  var body: some View {
    AgentDialogCard(icon: AgentAskIcon.icon(for: question.agent), iconColor: AgentAskIcon.colour(for: question.agent),
                    title: question.title, list: Self.listed(question), buttons: buttons, inline: inline)
      .accessibilityIdentifier("modal.agentFiles")
  }
}
