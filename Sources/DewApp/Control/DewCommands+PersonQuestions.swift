import AppKit
import DewCore

/// Questions to the person from `dew`: the needs-you cards `dew ui` input may not land on, and `dew dialog ask`
/// (`requireNoNeedsYouCard`, `askAboutPrompt`, `DewCommands+AgentHooks`).
extension DewCommands {
  /// `dew ui` input landing on a needs-you card at `window`'s top right is refused: an agent needs the person there, and
  /// only they answer it. Input elsewhere in the window goes on.
  func agentRequireNoNeedsYouCard(at point: NSPoint?, in window: NSWindow) throws {
    guard let app = try? app else { return }
    let needsYou = app.services.needsYou
    let host: NeedsYou.Host? = app.services.miniWindows.tabID(for: window).map { .miniWindow($0) }
      ?? windowState(of: window).map(needsYou.host(of:))
    guard let host, !needsYou.cards(for: host).isEmpty else { return }
    let frames = needsYou.cardFrames[host] ?? []
    let landing = point.map { point in frames.contains { $0.contains(CGPoint(x: point.x, y: window.frame.height - point.y)) } } ?? false
    guard landing else { return }
    throw Failure("that's on a card where an agent needs the person (\(needsYou.cards(for: host).first?.title ?? "needs you")): only they "
                  + "answer it, in Dew", code: DewPermissionPrompts.personOnlyCode)
  }

  /// `dew dialog ask`: the page's permission question goes to the person, with a banner over the page ("This page wants
  /// your camera"); its own buttons answer it, and the command waits for that answer.
  func agentAskAboutPrompt(_ asked: OpenQuestion, wants: String, _ args: DewArguments) async throws -> Output {
    switch asked.modal {
    case .deviceChooser, .fileAccess:
      throw Failure("dew dialog ask can't put a device chooser or a question about files to the person yet: they answer it in Dew (dew dialog deny turns it down)")
    case .passkey:
      throw Failure("a passkey is the person's: they go on in Dew (with their phone or security key); dew dialog dismiss cancels it")
    default: break
    }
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
    // Its page left the screen and the question went back to a needs-you card (a running job's page): the wait ends
    // and nothing is answered.
    let held = (try? app)?.services.needsYou.held
    let moved = Task { @MainActor [presence] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(500))
        if held?.stack.contains(where: { $0.id == asked.modal.id }) == true { presence.resolve(questionID, .withdrawn) }
      }
    }
    defer { moved.cancel() }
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
