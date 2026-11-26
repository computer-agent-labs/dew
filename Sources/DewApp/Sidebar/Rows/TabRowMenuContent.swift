import AppKit
import DewCore
import SwiftUI

/// Tab context menu / ⋯ pull-down.
/// Backend-only items (Share with people, co-browsing) are present but disabled.
struct TabRowMenuContent: View {
  let tab: BrowserTab
  @Environment(AppState.self) private var app

  private var workspace: Workspace? { tab.workspace }
  private var isSelectMode: Bool { workspace?.isSelectMode ?? false }
  private var selectionOrTab: [BrowserTab] { isSelectMode ? (workspace?.liveState.selection ?? [tab]) : [tab] }
  /// The pages acted on, less those whose parent is too: a sub-page goes with its parent, and only once.
  private var roots: [BrowserTab] { selectionOrTab.selectionRoots }

  var body: some View {
    // Indent's "not across the hairline" (`SubtabUseCase.attachmentParent`) reads `LockedSection.isEnabled`, a plain
    // static: the switch is read from the preferences too, which the menu observes, as a flip of Classic sidebar keeps
    // the row (`RowUpdate.keep`).
    let _ = app.preferences.lockedSectionEnabled
    // A thread's chat in Agents: Archive or Unarchive, and Delete Chat….
    if !isSelectMode, tab.dewPage == .agentThread, let thread = app.library.agentThread(tab: tab.id) {
      if thread.archivedAt != nil {
        Button {
          app.actions.unarchiveAgentThreads([thread.id])
        } label: { Label("Unarchive", systemImage: "tray.and.arrow.up") }
      } else {
        Button {
          app.actions.archiveAgentThreads([thread.id])
          app.refreshDisplayedTabs()
        } label: { Label("Archive", systemImage: "archivebox") }
      }
      Button {
        app.actions.confirmDeleteAgentThread(thread.id)
      } label: { Label("Delete Chat", systemImage: "trash") }
      Divider()
    }
    Button { markDone() } label: { Label("Mark as done", systemImage: "checkmark") }
    Button { for t in selectionOrTab { app.effects.unload(t) } } label: { Label("Free (unload)", systemImage: "bolt.fill") }
      .disabled(!isSelectMode && !tab.liveState.hasBrowser)
    Divider()
    // Nothing is locked in Quick.
    if workspace?.isQuick != true {
      if isSelectMode {
        Button { app.actions.lockTabs(selectionOrTab, locked: true) } label: { Label("Lock all", systemImage: "lock") }
        Button { app.actions.lockTabs(selectionOrTab, locked: false) } label: { Label("Unlock all", systemImage: "lock.open") }
      } else {
        Button { app.actions.toggleLock(tab) } label: {
          Label(tab.locked ? "Unlock" : "Lock", systemImage: tab.locked ? "lock.open" : "lock")
        }
      }
    }
    Menu {
      Button { if let url = app.actions.resetToLockedURL(tab) { app.runtime.navigate(tab, to: url) } } label: {
        Label("Reset to Locked URL", systemImage: "arrow.left")
      }
      .disabled(!tab.canGoBackToLockedURL)
      Button { app.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: tab.id))) } label: {
        Label("Edit locked URL", systemImage: "lock.doc")
      }
      Button { app.actions.replaceLockedURLWithCurrent(tab) } label: {
        Label("Replace locked URL with current", systemImage: "lock.doc")
      }
      .disabled(!tab.canGoBackToLockedURL)
    } label: {
      Label("Locked Navigation", systemImage: "lock.rotation")
    }
    .disabled(isSelectMode || !tab.locked)
    Divider()
    Button { app.sidebar.renamingTabID = tab.id } label: { Label("Rename", systemImage: "character.cursor.ibeam") }
    if isSelectMode {
      Button { app.actions.indentPages(selectionOrTab, indent: true) } label: {
        Label("Indent", systemImage: "chevron.right")
      }
      Button { app.actions.indentPages(selectionOrTab, indent: false) } label: {
        Label("Remove indents", systemImage: "chevron.left")
      }
    } else if tab.isSubTab {
      Button { app.actions.removeSubtab(tab) } label: { Label("Remove indent", systemImage: "chevron.left") }
    } else {
      Button { app.actions.makeSubtab(tab) } label: { Label("Indent", systemImage: "chevron.right") }
        .disabled(workspace?.primaryTabs.first === tab || SubtabUseCase.attachmentParent(for: tab) == nil)
    }
    if !isSelectMode {
      Button { app.actions.duplicateTab(tab, belowTab: tab) } label: { Label("Duplicate", systemImage: "doc.on.doc") }
    }
    FolderPageMenuItems(tab: tab, pages: selectionOrTab)
    if tab.liveState.isMuted {
      Button { app.runtime.browser(for: tab)?.setAudioMuted(false) } label: { Label("Unmute page", systemImage: "speaker.wave.2.fill") }
    } else {
      Button { app.runtime.browser(for: tab)?.setAudioMuted(true) } label: { Label("Mute page", systemImage: "speaker.slash.fill") }
        .disabled(!tab.liveState.hasBrowser)
    }
    Divider()
    // The whole selection one way, the way the clicked page goes (as the split screen commands do), page by page with its
    // sub-pages: a selected sub-page listed before its parent (an upward ⇧-click range) would leave it, and a page already
    // on that side stays.
    Button {
      // One Undo for them all.
      app.actions.sendPagesAcross(roots, toSide: !tab.displayInSideView)
    } label: {
      Label(tab.displayInSideView ? "Shift to Main area" : "Shift to Side page",
            systemImage: tab.displayInSideView ? "rectangle.lefthalf.inset.fill" : "rectangle.righthalf.inset.fill")
    }
    if !isSelectMode { AttachSideMenuItems(tab: tab) }
    if tab.liveState.miniWindowID != nil {
      Button { app.effects.returnFromMiniWindow(tab) } label: { Label("Return to main window", systemImage: "pip.exit") }
    } else {
      Button { app.effects.openMiniWindows(for: [tab]) } label: { Label("Open in mini-window", systemImage: "pip") }
    }
    if !isSelectMode, app.actions.editsApplets(in: workspace) {
      Button { app.actions.pinAsApplet(tab) } label: { Label("Pin page", systemImage: "square.grid.3x2") }
        .disabled(!app.actions.canPinAsApplet(tab))
    }
    Menu {
      // Not across the private browsing boundary (`BrowserActions.canMove`).
      // Quick takes pages too (pages without a home yet; 2026-11-16), not Shared with me or the tour's Playground.
      ForEach(app.library.visibleWorkspaces.filter { $0 !== workspace && !$0.isSharedWithMe && !$0.isPlayground && app.actions.canMove(tab, to: $0) }) { target in
        Button(target.titleWithIcon()) {
          for (i, t) in roots.enumerated() { app.actions.moveTab(t, to: target, stackUndo: i != 0) }
        }
      }
      Divider()
      Button("Create new workspace") {
        let roots = self.roots
        // Private pages go to a new private workspace.
        if tab.isPrivatePage || app.library.agentThreadSourceIsPrivate(tab) {
          let ws = app.actions.createPrivateWorkspace(goTo: false)
          for (i, t) in roots.enumerated() { app.actions.moveTab(t, to: ws, stackUndo: i != 0) }
          app.actions.goToWorkspace(ws)
        } else {
          app.actions.createWorkspace(movingIn: roots)
        }
      }
    } label: {
      Label("Move to…", systemImage: "arrow.left.arrow.right")
    }
    // The tour's practice pages stay in the Playground.
    .disabled(roots.contains(where: \.isPlaygroundPractice))
    Divider()
    Menu {
      if isSelectMode {
        Button("Quit multiselect") { if let ws = workspace { app.actions.clearSelection(in: ws) } }
      } else {
        Button("Select") { app.actions.toggleSelection(tab) }
      }
      if let ws = workspace, ws.liveState.selection.count == ws.tabs.count, isSelectMode {
        Button("Deselect all") { app.actions.clearSelection(in: ws) }
      } else if let ws = workspace {
        Button("Select all") { app.actions.selectAll(in: ws) }
      }
    } label: {
      Label("Multi-select", systemImage: "checklist")
    }
    Divider()
    Menu {
      Button {
        if let url = tab.url { NSSharingServicePicker(items: [url]).show(relativeTo: .zero, of: NSApp.keyWindow?.contentView ?? NSView(), preferredEdge: .minY) }
      } label: { Label("Send outside Dew", systemImage: "square.and.arrow.up") }
      Button {
        guard let url = tab.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        app.toasts.post(Toast(title: "Copied link", text: url.host() ?? "", icon: "link", iconColorRole: .accent))
      } label: { Label("Copy link", systemImage: "link") }
    } label: {
      Label("Share", systemImage: "paperplane.fill")
    }
    Menu {
      Button("Add to Shared Section") {}.disabled(true)
      Button("Create a Private copy") {}.disabled(true)
      Divider()
      Button("Turn on co-browsing") {}.disabled(true)
    } label: {
      Label("Co-browsing", systemImage: "person.line.dotted.person.fill")
    }
    .disabled(true)
    if let host = tab.url?.host() {
      Divider()
      Button {} label: { Label("Settings for \(host)", systemImage: "doc.badge.gearshape") }
        .disabled(true)
    }
  }

  /// One Undo for the pages it closes, started by the first that closes, as the keyboard's Mark as done (a locked page
  /// in a selection is spared there, without "It's locked!"; one picked alone still asks).
  private func markDone() {
    app.markDoneByPointer(roots, showLockWarning: !isSelectMode)
    if isSelectMode, let ws = workspace { app.actions.clearSelection(in: ws) }
  }
}

/// Split with and Separate for pages paired with main pages (`BrowserActions.attach`): a page joins the main page shown
/// (from either section), the main page shown takes the side page shown; a pair's row separates them. Not in Agents.
struct AttachSideMenuItems: View {
  let tab: BrowserTab
  @Environment(AppState.self) private var app

  var body: some View {
    if let workspace = tab.workspace, !workspace.isAgents {
      if tab.displayInSideView {
        if let main = workspace.attachedMain(of: tab) {
          Button { app.actions.detach(tab) } label: {
            Label("Separate from \(Self.short(main.titleForTabRow))", systemImage: "xmark.rectangle")
          }
        } else if let main = workspace.primaryTab, app.actions.canAttach(tab, to: main) {
          Button { app.actions.attach(tab, to: main) } label: {
            Label("Split with \(Self.short(main.titleForTabRow))", systemImage: "rectangle.split.2x1")
          }
        }
      } else if let side = workspace.attachedSide(of: tab) {
        Button { app.actions.detach(side) } label: {
          Label("Separate \(Self.short(side.titleForTabRow))", systemImage: "xmark.rectangle")
        }
      } else if let main = workspace.primaryTab, main !== tab, app.actions.canAttach(tab, to: main) {
        // A main page not shown joins the one shown, as its side page.
        Button { app.actions.attach(tab, to: main) } label: {
          Label("Split with \(Self.short(main.titleForTabRow))", systemImage: "rectangle.split.2x1")
        }
      } else if workspace.primaryTab === tab, let side = workspace.secondaryTab, app.actions.canAttach(side, to: tab) {
        Button { app.actions.attach(side, to: tab) } label: {
          Label("Split with \(Self.short(side.titleForTabRow))", systemImage: "rectangle.split.2x1")
        }
      }
    }
  }

  /// A page's name short enough for a menu item.
  static func short(_ title: String) -> String {
    title.count > 28 ? String(title.prefix(27)) + "…" : title
  }
}
