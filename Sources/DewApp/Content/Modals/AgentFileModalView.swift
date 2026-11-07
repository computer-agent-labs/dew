import DewCore
import SwiftUI

/// "Codex wants to give example.com a file from your Mac" (`AgentFileQuestion`): a `dew cdp` client handing a page local
/// files (Playwright's `setInputFiles`). Names each file and its folder; Allow covers that one command. No button answers
/// Return: the question comes up on its own, maybe while the person is typing. Esc is Don't allow.
struct AgentFileModalView: View {
  let question: AgentFileQuestion
  let answer: (_ allow: Bool) -> Void

  /// The most files named; the rest are counted.
  static let shown = 4

  /// "report.pdf in ~/Documents" a line, then "and 3 more", then what Allow covers.
  static func text(_ question: AgentFileQuestion) -> String {
    var lines = question.files.prefix(shown).map { path -> String in
      let name = (path as NSString).lastPathComponent
      let folder = ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
      return folder.isEmpty ? name : "\(name) in \(folder)"
    }
    if question.files.count > shown { lines.append("and \(question.files.count - shown) more") }
    return lines.joined(separator: "\n") + "\n\nAllow covers this time only."
  }

  private var buttons: [ContentModalButton] {
    [ContentModalButton(title: "Allow", role: .mainAction, shortcutEnabled: false) { answer(true) },
     ContentModalButton(title: "Don't allow", role: .cancelAction) { answer(false) }]
  }

  var body: some View {
    ContentModalCard(title: question.title, icon: .icon("doc.fill"), text: Self.text(question), buttons: buttons)
      .modalKeyHandling(buttons)
      .accessibilityIdentifier("modal.agentFiles")
  }
}
