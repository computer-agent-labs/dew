import Foundation

/// What to do with a key event.
public enum KeyDispatch: Equatable, Sendable {
  /// Deliver the event to the responder (web page / text field).
  case passThrough
  /// Swallow it (a Dew shortcut ran). The matching keyUp is swallowed too.
  case consume
  /// Swallow it and close the key window (⌘W in a non-main window: DevTools, sheets…).
  case consumeAndCloseKeyWindow
  /// Deliver a modified event instead (override-key pass-through in prefer-website mode).
  case replace(KeyEvent)
}

/// The ordered keyboard pipeline (key down, key up, flags changed).
///
/// Two entry points see key-downs:
/// - `handleKeyDown(_:snapshot:)` — **pre-dispatch**, from the NSEvent local monitor (before the web page).
///   Layer-behind shortcuts are skipped here unless native UI has focus.
/// - `handleUnconsumedKeyDown(_:snapshot:)` — **post-dispatch**, from the engine
///   (`BrowserHandleDelegate.browser(_:handleKeyEvent:isPreDispatch: false)`) when the page did not consume the key.
///   Runs the "second pass": any ⌘ shortcut and every layer-behind shortcut (old same-timestamp re-dispatch).
@MainActor
public final class KeyEventPipeline {
  public let env: CommandEnvironment
  public let translator: any KeyTranslating

  private var context: any CommandContext { env.context }
  private var keyboard: KeyboardModeState { env.keyboard }

  private var lastKeyDownTimestamp: TimeInterval?
  private var clearEventOnKeyUp: (keyCode: UInt16, modifiers: ShortcutModifiers)?
  private var processShortcutOnKeyUp: (keyCode: UInt16, modifiers: ShortcutModifiers)?
  private var storedBlockedPress: (keyCode: UInt16, modifiers: ShortcutModifiers, timestamp: TimeInterval)?
  private var holdingQuit = false
  private let quitTimer = DelayedAction()
  private let longPressTimer = DelayedAction()
  private let escapeUnfocus = DelayedAction()

  /// Day formatter for the once-a-day "Shortcuts disabled" toast.
  public var today: () -> String = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.locale = Locale(identifier: "en_US_POSIX")
    return formatter.string(from: Date())
  }

  public init(env: CommandEnvironment, translator: any KeyTranslating) {
    self.env = env
    self.translator = translator
  }

  // MARK: - Key down (pre-dispatch)

  public func handleKeyDown(_ event: KeyEvent, snapshot: KeyboardFocusSnapshot) -> KeyDispatch {
    guard env.allowsBrowserCommands() else { return .passThrough }
    let keyCharacter = baseCharacter(event)
    let flags = event.relevantModifiers

    // 1. Non-app windows: ⌘W closes them; the HTML-fullscreen video window keeps the PiP shortcut.
    if case .other(let fullscreenTabID) = snapshot.window {
      if flags.contains(.command) && keyCharacter == "w" { return consumed(event, .consumeAndCloseKeyWindow) }
      if let fullscreenTabID, let pip = env.shortcuts.displayShortcut(for: .togglePipInMainPage),
         flags == pip.modifiers, keyCharacter == pip.key.character {
        context.togglePictureInPicture(fullscreenTabID)
        return consumed(event)
      }
      return .passThrough
    }
    if case .none = snapshot.window { return .passThrough }

    // 2. Same event seen again (re-dispatched because the page didn't handle it): second pass.
    if event.timestamp == lastKeyDownTimestamp {
      return secondPass(event, snapshot: snapshot)
    }
    // 3.
    lastKeyDownTimestamp = event.timestamp

    // 4. Shortcut recording (remap UI): any key but Esc becomes the new shortcut.
    if let recording = keyboard.recording {
      if event.keyCode != KeyCode.escape {
        let key = ShortcutKey.fromTranslated(keyCharacter ?? "_")
        let modifiers = flags.subtracting(env.overrideFlag)
        env.shortcuts.update(Shortcut(key, modifiers), replacing: recording.shortcut, for: recording.id)
      }
      keyboard.recording = nil
      return consumed(event)
    }

    // 5. A key press ends a modifier long-press.
    longPressTimer.cancel()

    // 6. No shortcuts while typing in DevTools.
    if snapshot.responder == .devTools { return .passThrough }

    // 6b. The applets' ⌥ number badges are on screen (⌥ held alone 0.8 s): ⌥ + a shown number opens that applet, also
    // from a page's text field, where a quick ⌥ + number types its character (2026-10-01). The state is checked
    // again: a native field, a modal, a popup or a mini-window can have come up while ⌥ was held, or the sidebar gone.
    if flags == .option, !keyboard.appletBadgePlaces.isEmpty, let character = keyCharacter, env.appletShortcutsAllowed(snapshot),
       let place = keyboard.appletBadgePlaces.first(where: { env.shortcuts.appMapping[.goToApplet($0)]?.first?.key.character == character }) {
      env.run(.goToApplet(place), keyboardShortcut: true, eventCharacters: event.characters)
      return consumed(event)
    }

    // 7. ⌘Q: hold (1 s) or double-tap to quit; auto-repeat swallowed.
    if flags.subtracting(.option) == .command && keyCharacter == "q" {
      return handleQuit(event)
    }

    // 8. Esc.
    if event.keyCode == KeyCode.escape {
      // A small panel over the modal / page (the import options) closes first, not what's under it.
      if flags.isEmpty, env.escapeClosesTransientPanel?() == true { return consumed(event) }
      // Only from the window the modal shows in (the main window's Help stays when Esc is pressed in a mini-window).
      if let modal = env.modals.modal, !modal.isPopup, env.modals.showingInMiniWindowTabID == snapshot.miniWindowTabID {
        env.modals.clickOut(keyboardShortcut: true)
        return consumed(event)
      }
      // Esc closes a Peek (as Arc's), but first leaves a field of its page being typed in (below).
      if context.popupModalIsPeek, let popupID = context.popupModalTabID, flags.isEmpty,
         !(snapshot.isWebContent && snapshot.editableFocused) {
        context.handlePopup(popupID, action: .close)
        return consumed(event)
      }
      if context.isSelectMode, env.shortcutMode(includePanelOverride: true, snapshot: snapshot) == .preferDew {
        context.selectedTabIDs = []
        return consumed(event)
      }
      if flags.contains(.command) {
        if context.chrome.focusMode { env.run(.focusMode, keyboardShortcut: true) }
      } else if case .webContent(let area) = snapshot.responder, snapshot.editableFocused,
                env.shortcutMode(ignoreTextField: true, snapshot: snapshot) == .preferDew {
        // Esc leaves the page's text field (focus moves to the hidden focus sink) so single keys work again;
        // the key still reaches the page.
        scheduleEscapeUnfocus(area: area, snapshot: snapshot)
      }
      return .passThrough
    }

    // 9. Lazy Search field: only ⌥A (voice) and Space on an empty field (closes it) are shortcuts.
    var overrideMapping: ShortcutMappingState?
    if case .textField(true, let isEmpty) = snapshot.responder {
      let eventShortcut = Shortcut(ShortcutKey.fromTranslated(keyCharacter ?? "_"), flags)
      let voice = env.shortcuts.shortcuts(for: .toggleRecordingForAssistant).filter { !env.shortcuts.isDisabled($0) }
      let space = env.shortcuts.shortcuts(for: .lazySearch).filter { !env.shortcuts.isDisabled($0) && $0 == Shortcut(.space) }
      guard voice.contains(eventShortcut) || (isEmpty && space.contains(eventShortcut)) else { return .passThrough }
      overrideMapping = env.guaranteedMappingState(snapshot)
    }

    // 10. ⌃H/J/K/L: move focus to main (⇧: split) web area first; the page's smooth scroller does the scrolling.
    if flags.contains(.control), let character = keyCharacter, "jhkl".contains(character) {
      guard env.strictMappingState(snapshot) == .app else { return .passThrough }
      let target: FocusArea = flags.contains(.shift) ? .secondary : .primary
      if context.focusedArea == target { return .passThrough }
      context.setKeyboardFocus(target)
      return context.focusedArea == target ? .passThrough : consumed(event)
    }

    // 11. ⌘; toggles focus main ↔ split (works regardless of the page, unless websites are preferred).
    if keyCharacter == ";" && flags.contains(.command), env.currentShortcutMode != .preferWebsite {
      env.run(.toggleFocus, keyboardShortcut: true)
      return consumed(event)
    }

    // 12. ⌘A selects all pages in multi-select mode.
    if env.strictMappingState(snapshot) == .app, flags.contains(.command), keyCharacter == "a" {
      guard context.isSelectMode else { return .passThrough }
      env.run(.selectAllPages, keyboardShortcut: true)
      return consumed(event)
    }

    // 13. Chrome's reserved shortcuts (Traditional: ⌘T, ⌘W, ⌘N, ⌘⇧N, ⌘⇧T, next / previous page) run before the page,
    // which never gets them: also while one of its fields is typed in, whatever the "If shortcuts conflict…"
    // preference or the override key (Chrome's `IsReservedCommandOrKey`). Dew's own fields and modals keep them.
    if let dispatch = reservedDispatch(event, keyCharacter: keyCharacter, snapshot: snapshot) {
      return dispatch
    }

    // 14. Main dispatch.
    if let dispatch = mainDispatch(event, keyCharacter: keyCharacter, snapshot: snapshot, overrideMapping: overrideMapping) {
      return dispatch
    }

    // 15. Extension `chrome.commands` shortcuts are dispatched by Chromium itself once the key reaches the page.

    // 16. Override pass-through: holding the override key in prefer-website mode delivers the plain key to the page.
    if env.currentShortcutMode == .preferWebsite, keyboard.overrideMode, let replacement = overridePassThrough(event), replacement != event {
      return .replace(replacement)
    }
    return .passThrough
  }

  // MARK: - Key down (post-dispatch, engine)

  /// The page didn't consume the key: run layer-behind / ⌘ shortcuts. Returns whether the app handled it.
  public func handleUnconsumedKeyDown(_ event: KeyEvent, snapshot: KeyboardFocusSnapshot) -> Bool {
    guard env.allowsBrowserCommands() else { return false }
    if case .other = snapshot.window { return false }
    return secondPass(event, snapshot: snapshot) != .passThrough
  }

  private func secondPass(_ event: KeyEvent, snapshot: KeyboardFocusSnapshot) -> KeyDispatch {
    guard let match = secondPassMatch(event, snapshot: snapshot) else { return .passThrough }
    env.run(match.id, keyboardShortcut: true, eventCharacters: event.characters)
    env.classicShortcutNudgeIfNeeded(for: match.shortcut)
    return consumed(event)
  }

  /// The command the "page didn't handle it" second pass would run for `event` (a ⌘ or layer-behind shortcut), if any:
  /// what a key handed to the page becomes when the page passes on it.
  public func secondPassCommand(_ event: KeyEvent, snapshot: KeyboardFocusSnapshot) -> CommandID? {
    secondPassMatch(event, snapshot: snapshot)?.id
  }

  private func secondPassMatch(_ event: KeyEvent, snapshot: KeyboardFocusSnapshot) -> (id: CommandID, shortcut: Shortcut)? {
    // A mini-window asking something ("Open subpage?", a page's question): the page under the question keeps its keys
    // from the shortcuts too. A popup there takes its own commands (`guaranteedMappingState`).
    if let tabID = snapshot.miniWindowTabID, context.isMiniWindowPrompting(tabID), context.popupModalTabID == nil { return nil }
    let flags = event.relevantModifiers
    let state = env.guaranteedMappingState(snapshot)
    let mapping = env.shortcuts.mapping(for: state)
    let pairs = mapping.pairs
    let preferDew = env.currentShortcutMode == .preferDew
    for character in [baseCharacter(event), event.characters?.first].compactMap({ $0 }) {
      for pair in pairs {
        let shortcut = pair.shortcut
        // A page ignoring ⌘Z doesn't trigger Dew undo while the website is preferred, nor while a field is being
        // edited: there ⌘Z is the Edit menu's (undo typing), like ⌘C / ⌘V.
        guard (preferDew && !snapshot.editableFocused) || keyboard.overrideMode || shortcut != Shortcut("z", .command) else { continue }
        let shortcutFlags = shortcut.matchingModifiers(overrideFlag: env.overrideFlag)
        guard shortcutFlags.contains(.command) || env.isLayerBehind(pair.id) || shortcut.layerBehind || shortcut.reserved else { continue }
        // Typing in a field: Chromium reports a typed character's key-down as unhandled (WebKit counted it as handled),
        // so without this `>` typed into a page's field ran ⇧> "Make subpage". Only ⌘ shortcuts, or override mode.
        guard shortcutFlags.contains(.command) || !snapshot.editableFocused || keyboard.overrideMode else { continue }
        guard shortcutFlags == flags, character == shortcut.key.character else { continue }
        return (pair.id, shortcut)
      }
    }
    return nil
  }

  // MARK: - Main dispatch (step 14)

  private func mainDispatch(_ event: KeyEvent, keyCharacter: Character?, snapshot: KeyboardFocusSnapshot,
                            overrideMapping: ShortcutMappingState?) -> KeyDispatch? {
    guard var eventCharacter = keyCharacter else { return nil }
    let override = keyboard.overrideMode
    if override {
      // fn+↑/↓ arrive as PageUp/PageDown: match them as arrows.
      if eventCharacter == "\u{0B}" { eventCharacter = "\u{1E}" } else if eventCharacter == "\u{0C}" { eventCharacter = "\u{1F}" }
    }
    let baseEventCharacter: Character? = event.characters?.first.map { character in
      guard override else { return character }
      if character == ShortcutKey.pageUp.character { return ShortcutKey.upArrow.character }
      if character == ShortcutKey.pageDown.character { return ShortcutKey.downArrow.character }
      return character
    }
    let eventFlags = event.relevantModifiers.subtracting(env.overrideFlag)
    let isSingleKey = eventFlags.subtracting(.shift).isEmpty
    guard let state = overrideMapping ?? env.strictMappingState(snapshot),
          !isSingleKey || env.settings.settings.enableSingleKeyShortcuts else { return nil }

    let shortcutsBlocked = env.shortcutMode(includePanelOverride: true, snapshot: snapshot) == .preferWebsite
    // Layer-behind shortcuts run now when no page has the key (none will hand it back): native UI of the main window,
    // or a mini-window whose page doesn't hold the keyboard (the window itself, just opened or its header clicked).
    let appChromeFocused = snapshot.miniWindowTabID == nil ? context.focusedArea == .app : !snapshot.isWebContent
    let pairs = env.shortcuts.mapping(for: state).pairs
    for character in [eventCharacter, baseEventCharacter].compactMap({ $0 }) {
      var waitsForPage = false
      for pair in pairs {
        let shortcut = pair.shortcut
        guard shortcut.matchingModifiers(overrideFlag: env.overrideFlag) == eventFlags, character == shortcut.key.character else { continue }
        let layerBehind = env.isLayerBehind(pair.id) || shortcut.layerBehind
        guard overrideMapping != nil || !layerBehind || appChromeFocused else {
          // The mapping's keys went through the layout table; Chrome's list didn't.
          let table = env.shortcuts.layoutTable
          waitsForPage = waitsForPage || DefaultShortcuts.chrome.contains { chrome in
            chrome.priority == .pageFirst && chrome.command == pair.id
              && Shortcut(table?.convert(chrome.shortcut.key) ?? chrome.shortcut.key, chrome.shortcut.modifiers) == shortcut
          }
          continue
        }
        if shortcutsBlocked && !env.isGlobal(pair.id) {
          // Blocked: the key goes to the page; a quick second press shows "Shortcuts disabled" (on keyUp).
          if !override { processShortcutOnKeyUp = (event.keyCode, event.modifiers) }
          return nil
        }
        env.run(pair.id, keyboardShortcut: true, eventCharacters: event.characters)
        env.classicShortcutNudgeIfNeeded(for: shortcut)
        return consumed(event)
      }
      // Traditional: the key's page-first Chrome shortcut waits for the page; the character it types doesn't take the key
      // from it (Dvorak: ⌘ + the key typing "w" is ⌘, — Preferences, not Done). Dew's own keys are left as they were.
      if waitsForPage && env.shortcuts.mappingMode == .traditional { return nil }
    }
    return nil
  }

  // MARK: - Chrome's reserved shortcuts (step 13)

  private func reservedDispatch(_ event: KeyEvent, keyCharacter: Character?, snapshot: KeyboardFocusSnapshot) -> KeyDispatch? {
    guard let state = env.strictMappingState(snapshot, overPageTyping: true) else { return nil }
    let flags = event.relevantModifiers
    let pairs = env.shortcuts.mapping(for: state).pairs
    // The key's own character first, as in main dispatch: on a layout without a table (Dvorak) ⌘ + the key typing "t"
    // is still ⌘K. A reserved shortcut runs only when the character that matches is its own.
    for character in [keyCharacter, event.characters?.first].compactMap({ $0 }) {
      let matches = pairs.filter { pair in
        let shortcutFlags = pair.shortcut.matchingModifiers(overrideFlag: env.overrideFlag)
        return (flags == shortcutFlags || flags.subtracting(env.overrideFlag) == shortcutFlags) && character == pair.shortcut.key.character
      }
      if matches.isEmpty { continue }
      guard let pair = matches.first(where: { $0.shortcut.reserved }) else { return nil }
      // A held ⌘T / ⌘N / ⌘⇧N opens one page or workspace: Chrome drops its repeats.
      if !(event.isARepeat && DefaultShortcuts.chromeUnrepeated.contains(pair.id)) {
        env.run(pair.id, keyboardShortcut: true, eventCharacters: event.characters)
      }
      return consumed(event)
    }
    return nil
  }

  // MARK: - Key up

  public func handleKeyUp(_ event: KeyEvent, snapshot: KeyboardFocusSnapshot) -> KeyDispatch {
    guard env.allowsBrowserCommands() else { return .passThrough }
    if baseCharacter(event) == "q" { holdingQuit = false }

    if let previous = clearEventOnKeyUp {
      clearEventOnKeyUp = nil
      if previous.keyCode == event.keyCode && previous.modifiers == event.modifiers { return .consume }
    }

    let isArrowKey = KeyCode.arrows.contains(event.keyCode) && event.modifiers.isDisjoint(with: ShortcutModifiers.flagsThatMatter.subtracting(.function))
    if let blocked = processShortcutOnKeyUp, blocked.keyCode == event.keyCode, blocked.modifiers == event.modifiers, !isArrowKey {
      if let stored = storedBlockedPress, stored.keyCode == event.keyCode, stored.modifiers == event.modifiers,
         event.timestamp - stored.timestamp <= env.timing.blockedShortcutDoublePress {
        showShortcutsDisabledToast()
        storedBlockedPress = nil
      } else {
        storedBlockedPress = (event.keyCode, event.modifiers, event.timestamp)
      }
    } else {
      storedBlockedPress = nil
    }
    processShortcutOnKeyUp = nil
    return .passThrough
  }

  private func showShortcutsDisabledToast() {
    let day = today()
    guard env.settings.settings.shortcutsDisabledToastDay != day else { return }
    env.settings.settings.shortcutsDisabledToastDay = day
    context.showToast(ToastRequest(
      id: "shortcutsDisabled-\(day)", title: "Shortcuts disabled",
      subtitle: "Currently, \(env.currentShortcutMode == .preferDew ? "Dew" : "website") shortcuts are preferred.",
      icon: "keyboard.fill", importance: .critical, sentiment: .negative, decaying: true,
      shortcut: Shortcut(fake: "", env.overrideFlag), shortcutText: "Hold"))
  }

  // MARK: - Modifier flags

  /// `flagsChanged`: override mode, modifier double-tap (0.3 s) and long-press (0.8 s) tracking.
  public func handleFlagsChanged(_ rawModifiers: ShortcutModifiers, timestamp: TimeInterval) {
    guard env.allowsBrowserCommands() else { return }
    let flags = rawModifiers.intersection(.flagsThatMatter)
    longPressTimer.cancel()
    if keyboard.modifiersLongPressed { keyboard.modifiersLongPressed = false }

    env.setOverrideMode(flags.contains(env.overrideFlag))

    var doubleTapped = false
    if !flags.isEmpty, let last = keyboard.lastNonEmptyModifiers {
      doubleTapped = last.flags == flags && abs(last.timestamp - timestamp) < env.timing.modifierDoubleTap
    }
    if !keyboard.currentModifiers.isEmpty {
      keyboard.lastNonEmptyModifiers = (keyboard.currentModifiers, keyboard.currentModifiersTimestamp)
    }
    keyboard.currentModifiers = flags
    keyboard.currentModifiersTimestamp = timestamp
    keyboard.modifiersDoubleTapped = doubleTapped
    updateLockGesture()

    if !flags.isEmpty {
      longPressTimer.schedule(after: env.timing.modifierLongPress) { [weak self] in
        guard let self else { return }
        self.keyboard.modifiersLongPressed = true
        self.updateLockGesture()
      }
    }
  }

  /// Lazy Search modifier locking: evaluated on every
  /// flags change and on the long-press edge; a double-tap *or* a long-press (not both) toggles the held modifiers' lock.
  private func updateLockGesture() {
    guard keyboard.modifiersDoubleTapped != keyboard.modifiersLongPressed else { return }
    keyboard.lastLockGestureModifiers = keyboard.currentModifiers
    keyboard.modifierLockGestureCount += 1
  }

  // MARK: - Helpers

  private func baseCharacter(_ event: KeyEvent) -> Character? {
    translator.baseCharacter(forKeyCode: event.keyCode, useABCLayout: env.shortcuts.layoutTable == nil)
  }

  /// Swallow the event and remember it so the matching keyUp is swallowed too (e.g. Space opening Lazy Search must not
  /// let YouTube see the keyup and pause).
  private func consumed(_ event: KeyEvent, _ dispatch: KeyDispatch = .consume) -> KeyDispatch {
    clearEventOnKeyUp = (event.keyCode, event.modifiers)
    return dispatch
  }

  private func handleQuit(_ event: KeyEvent) -> KeyDispatch {
    // AppKit can omit a key-up during a full-screen transition. A fresh, non-repeated key-down is still
    // a second press; stale hold state must not swallow the user's confirmation.
    guard !event.isARepeat else { return .consume }
    if env.modals.modal == .quitting || env.settings.settings.blockAccidentalQuitProtection {
      quit()
      return consumed(event)
    }
    env.modals.present(.quitting)
    holdingQuit = true
    quitTimer.schedule(after: env.timing.quitHold) { [weak self] in
      guard let self else { return }
      if self.holdingQuit { self.quit() }
      if self.env.modals.modal == .quitting { self.env.modals.dismiss() }
    }
    return consumed(event)
  }

  private func quit() {
    quitTimer.cancel()
    (env.terminate ?? { [context] in context.terminateApp() })()
  }

  private func scheduleEscapeUnfocus(area: FocusArea, snapshot: KeyboardFocusSnapshot) {
    // A popup on top holds the window's web keyboard (the page under it can't take it): its field is the one left.
    let tabID = context.popupModalTabID ?? snapshot.miniWindowTabID ?? (area == .secondary ? context.secondaryTabID : context.primaryTabID)
    guard let tabID else { return }
    let isGoogleDocs = PageFocusScripts.isGoogleDocs(host: context.focusedPageHost)
    escapeUnfocus.schedule(after: isGoogleDocs ? env.timing.escapeUnfocusGoogleDocsDelay : env.timing.escapeUnfocusDelay) { [weak self] in
      self?.context.evaluatePageScript(tabID, script: PageFocusScripts.unfocus, mainFrameOnly: isGoogleDocs)
    }
  }

  /// Old step 16: strip the override flag (fn: PageUp/PageDown/Home/End → arrows).
  private func overridePassThrough(_ event: KeyEvent) -> KeyEvent? {
    guard var characters = event.characters, var ignoring = event.charactersIgnoringModifiers else { return nil }
    var modifiers = event.modifiers
    var keyCode = event.keyCode
    if env.settings.settings.overrideModifier == .function {
      switch characters.first {
      case ShortcutKey.pageDown.character?:
        characters = String(ShortcutKey.downArrow.character); ignoring = characters; keyCode = KeyCode.downArrow
      case ShortcutKey.pageUp.character?:
        characters = String(ShortcutKey.upArrow.character); ignoring = characters; keyCode = KeyCode.upArrow
      case ShortcutKey.home.character?:
        characters = String(ShortcutKey.leftArrow.character); ignoring = characters; keyCode = KeyCode.leftArrow
      case ShortcutKey.end.character?:
        // Old code mapped "→" to "↑" with keyCode 124 (a typo); End → → is the evident intent.
        characters = String(ShortcutKey.rightArrow.character); ignoring = characters; keyCode = KeyCode.rightArrow
      default:
        modifiers = modifiers.subtracting(.function)
      }
    } else {
      modifiers = modifiers.subtracting(env.overrideFlag)
    }
    var replacement = event
    replacement.characters = characters
    replacement.charactersIgnoringModifiers = ignoring
    replacement.modifiers = modifiers
    replacement.keyCode = keyCode
    return replacement
  }
}
