import AppKit
import DewCore

/// Go to it, for something an agent waits on in a page of its own: that page in Main with its chat on the side; answered, the
/// window goes back to the page the person was on.
extension AppState {
  /// Where the window was before the visit, and what ends it.
  struct AgentPageVisit {
    var workspace: UUID
    var page: UUID
    var before: UUID?
    var panelWasOpen: Bool
    var watch: StateObservation?
  }

  func visitAgentPage(_ page: BrowserTab) {
    guard let thread = library.agentThread(owning: page) else { return }
    // Its chat is in Main here: the page beside it, nothing to come back from.
    if chatInMain == thread.id {
      actions.openAgentPageBeside(page)
      return refreshDisplayedTabs()
    }
    let before = mainPaneTab === page ? nil : currentWorkspace?.primaryTab?.id
    let panelWasOpen = rightPanel.isShowingOrOpening
    actions.openAgentPageInMain(page)
    actions.openAgentThreadChat(thread.id)
    refreshDisplayedTabs()
    guard let workspace = currentWorkspace, let before else { return }
    let id = thread.id
    agentPageVisit = AgentPageVisit(workspace: workspace.id, page: page.id, before: before, panelWasOpen: panelWasOpen)
    agentPageVisit?.watch = StateObservation(value: { [weak self] in self?.library.agentThread(id)?.needsYou == true }, changed: { [weak self] _ in
      if self?.library.agentThread(id)?.needsYou != true { self?.endAgentPageVisit() }
    })
  }

  /// Answered: back to the page before, when the window still shows the visited one; else the person has gone on.
  private func endAgentPageVisit() {
    guard let visit = agentPageVisit else { return }
    agentPageVisit = nil
    guard let workspace = currentWorkspace, workspace.id == visit.workspace, mainPaneTab?.id == visit.page,
          let before = visit.before.flatMap(library.tab(withID:)), before.workspace === workspace else { return }
    actions.goToTab(before)
    if !visit.panelWasOpen, rightPanel.isShowingOrOpening, rightPanel.sideViewType == .assistant { rightPanel.showing = false }
    refreshDisplayedTabs()
  }
}
