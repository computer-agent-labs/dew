import Foundation

extension Commands {
  static var pages: [CommandDefinition] {
    [
      CommandDefinition(.doneMainPage, row: { env in
        CommandRow(title: "Mark page as done", subtitle: pageSubtitle(env, secondary: false), icon: .symbol("checkmark"),
                   disabled: noTarget(env, secondary: false), category: .pages, keywords: "close tab", priority: .critical)
      }) { inv in
        inv.withSelectionTarget(.miniWindowAndPrimaryTab) { target in inv.env.markDone(target, source: inv.source) }
      },

      CommandDefinition(.toggleAssistant, row: { _ in
        CommandRow(title: "Ask Dew", subtitle: "Q&A about the current page", icon: .custom("dew.sparkle.filled"), newFeature: true,
                   category: .pages, keywords: "chat faq help ai gpt answer", priority: .high)
      }) { inv in
        inv.context.performAIAction(.toggleAssistant, tabID: inv.context.activeTabID)
      },

      // ⌥A: first press records, the second asks the transcript.
      CommandDefinition(.toggleRecordingForAssistant, row: { _ in
        CommandRow(title: "Ask Dew (using voice)", subtitle: "Q&A about the current page", icon: .custom("dew.sparkle.filled"), newFeature: true,
                   category: .pages, keywords: "chat faq help ai gpt answer voice record", priority: .high)
      }) { inv in
        inv.context.performAIAction(.toggleVoiceRecording, tabID: inv.context.activeTabID)
      },

      CommandDefinition(.translatePage, row: { env in
        CommandRow(title: "Translate page", subtitle: "to \(env.context.preferredLanguage)", icon: .symbol("character.bubble.fill"),
                   category: .pages, keywords: "language ai gpt translation", priority: .high)
      }) { inv in
        inv.context.performAIAction(.translate, tabID: inv.tabID(.activeTab))
      },

      CommandDefinition(.rewordContent, row: { _ in
        CommandRow(title: "Reword page content", subtitle: "Change tone, translate, simplify…", icon: .custom("dew.sparkle.filled"),
                   category: .pages, keywords: "chat faq help ai gpt", priority: .high)
      }) { inv in
        guard inv.tabID(.primaryTab) != nil else { return }
        inv.modals.present(.lazySearch(LazySearchRequest(filter: .ai)))
      },

      CommandDefinition(.summarizeMainPage, row: { _ in
        CommandRow(title: "Summarize page", icon: .symbol("doc.plaintext.fill"), newFeature: true, category: .pages,
                   keywords: "report recap", priority: .high)
      }) { inv in
        guard let tabID = inv.tabID(.primaryTab) else { return }
        inv.context.performAIAction(.summarize, tabID: tabID)
      },

      CommandDefinition(.copyLinkMainPage, row: { env in
        CommandRow(title: "Copy page link", subtitle: pageSubtitle(env, secondary: false), icon: .symbol("link"),
                   disabled: noTarget(env, secondary: false), category: .pages, keywords: "tab url", priority: .low)
      }) { inv in
        guard let tabID = inv.tabID(.miniWindowAndPrimaryTab) else { return }
        inv.env.copyLink(tabID)
      },

      CommandDefinition(.moveMainPage, row: { env in
        CommandRow(title: "Move page", subtitle: pageSubtitle(env, secondary: false), icon: .symbol("arrow.up.arrow.down"),
                   disabled: noTarget(env, secondary: false), category: .pages, keywords: "tab", priority: .high)
      }) { inv in
        inv.withSelectionTarget(.primaryTab) { target in inv.modals.present(.workspaceMoveView(target), keyboardShortcut: inv.keyboardShortcut) }
      },

      CommandDefinition(.enterInsertMode, row: { env in
        CommandRow(title: "Enter insert mode", subtitle: "temporarily deactivate Dew shortcuts", icon: .symbol("keyboard"),
                   disabled: env.context.primaryTabID == nil, category: .pages, keywords: "shortcuts interfere deactivate focus", priority: .high)
      }) { inv in
        guard let tabID = inv.tabID(.primaryTab) else { return }
        inv.env.enterInsertMode(area: .primary, tabID: tabID)
      },

      CommandDefinition(.exitInsertMode, global: true, row: { _ in
        CommandRow(title: "Exit insert mode", icon: .symbol("keyboard"), category: .pages, keywords: "tab", priority: .medium,
                   fixedShortcut: Shortcut(.escape, .command))
      }) { inv in
        inv.env.exitInsertMode()
      },

      CommandDefinition(.togglePipInMainPage, row: { env in
        CommandRow(title: "Toggle Picture in Picture", icon: .symbol("pip.enter"), disabled: env.context.primaryTabID == nil,
                   category: .pages, keywords: "tab pip video picture-in-picture", priority: .medium)
      }) { inv in
        guard let tabID = inv.tabID(.primaryTab) else { return }
        inv.context.togglePictureInPicture(tabID)
      },

      CommandDefinition(.doneSidePage, row: { env in
        CommandRow(title: "Mark side page as done", subtitle: pageSubtitle(env, secondary: true), icon: .symbol("checkmark"),
                   disabled: noTarget(env, secondary: true), shiftOption: true, category: .pages, keywords: "close tab", priority: .critical)
      }) { inv in
        inv.withSelectionTarget(.secondaryTab) { target in inv.env.markDone(target, source: inv.source, showLockWarningForSelection: true) }
      },

      CommandDefinition(.summarizeSidePage, row: { _ in
        CommandRow(title: "Summarize side page", icon: .symbol("doc.plaintext.fill"), newFeature: true, shiftOption: true, category: .pages,
                   keywords: "report recap", priority: .high)
      }) { inv in
        guard let tabID = inv.tabID(.secondaryTab) else { return }
        inv.context.performAIAction(.summarize, tabID: tabID)
      },

      CommandDefinition(.copyLinkSidePage, row: { env in
        // Old quirk kept: subtitle ignores multi-select, disabled only when there's no split tab.
        CommandRow(title: "Copy side page link", subtitle: pageSubtitle(env, secondary: true, selectionAware: false), icon: .symbol("link"),
                   disabled: env.context.secondaryTabID == nil, shiftOption: true, category: .pages, keywords: "tab url", priority: .low)
      }) { inv in
        guard let tabID = inv.tabID(.secondaryTab) else { return }
        inv.env.copyLink(tabID)
      },

      CommandDefinition(.moveSidePage, row: { env in
        CommandRow(title: "Move side page", subtitle: pageSubtitle(env, secondary: true), icon: .symbol("arrow.up.arrow.down"),
                   disabled: noTarget(env, secondary: true), shiftOption: true, category: .pages, keywords: "tab", priority: .low)
      }) { inv in
        inv.withSelectionTarget(.secondaryTab) { target in inv.modals.present(.workspaceMoveView(target), keyboardShortcut: inv.keyboardShortcut) }
      },

      CommandDefinition(.doneMainSubPages, row: { env in
        CommandRow(title: "Close all subpages", icon: .symbol("checkmark"), disabled: env.context.primaryTab?.childIDs.isEmpty != false,
                   category: .pages, keywords: "delete sub tabs subtabs indented", priority: .low)
      }) { inv in
        guard let tabID = inv.tabID(.primaryTab) else { return }
        inv.env.closeSubpages(of: tabID, source: inv.source)
      },

      CommandDefinition(.doneSideSubPages, row: { env in
        CommandRow(title: "Close all side subpages", icon: .symbol("checkmark"), disabled: env.context.secondaryTab?.childIDs.isEmpty != false,
                   category: .pages, keywords: "delete sub tabs subtabs indented", priority: .low)
      }) { inv in
        guard let tabID = inv.tabID(.secondaryTab) else { return }
        inv.env.closeSubpages(of: tabID, source: inv.source)
      },

      CommandDefinition(.enterInsertModeInSideView, row: { env in
        CommandRow(title: "Insert mode in side page", subtitle: "temporarily deactivate Dew shortcuts", icon: .symbol("keyboard"),
                   disabled: env.context.secondaryTabID == nil, shiftOption: true, category: .pages,
                   keywords: "shortcuts interfere deactivate focus", priority: .low)
      }) { inv in
        guard let tabID = inv.tabID(.secondaryTab) else { return }
        inv.env.enterInsertMode(area: .secondary, tabID: tabID)
      },

      CommandDefinition(.togglePipInSidePage, row: { env in
        CommandRow(title: "Toggle Picture in Picture in side page", icon: .symbol("pip.enter"), disabled: env.context.secondaryTabID == nil,
                   shiftOption: true, category: .pages, keywords: "tab pip video picture-in-picture split screen", priority: .medium)
      }) { inv in
        guard let tabID = inv.tabID(.secondaryTab) else { return }
        inv.context.togglePictureInPicture(tabID)
      },

      CommandDefinition(.goBackToMainLockedUrl, row: { env in
        CommandRow(title: "Reset page to locked URL", subtitle: pageSubtitle(env, secondary: false, selectionAware: false), icon: .symbol("lock.rotation"),
                   disabled: env.context.primaryTab.map { !$0.canGoBackToLockedURL } ?? true, category: .webNavigation, keywords: "go back", priority: .medium)
      }) { inv in
        inv.withSelectionTarget(.miniWindowAndPrimaryTab) { target in inv.context.goBackToLockedURL(target.tabIDs) }
      },

      CommandDefinition(.goBackToSideLockedUrl, row: { env in
        CommandRow(title: "Reset side page to locked URL", subtitle: pageSubtitle(env, secondary: true, selectionAware: false), icon: .symbol("lock.rotation"),
                   disabled: env.context.secondaryTab.map { !$0.canGoBackToLockedURL } ?? true, shiftOption: true, category: .webNavigation,
                   keywords: "go back", priority: .medium)
      }) { inv in
        inv.withSelectionTarget(.secondaryTab) { target in inv.context.goBackToLockedURL(target.tabIDs) }
      },

      CommandDefinition(.editLockedUrl, row: { env in
        CommandRow(title: "Edit locked URL", subtitle: pageSubtitle(env, secondary: false, selectionAware: false), icon: .symbol("lock.doc"),
                   disabled: env.context.primaryTab.map { !$0.isLocked } ?? true, category: .customization, keywords: "go back", priority: .low)
      }) { inv in
        guard let tabID = inv.tabID(.primaryTab) else { return }
        inv.modals.present(.editLockedUrl(tabID: tabID))
      },

      CommandDefinition(.editSideLockedUrl, row: { env in
        CommandRow(title: "Edit locked side URL", subtitle: pageSubtitle(env, secondary: true, selectionAware: false), icon: .symbol("lock.doc"),
                   disabled: env.context.secondaryTab.map { !$0.isLocked } ?? true, shiftOption: true, category: .customization,
                   keywords: "go back", priority: .low)
      }) { inv in
        guard let tabID = inv.tabID(.secondaryTab) else { return }
        inv.modals.present(.editLockedUrl(tabID: tabID))
      },
    ]
  }
}

public extension CommandEnvironment {
  /// Mark pages as done (incl. the "It's locked!" alert).
  func markDone(_ target: ModalTarget, source: ActionOrigin, showLockWarningForSelection: Bool = false) {
    switch target {
    case .selection(let ids):
      for (index, id) in ids.enumerated() {
        markDone(tabID: id, source: source, stackUndo: index > 0, showLockWarning: showLockWarningForSelection)
      }
      context.selectedTabIDs = []
    case .tab(let id):
      markDone(tabID: id, source: source, stackUndo: false, showLockWarning: true)
    }
  }

  func markDone(tabID: UUID, source: ActionOrigin, stackUndo: Bool, showLockWarning: Bool) {
    guard let tab = context.tab(tabID) else { return }
    // An applet isn't marked as done: the app leaves it (locked or not), and it stays pinned.
    guard tab.isLocked, !context.isApplet(tabID) else {
      context.closeTab(tabID, source: source, stackUndo: stackUndo, userInitiated: true, canUndo: true)
      return
    }
    guard showLockWarning else { return }
    let children = tab.childIDs.compactMap(context.tab).filter { !$0.isPendingDeletion && !$0.isLocked }
    var buttons = [ModalButton(title: "Unlock", style: .mainAction) { [weak self] in self?.context.setTabLocked([tabID], locked: false) }]
    if !children.isEmpty {
      buttons.append(ModalButton(title: "Mark \(children.count) \("subpage".pluralize(count: children.count)) as done",
                                 keyboardShortcuts: ["option", "D"], style: .secondaryAction) { [weak self] in
        guard let self else { return }
        for child in children { self.context.closeTab(child.id, source: source, stackUndo: false, userInitiated: true, canUndo: true) }
        self.modals.dismiss()
      })
    }
    modals.present(.sensitiveOperation(SensitiveOperation(title: "It's locked!", message: "You need to unlock this page before marking it as done!",
                                                          icon: .symbol("lock.fill"), buttons: buttons)))
  }

  /// Close every non-locked, non-pending child page.
  func closeSubpages(of tabID: UUID, source: ActionOrigin) {
    guard let tab = context.tab(tabID) else { return }
    let children = tab.childIDs.compactMap(context.tab).filter { !$0.isPendingDeletion && !$0.isLocked }
    for (index, child) in children.enumerated() {
      context.closeTab(child.id, source: source, stackUndo: index > 0, userInitiated: true, canUndo: true)
    }
  }

  /// Copy a page's URL and show "Link copied".
  func copyLink(_ tabID: UUID) {
    guard let tab = context.tab(tabID), let url = tab.url else { return }
    context.copyToPasteboard(url.absoluteString)
    context.showToast(ToastRequest(title: "Link copied", subtitle: url.absoluteString, icon: "link.circle.fill", importance: .critical,
                                   primary: !tab.isInSideView))
  }
}
