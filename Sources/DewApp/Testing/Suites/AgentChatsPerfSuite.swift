#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Opening a Dew Agent chat in a hub that holds many (explicit only): the time the model spends on each new chat's tab
/// (`BrowserActions.openAgentThread`: its place, first under the hairline, and the folders' order kept) and on its
/// first page's folder (`promoteAgentThread`), in the hub as a fresh profile has it and again once it holds 2,000 chats,
/// half of them in a folder with a page (3,000 pages, 1,000 folders), loaded as a saved library is. Also the passes over
/// the whole hub an open runs (`FolderLayout.entries`, `FolderLayout.normalize`, `PinnedSection.boundaryIndex`) and a
/// page's tab made there alone (`createTab`). Fails only on
/// harness problems: the numbers are the result.
final class AgentChatsPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("perf-agent-chats", explicitOnly: true) { s in
      s.summary = "Opening a chat, and its first page's folder, in an empty hub and in one with 3,000 pages."
      s.test("opening chats in a hub of 3,000 pages", timeout: 600, requires: [.shellDriver]) { ctx in
        let (d, _) = try await ctx.shell()
        let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app state")
        let actions = app.actions, library = app.library
        let hub = actions.ensureAgents()
        let source = try ctx.unwrap(library.currentWorkspace ?? library.workspaces.first { !$0.isAgents }, "a workspace")
        let keptTabs = hub.tabs, keptFolders = hub.folders, keptThreads = library.agentThreads
        ctx.onCleanup {
          hub.restoreFolders(keptFolders)
          hub.restoreTabs(keptTabs)
          library.restoreAgentThreads(keptThreads)
        }
        @MainActor func thread(_ title: String) -> AgentThread {
          AgentThread(title: title, sourceWorkspaceID: source.id, sourceProfileID: BrowserProfile.personalID, surface: .panel)
        }
        @MainActor func ms(_ body: () -> Void) -> Double {
          let t0 = e2eNowNs()
          body()
          return Double(e2eNowNs() - t0) / 1e6
        }
        /// 20 chats opened, then each one's first page put in its folder.
        @MainActor func opens(_ label: String) throws {
          var open: [Double] = [], promote: [Double] = [], ids: [UUID] = []
          for n in 0..<20 {
            let t = thread("\(label) \(n)")
            var tab: BrowserTab?
            open.append(ms { tab = actions.openAgentThread(t) })
            _ = try ctx.unwrap(tab, "chat \(n)'s tab")
            ids.append(t.id)
          }
          for id in ids { promote.append(ms { _ = actions.promoteAgentThread(id) }) }
          ctx.metric("agent_chats.\(label).open", samples: open)
          ctx.metric("agent_chats.\(label).promote", samples: promote)
          ctx.log("\(label): \(hub.tabs.count) pages, \(hub.folders.count) folders in the hub")
        }

        try opens("small")

        // 2,000 chats, every second one in a folder with a page, all but 20 archived: as a saved library loads them.
        let t0 = Date()
        var list = library.agentThreads, tabs = hub.tabs, folders = hub.folders
        for n in 0..<2_000 {
          var t = thread("Chat \(n)")
          let chat = BrowserTab(url: t.url, title: t.displayTitle)
          tabs.append(chat)
          t.tabID = chat.id
          if n.isMultiple(of: 2) {
            let folder = PageFolder(name: t.displayTitle)
            let page = BrowserTab(url: try ctx.unwrap(URL(string: "https://example.com/\(t.id.uuidString)"), "url"), title: "example.com")
            for tab in [chat, page] { tab.setMembership(FolderMembership(folderID: folder.id)) }
            tabs.append(page)
            folders.append(folder)
            t.folderID = folder.id
          }
          t.lastActivityAt = t0
          if n < 1_980 { t.archivedAt = t0 }
          list.append(t)
        }
        hub.restoreFolders(folders)
        hub.restoreTabs(tabs)
        library.restoreAgentThreads(list)
        FolderLayout.normalize(hub)
        // Loaded pages here all share one sort key, so the first page put among them spaces every key out once (a saved
        // library's keys are spaced already): one chat opened first, unrecorded.
        _ = actions.openAgentThread(thread("Warm-up"))

        try opens("large")
        ctx.metric("agent_chats.large.entries", samples: (0..<10).map { _ in ms { _ = FolderLayout.entries(of: hub) } })
        ctx.metric("agent_chats.large.normalize", samples: (0..<10).map { _ in ms { FolderLayout.normalize(hub) } })
        ctx.metric("agent_chats.large.boundary", samples: (0..<10).map { _ in ms { _ = PinnedSection.boundaryIndex(in: hub) } })
        let blank = try ctx.unwrap(URL(string: "https://example.com/blank"), "url")
        ctx.metric("agent_chats.large.create_tab", samples: (0..<10).map { _ in
          ms { _ = actions.createTab(in: hub, url: blank, placement: .sectionTop) }
        })
      }
    }]
  }
}
