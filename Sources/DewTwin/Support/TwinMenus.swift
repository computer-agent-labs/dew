import AppKit
import DewCore

/// Menus in AppKit from `DewMenuItem`s (the list today's SwiftUI menus are drawn from, DewMenuItem+SwiftUI.swift's
/// `DewMenuContent`): a button with its symbol, a tick, greyed out when not enabled; a submenu; a divider; a section's
/// title then its items, as AppKit draws a SwiftUI `Section`.
@MainActor
enum TwinMenus {
  static func menu(_ items: [DewMenuItem]) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    add(items, to: menu)
    return menu
  }

  private static func add(_ items: [DewMenuItem], to menu: NSMenu) {
    for item in items {
      switch item.kind {
      case .divider:
        menu.addItem(.separator())
      case .section(let inner):
        if !item.title.isEmpty { menu.addItem(NSMenuItem.sectionHeader(title: item.title)) }
        add(inner, to: menu)
      case .submenu(let inner):
        let entry = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
        entry.image = image(item)
        entry.isEnabled = item.enabled
        entry.submenu = Self.menu(inner)
        menu.addItem(entry)
      case .action(let perform):
        let target = Target(perform)
        let entry = NSMenuItem(title: item.title, action: #selector(Target.run), keyEquivalent: "")
        entry.target = target
        entry.representedObject = target
        entry.image = image(item)
        entry.state = item.checked ? .on : .off
        entry.isEnabled = item.enabled
        if item.role == .destructive {
          // Dew's danger colour (`Color.mildDanger`, raspberry), as today's app draws the workspace menu's Delete.
          entry.attributedTitle = NSAttributedString(string: item.title, attributes: [.foregroundColor: BrandColor.raspberry.nsColor])
        }
        menu.addItem(entry)
      }
    }
  }

  private static func image(_ item: DewMenuItem) -> NSImage? {
    item.image ?? item.systemImage.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
  }

  @MainActor
  private final class Target: NSObject {
    let perform: @MainActor () -> Void
    init(_ perform: @escaping @MainActor () -> Void) { self.perform = perform }
    @objc func run() { perform() }
  }
}

/// A page row's context menu (Sidebar/Rows/TabRowMenuContent.swift's `TabRowMenuContent`, as `DewMenuItem`s): the same
/// items, order, titles, symbols, enabled states and actions.
@MainActor
enum TwinTabRowMenu {
  /// `AttachSideMenuItems`: Split with and Separate for pages paired with main pages (`BrowserActions.attach`): a page
  /// joins the main page shown (from either section), the main page shown takes the side page shown; a pair's row
  /// separates them. Not in Agents.
  static func attachSideItems(for tab: BrowserTab, app: AppState) -> [DewMenuItem] {
    guard let workspace = tab.workspace, !workspace.isAgents else { return [] }
    let split = "rectangle.split.2x1"
    if tab.displayInSideView {
      if let main = workspace.attachedMain(of: tab) {
        return [.button("Separate from \(short(main.titleForTabRow))", systemImage: "xmark.rectangle") { app.actions.detach(tab) }]
      } else if let main = workspace.primaryTab, app.actions.canAttach(tab, to: main) {
        return [.button("Split with \(short(main.titleForTabRow))", systemImage: split) { app.actions.attach(tab, to: main) }]
      }
    } else if let side = workspace.attachedSide(of: tab) {
      return [.button("Separate \(short(side.titleForTabRow))", systemImage: "xmark.rectangle") { app.actions.detach(side) }]
    } else if let main = workspace.primaryTab, main !== tab, app.actions.canAttach(tab, to: main) {
      // A main page not shown joins the one shown, as its side page.
      return [.button("Split with \(short(main.titleForTabRow))", systemImage: split) { app.actions.attach(tab, to: main) }]
    } else if workspace.primaryTab === tab, let side = workspace.secondaryTab, app.actions.canAttach(side, to: tab) {
      return [.button("Split with \(short(side.titleForTabRow))", systemImage: split) { app.actions.attach(side, to: tab) }]
    }
    return []
  }

  /// `AttachSideMenuItems.short`: a page's name short enough for a menu item.
  static func short(_ title: String) -> String {
    title.count > 28 ? String(title.prefix(27)) + "…" : title
  }

  /// `FolderPageMenuItems`: turn the page (or the selection) into a folder, or a divider when they're all in one folder;
  /// move them to another folder (in this workspace or another one it can move to), as pages or as a new divider; take
  /// them out of their folder.
  static func folderItems(for tab: BrowserTab, pages: [BrowserTab], app: AppState) -> [DewMenuItem] {
    // Folders in Quick too (Organize makes them there), not in Shared with me.
    guard let workspace = tab.workspace, !workspace.isSharedWithMe, FolderLayout.isMain(tab) else { return [] }
    let roots = pages.filter { $0.parent.map { !pages.contains($0) } ?? true }.filter(FolderLayout.isMain)
    let shared = app.actions.sharedFolder(of: roots)
    var items: [DewMenuItem] = [.divider]
    items.append(.button(shared != nil ? "Turn into Divider" : "Turn into Folder", systemImage: shared != nil ? "minus" : "folder.badge.plus") {
      switch app.actions.group(roots) {
      case .folder(let folder)?:
        app.sidebar.renamingFolderItemID = folder.id
        app.actions.hints.signal(.folderMade)
      case .divider(let divider)?: app.sidebar.renamingFolderItemID = divider.id
      case nil: break
      }
    })
    // Not the tour's Playground.
    let elsewhere = app.library.visibleWorkspaces.filter {
      $0 !== workspace && !$0.isSharedWithMe && !$0.isPlayground && app.actions.canMove(tab, to: $0) && !FolderLayout.shownFolders(of: $0).isEmpty
    }
    let here = FolderLayout.shownFolders(of: workspace).filter { $0 !== shared }
    let entries = { (folders: [PageFolder]) -> [DewMenuItem] in
      folders.map { folder in
        .menu(folder.displayName, [
          .button("As Pages") { app.actions.move(roots, into: folder) },
          .button("As a New Divider") {
            if let divider = app.actions.moveAsDivider(roots, into: folder) { app.sidebar.renamingFolderItemID = divider.id }
          },
        ])
      }
    }
    if !here.isEmpty || !elsewhere.isEmpty {
      var move: [DewMenuItem] = []
      if elsewhere.isEmpty {
        move = entries(here)
      } else {
        if !here.isEmpty { move.append(.section(workspace.titleWithIcon(), entries(here))) }
        for other in elsewhere { move.append(.section(other.titleWithIcon(), entries(FolderLayout.shownFolders(of: other)))) }
      }
      items.append(.menu("Move to Folder", systemImage: "folder", move))
    }
    if roots.contains(where: { FolderLayout.folder(of: $0) != nil }) {
      items.append(.button("Take Out of Folder", systemImage: "folder.badge.minus") { app.actions.takeOutOfFolder(roots) })
    }
    return items
  }

  static func items(for tab: BrowserTab, app: AppState) -> [DewMenuItem] {
    let workspace = tab.workspace
    let isSelectMode = workspace?.isSelectMode ?? false
    let selectionOrTab: [BrowserTab] = isSelectMode ? (workspace?.liveState.selection ?? [tab]) : [tab]
    let roots = selectionOrTab.selectionRoots
    var items: [DewMenuItem] = []
    // A thread's chat in Agents: Archive or Unarchive, and Delete Chat….
    if !isSelectMode, tab.dewPage == .agentThread, let thread = app.library.agentThread(tab: tab.id) {
      let threadItems = AppExtras.appChat?.threadMenuItems(threadID: thread.id, app: app) ?? []
      if !threadItems.isEmpty { items += threadItems + [.divider] }
    }
    // One Undo for the pages it closes, started by the first that closes, as the keyboard's Mark as done (a locked page
    // in a selection is spared there, without "It's locked!"; one picked alone still asks). (TabRowMenuContent.markDone.)
    items.append(.button("Mark as done", systemImage: "checkmark") {
      // (Tips hear a page marked done by the pointer: `markDoneByPointer`.)
      app.markDoneByPointer(roots, showLockWarning: !isSelectMode)
      if isSelectMode, let ws = workspace { app.actions.clearSelection(in: ws) }
    })
    items.append(.button("Free (unload)", systemImage: "bolt.fill", enabled: isSelectMode || tab.liveState.hasBrowser) {
      for t in selectionOrTab { app.effects.unload(t) }
    })
    items.append(.divider)
    // Nothing is locked in Quick.
    if workspace?.isQuick != true {
      if isSelectMode {
        items.append(.button("Lock all", systemImage: "lock") { app.actions.lockTabs(selectionOrTab, locked: true) })
        items.append(.button("Unlock all", systemImage: "lock.open") { app.actions.lockTabs(selectionOrTab, locked: false) })
      } else {
        items.append(.button(tab.locked ? "Unlock" : "Lock", systemImage: tab.locked ? "lock.open" : "lock") { app.actions.toggleLock(tab) })
      }
    }
    items.append(.menu("Locked Navigation", systemImage: "lock.rotation", enabled: !isSelectMode && tab.locked, [
      .button("Reset to Locked URL", systemImage: "arrow.left", enabled: tab.canGoBackToLockedURL) {
        if let url = app.actions.resetToLockedURL(tab) { app.runtime.navigate(tab, to: url) }
      },
      .button("Edit locked URL", systemImage: "lock.doc") { app.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: tab.id))) },
      .button("Replace locked URL with current", systemImage: "lock.doc", enabled: tab.canGoBackToLockedURL) {
        app.actions.replaceLockedURLWithCurrent(tab)
      },
    ]))
    items.append(.divider)
    items.append(.button("Rename", systemImage: "character.cursor.ibeam") { app.sidebar.renamingTabID = tab.id })
    if isSelectMode {
      items.append(.button("Indent", systemImage: "chevron.right") { app.actions.indentPages(selectionOrTab, indent: true) })
      items.append(.button("Remove indents", systemImage: "chevron.left") { app.actions.indentPages(selectionOrTab, indent: false) })
    } else if tab.isSubTab {
      items.append(.button("Remove indent", systemImage: "chevron.left") { app.actions.removeSubtab(tab) })
    } else {
      // Indent's "not across the hairline" (`SubtabUseCase.attachmentParent`) reads `LockedSection.isEnabled`: today's
      // `TabRowMenuContent` observes the preferences for it, as Classic sidebar's flip keeps the row (`RowUpdate.keep`);
      // the twin makes the menu as it opens, so a kept row's Indent is read afresh.
      items.append(.button("Indent", systemImage: "chevron.right",
                           enabled: !(workspace?.primaryTabs.first === tab || SubtabUseCase.attachmentParent(for: tab) == nil)) {
        app.actions.makeSubtab(tab)
      })
    }
    if !isSelectMode {
      items.append(.button("Duplicate", systemImage: "doc.on.doc") { app.actions.duplicateTab(tab, belowTab: tab) })
    }
    items += folderItems(for: tab, pages: selectionOrTab, app: app)
    if tab.liveState.isMuted {
      items.append(.button("Unmute page", systemImage: "speaker.wave.2.fill") { app.runtime.browser(for: tab)?.setAudioMuted(false) })
    } else {
      items.append(.button("Mute page", systemImage: "speaker.slash.fill", enabled: tab.liveState.hasBrowser) {
        app.runtime.browser(for: tab)?.setAudioMuted(true)
      })
    }
    items.append(.divider)
    items.append(.button(tab.displayInSideView ? "Shift to Main area" : "Shift to Side page",
                         systemImage: tab.displayInSideView ? "rectangle.lefthalf.inset.fill" : "rectangle.righthalf.inset.fill") {
      // One Undo for them all.
      app.actions.sendPagesAcross(roots, toSide: !tab.displayInSideView)
    })
    if !isSelectMode { items += attachSideItems(for: tab, app: app) }
    if tab.liveState.miniWindowID != nil {
      items.append(.button("Return to main window", systemImage: "pip.exit") { app.effects.returnFromMiniWindow(tab) })
    } else {
      items.append(.button("Open in mini-window", systemImage: "pip") { app.effects.openMiniWindows(for: [tab]) })
    }
    if !isSelectMode, app.actions.editsApplets(in: workspace) {
      items.append(.button("Pin page", systemImage: "square.grid.3x2", enabled: app.actions.canPinAsApplet(tab)) { app.actions.pinAsApplet(tab) })
    }
    // Not across the private browsing boundary (`BrowserActions.canMove`). Quick takes pages too (pages without a home yet;
    // 2026-11-16), not Shared with me or the tour's Playground; the tour's practice pages stay in the Playground.
    let targets = app.library.visibleWorkspaces.filter {
      $0 !== workspace && !$0.isSharedWithMe && !$0.isPlayground && app.actions.canMove(tab, to: $0)
    }
    items.append(.menu("Move to…", systemImage: "arrow.left.arrow.right", enabled: !roots.contains(where: \.isPlaygroundPractice), targets.map { target in
      .button(target.titleWithIcon()) { for (i, t) in roots.enumerated() { app.actions.moveTab(t, to: target, stackUndo: i != 0) } }
    } + [.divider, .button("Create new workspace") {
      // Private pages go to a new private workspace; the others to one named for its pages, then by Dew Agent (no more throwaway quick workspaces).
      if tab.isPrivatePage || app.library.agentThreadSourceIsPrivate(tab) {
        let ws = app.actions.createPrivateWorkspace(goTo: false)
        for (i, t) in roots.enumerated() { app.actions.moveTab(t, to: ws, stackUndo: i != 0) }
        app.actions.goToWorkspace(ws)
      } else {
        app.actions.createWorkspace(movingIn: roots)
      }
    }]))
    items.append(.divider)
    var select: [DewMenuItem] = [isSelectMode
      ? .button("Quit multiselect") { if let ws = workspace { app.actions.clearSelection(in: ws) } }
      : .button("Select") { app.actions.toggleSelection(tab) }]
    if let ws = workspace, ws.liveState.selection.count == ws.tabs.count, isSelectMode {
      select.append(.button("Deselect all") { app.actions.clearSelection(in: ws) })
    } else if let ws = workspace {
      select.append(.button("Select all") { app.actions.selectAll(in: ws) })
    }
    items.append(.menu("Multi-select", systemImage: "checklist", select))
    items.append(.divider)
    items.append(.menu("Share", systemImage: "paperplane.fill", [
      .button("Send outside Dew", systemImage: "square.and.arrow.up") {
        if let url = tab.url { NSSharingServicePicker(items: [url]).show(relativeTo: .zero, of: NSApp.keyWindow?.contentView ?? NSView(), preferredEdge: .minY) }
      },
      .button("Copy link", systemImage: "link") {
        guard let url = tab.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        app.toasts.post(Toast(title: "Copied link", text: url.host() ?? "", icon: "link", iconColorRole: .accent))
      },
    ]))
    items.append(.menu("Co-browsing", systemImage: "person.line.dotted.person.fill", enabled: false, [
      .button("Add to Shared Section", enabled: false) {}, .button("Create a Private copy", enabled: false) {}, .divider,
      .button("Turn on co-browsing", enabled: false) {},
    ]))
    if let host = tab.url?.host() {
      items.append(.divider)
      items.append(.button("Settings for \(host)", systemImage: "doc.badge.gearshape", enabled: false) {})
    }
    return items
  }
}

/// A workspace's tile and title menu (Sidebar/SidebarView.swift's `WorkspaceContextMenuContent`): its name greyed as a
/// heading, Rename, Change Icon, More Settings…, then Clean up, then Archive and Delete (Delete alone for an incognito
/// workspace that closes once empty), then Show All Workspaces (the Workspaces sheet). Quick's: its name, Organize…,
/// Clear, Show All Workspaces.
@MainActor
enum TwinWorkspaceMenu {
  static func items(for workspace: Workspace, app: AppState) -> [DewMenuItem] {
    if workspace.isQuick {
      // Quick's name, icon and settings are Dew's, and it's never archived or deleted.
      return [
        .button(workspace.titleWithIcon(), enabled: false) {},
        .divider,
        .button("Organize…", enabled: AppExtras.appChat?.canOrganize(workspace, in: app) == true) {
          AppExtras.appChat?.organize(workspace, in: app)
        },
        .button("Clear", enabled: workspace.tabs.contains(where: LockedSection.isClearTarget)) { app.actions.confirmClearWorkspace(workspace) },
        .divider,
        .button("Show All Workspaces") { app.commandSystem?.env.run(.showAllWorkspaces) },
      ]
    }
    if workspace.isAgents {
      // Agents' name, icon and settings are Dew's too, and it's never archived or deleted. Its pages
      // are threads' chats: no Clear.
      return [
        .button(workspace.titleWithIcon(), enabled: false) {},
        .divider,
        .button("Show All Workspaces") { app.commandSystem?.env.run(.showAllWorkspaces) },
      ]
    }
    var items: [DewMenuItem] = [
      .button("Settings for \(workspace.titleWithIcon())", enabled: false) {},
      .divider,
      .button("Rename") { app.actions.goToWorkspace(workspace); workspace.liveState.editingAttribute = .title },
      .button("Change Icon") { app.actions.goToWorkspace(workspace); workspace.liveState.editingAttribute = .icon },
      .button("More Settings…") { app.actions.goToWorkspace(workspace); workspace.liveState.editingAttribute = .settings },
      .divider,
      // Something Clean up would close: not a locked or Locked-section page (`LockedSection.isClearTarget`).
      .button("Clean up", enabled: workspace.tabs.contains(where: LockedSection.isClearTarget)) { app.actions.confirmClearWorkspace(workspace) },
    ]
    if workspace.closesWhenEmpty {
      items.append(.button("Delete", enabled: !workspace.isBuiltIn) { app.actions.deleteWorkspace(workspace) })
    } else {
      items.append(.button("Archive", enabled: !workspace.isBuiltIn) { app.actions.archiveWorkspace(workspace) })
      // Under Archive: deleting outright, with Undo in its toast, in the danger colour (a destructive item). Not for a
      // built-in one (the tour's Playground): a coloured item doesn't dim when disabled.
      if !workspace.isBuiltIn {
        items.append(.button("Delete", role: .destructive) { app.actions.deleteWorkspace(workspace) })
      }
    }
    items += [
      .divider,
      // The Workspaces sheet: every workspace with its pages (`WorkspaceOverviewModalView`).
      .button("Show All Workspaces") { app.commandSystem?.env.run(.showAllWorkspaces) },
    ]
    return items
  }
}

/// A folder row's menu (Rows/FolderRowViews.swift's `FolderMenuContent` and `MoveToFolderMenu`).
@MainActor
enum TwinFolderMenu {
  static func items(for folder: PageFolder, app: AppState) -> [DewMenuItem] {
    // A thread's folder in Agents: Archive or Unarchive, and Delete Chat….
    var thread: [DewMenuItem] = []
    if folder.workspace?.isAgents == true, let owner = app.library.agentThread(folder: folder.id) {
      let threadItems = AppExtras.appChat?.threadMenuItems(threadID: owner.id, app: app) ?? []
      if !threadItems.isEmpty { thread = threadItems + [.divider] }
    }
    var items: [DewMenuItem] = thread + [
      .button("New Page in Folder", systemImage: "plus") { app.actions.newPage(in: folder) },
      .button("Paste Link into Folder", systemImage: "doc.on.clipboard") { FolderLinkActions.paste(into: folder, app: app) },
      .button("New Divider", systemImage: "minus") {
        let divider = app.actions.createDivider(in: folder)
        app.sidebar.renamingFolderItemID = divider.id
      },
    ]
    if let workspace = folder.workspace {
      let others = FolderLayout.shownFolders(of: workspace).filter { $0 !== folder }
      if !others.isEmpty {
        items.append(.menu("Move to Folder", systemImage: "folder", others.map { target in
          .menu(target.displayName, [
            .button("As Pages") { app.actions.mergeFolder(folder, into: target, asDivider: false) },
            .button("As a Divider") { app.actions.mergeFolder(folder, into: target) },
          ])
        }))
      }
    }
    items += [
      .divider,
      .button("Rename", systemImage: "character.cursor.ibeam") { app.sidebar.renamingFolderItemID = folder.id },
      .button("Change Icon…", systemImage: "face.smiling") { app.sidebar.iconPickerItemID = folder.id },
      .button(folder.isCollapsed ? "Open Folder" : "Close Folder", systemImage: folder.isCollapsed ? "chevron.down" : "chevron.right") {
        app.actions.toggleCollapse(folder)
      },
    ]
    // Up into the Locked section with its pages locked, or back down under the hairline with them unlocked
    // (`LockedSection`). Not with Classic sidebar on: no Locked section. Read from the preferences, as today's
    // `FolderMenuContent` does since a flip keeps the folder's row (`RowUpdate.keep`); the twin makes the menu as it opens,
    // so a kept row's menu is read afresh anyway.
    // (Nor in Quick: nothing is locked there.)
    if app.preferences.lockedSectionEnabled, folder.workspace?.isQuick != true {
      items.append(.button(folder.isLocked ? "Unlock Folder" : "Lock Folder", systemImage: folder.isLocked ? "lock.open" : "lock") {
        app.actions.setLocked(!folder.isLocked, for: folder)
      })
    }
    items += [
      .button("Copy All Links", systemImage: "link") { FolderLinkActions.copy(app.actions.links(in: folder), from: folder.displayName, app: app) },
      .divider,
      .button("Remove Folder, Keep Pages", systemImage: "folder.badge.minus") { app.actions.removeFolder(folder) },
      .button("Mark Folder as Done…", systemImage: "checkmark") { app.actions.requestMarkFolderAsDone(folder) },
    ]
    return items
  }
}

/// A divider row's menu (Rows/FolderRowViews.swift's `DividerMenuContent`).
@MainActor
enum TwinDividerMenu {
  static func items(for divider: PageDivider, folder: PageFolder, app: AppState) -> [DewMenuItem] {
    // Its folder now: a row kept after the divider was dragged into another folder may still name the one it left.
    let own = divider.folder ?? folder
    var items: [DewMenuItem] = [
      .button("New Page Under Divider", systemImage: "plus") { app.actions.newPage(in: own, divider: divider) },
      .button("Paste Link Under Divider", systemImage: "doc.on.clipboard") { FolderLinkActions.paste(into: own, divider: divider, app: app) },
    ]
    if let workspace = folder.workspace {
      let others = FolderLayout.shownFolders(of: workspace).filter { $0 !== own }
      if !others.isEmpty {
        items.append(.menu("Move to Folder", systemImage: "folder", others.map { target in
          .menu(target.displayName, [
            .button("As Pages") { app.actions.moveDivider(divider, into: target, asDivider: false) },
            .button("As a Divider") { app.actions.moveDivider(divider, into: target) },
          ])
        }))
      }
      items.append(.button("Turn into Folder", systemImage: "folder.badge.plus") { app.actions.makeFolder(of: divider) })
    }
    items += [
      .divider,
      .button("Rename", systemImage: "character.cursor.ibeam") { app.sidebar.renamingFolderItemID = divider.id },
      .button("Change Icon…", systemImage: "face.smiling") { app.sidebar.iconPickerItemID = divider.id },
      .button(divider.isCollapsed ? "Open Divider" : "Close Divider", systemImage: divider.isCollapsed ? "chevron.down" : "chevron.right") {
        app.actions.toggleCollapse(divider)
      },
      .button("Copy All Links", systemImage: "link") {
        FolderLinkActions.copy(app.actions.links(in: own, divider: divider), from: divider.name.isEmpty ? "this divider" : divider.name, app: app)
      },
      .divider,
      .button("Remove Divider", systemImage: "minus.circle") { app.actions.removeDivider(divider) },
    ]
    return items
  }
}
