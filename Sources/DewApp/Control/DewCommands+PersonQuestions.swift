import AppKit
import DewCore

/// Questions to the person from `dew`: `dew dialog ask` (`askAboutPrompt`, `DewCommands+AgentHooks`).
extension DewCommands {
  /// `dew dialog ask`: the page's permission question goes to the person, with a banner over the page ("This page wants
  /// your camera"); its own buttons answer it, and the command waits for that answer.
  func agentAskAboutPrompt(_ asked: OpenQuestion, wants: String, _ args: DewArguments) async throws -> Output {
    guard let tabID = asked.tabID, let watched = asked.modal.watchedPrompt else {
      throw Failure("Dew can't tell which page asks this, so it can't put it to the person: they answer it in Dew")
    }
    let summary = try tab(tabID.uuidString)
    let timeout = try timeout(args, default: 600)
    try await requireAgentAccess(toQuestion: asked.modal, in: asked.presenter)
    if let open = presence.question(on: tabID) {
      throw Failure("that page already has a question to the person open (\"\(Self.clip(open.message, 40))\")", code: AgentExit.asking)
    }
    // The person's answer to the page's question answers this banner (not a later one, after this one timed out).
    let questionID = UUID()
    watched.whenAnswered { [presence] outcome in presence.resolve(questionID, .prompt(outcome)) }
    let caller = DewCaller.current ?? DewCaller(command: "dialog", identity: nil)
    let answer = await putToPerson(summary, message: DewPermissionPrompts.question(wants: wants), allowsReply: false, forPrompt: true,
                                   questionID: questionID, timeout: timeout)
    let page = summary.id.uuidString
    switch answer {
    case .prompt(let outcome):
      let report = DewPermissionPrompts.report(outcome, wants: wants)
      let said: String
      switch outcome {
      case .allowed: said = "allowed"
      case .denied: said = "denied"
      case .closed: said = "closed"
      }
      var output = Output(report.text, data: ["answer": said, "wants": wants, "page": page])
      output.code = report.code
      return output
    case .cant(let text):
      // Turned down with the banner: the page's question goes too.
      if asked.presenter.stack.contains(where: { $0.id == asked.modal.id }) {
        asked.presenter.remove(id: asked.modal.id)
        ModalPresenter.answerDefault(asked.modal)
      }
      var output = Output(text.flatMap { $0.isEmpty ? nil : "can't: \($0)" } ?? "can't", data: ["answer": "cant", "wants": wants, "page": page])
      output.code = AgentExit.cant
      return output
    default:
      throw unansweredFailure(answer, caller: caller, timeout: timeout, page: summary.overriddenTitle ?? summary.title)
    }
  }
}
