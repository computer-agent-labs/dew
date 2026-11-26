import AppKit
import XCTest
@testable import DewCore

/// Edit ▸ Undo is one item: a field's typing, else Dew's last step, greyed out with neither; ⌘Z reaches Dew's undo
/// through it only where the key may (not in Focus mode while the website is preferred).
@MainActor
final class EditUndoTests: XCTestCase {
  private let page = KeyboardFocusSnapshot(window: .main, responder: .webContent(.primary), editableFocused: false)
  private let typingInPage = KeyboardFocusSnapshot(window: .main, responder: .webContent(.primary), editableFocused: true)
  private let sidebar = KeyboardFocusSnapshot(window: .main, responder: .window)
  private let dewField = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: false, isEmpty: false))
  private let findField = KeyboardFocusSnapshot(window: .main, responder: .findField, editableFocused: true)

  func testWhatUndoDoesWhereTheKeyboardIs() {
    let dew = "Undo Mark as Done"
    let rows: [(String, KeyboardFocusSnapshot, String?, String?, Bool, Bool, EditUndo)] = [
      // label, where, field's typing, Dew's step, by key, key reaches Dew's undo → what it does
      ("Dew's field with typing", dewField, "Undo Typing", dew, true, true, .responder(title: "Undo Typing")),
      ("Dew's field, nothing typed", dewField, nil, dew, true, true, .dew(title: dew)),
      ("page's field", typingInPage, nil, dew, true, true, .responder(title: "Undo")),
      ("find bar's field with typing", findField, "Undo Typing", dew, true, true, .responder(title: "Undo Typing")),
      ("find bar's field, nothing typed: not Dew's undo (a page ⌘W was done with came back)", findField, nil, dew, true, true,
       .responder(title: "Undo")),
      ("DevTools", KeyboardFocusSnapshot(window: .main, responder: .devTools), nil, dew, true, true, .responder(title: "Undo")),
      ("extension popup's field", KeyboardFocusSnapshot(window: .main, responder: .extensionPopup, editableFocused: true), nil, dew, true, true,
       .responder(title: "Undo")),
      ("page, no field", page, nil, dew, true, true, .dew(title: dew)),
      ("sidebar", sidebar, nil, dew, false, true, .dew(title: dew)),
      ("nothing to undo", page, nil, nil, false, true, .none),
      ("⌘Z where it can't be Dew's (Focus mode)", page, nil, dew, true, false, .none),
      ("clicked there: Dew's undo", page, nil, dew, false, false, .dew(title: dew)),
    ]
    for (label, snapshot, field, dewTitle, byKey, reaches, expected) in rows {
      let undo = EditUndo.resolve(snapshot: snapshot, fieldUndoTitle: field, dewTitle: dewTitle, byKey: byKey, keyReachesDewUndo: reaches)
      XCTAssertEqual(undo, expected, label)
      XCTAssertEqual(undo.isEnabled, expected != .none, label)
    }
    XCTAssertEqual(EditUndo.none.title, "Undo")
  }

  /// ⌘Z reaching Edit ▸ Undo by AppKit's own pass (no page saw it) runs Dew's undo as the second pass would: under every
  /// preference outside Focus mode, in Focus mode only where Dew is preferred (or the override key is held), and only
  /// while ⌘Z is one of Undo's keys.
  func testCommandZReachesDewUndoWhereTheKeyMay() {
    let (context, env) = makeEnv()
    let rows: [(ShortcutMappingMode, ShortcutModePreference?, Bool, Bool)] = [
      // mapping, preference (nil: its default), Focus mode → reaches
      (.modern, nil, false, true),
      (.modern, nil, true, false),
      (.traditional, nil, false, true),
      (.traditional, nil, true, false),
      (.traditional, .preferDew, true, true),
    ]
    for (mapping, preference, focusMode, reaches) in rows {
      env.setMappingMode(mapping)
      if let preference { env.setShortcutPreference(preference) }
      context.chrome.focusMode = focusMode
      XCTAssertEqual(env.commandZReachesDewUndo(page, pagePassedOnIt: false), reaches,
                     "\(mapping), \(env.settings.settings.shortcutPreference), Focus \(focusMode)")
    }
    env.keyboard.overrideMode = true
    XCTAssertTrue(env.commandZReachesDewUndo(page, pagePassedOnIt: false), "the override key held gives Dew the key")
    env.keyboard.overrideMode = false
    context.chrome.focusMode = false
    XCTAssertTrue(env.commandZReachesDewUndo(sidebar, pagePassedOnIt: false))
    XCTAssertTrue(env.commandZReachesDewUndo(KeyboardFocusSnapshot(window: .other(htmlFullscreenTabID: nil), responder: .textField(isCommandBar: false, isEmpty: true)),
                                             pagePassedOnIt: false), "Settings' window: its changes' Undo")
    env.shortcuts.setShortcuts([Shortcut("u")], for: .undoLastAction)
    XCTAssertFalse(env.commandZReachesDewUndo(page, pagePassedOnIt: false), "⌘Z taken off Undo: the item's ⌘Z only undoes typing")
  }

  /// Where the second pass declines ⌘Z a page passed on (a mini-window's page, a Peek's or sign-in popup's, an HTML
  /// fullscreen video, a mini-window asking something), the menu doesn't run Dew's undo either: it would undo a step in
  /// the main window, out of sight. A click still may.
  func testCommandZTheSecondPassDeclinedIsntDewUndoThroughTheMenu() {
    let (context, env) = makeEnv()
    env.setMappingMode(.traditional)
    let pipeline = KeyEventPipeline(env: env, translator: FakeKeyTranslator())
    let tabID = UUID()
    let commandZ = KeyEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 1, windowNumber: 0, context: nil,
                                             characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6)!)
    let miniPage = KeyboardFocusSnapshot(window: .miniWindow(tabID: tabID), responder: .webContent(.primary))
    let miniWindow = KeyboardFocusSnapshot(window: .miniWindow(tabID: tabID), responder: .window)
    let fullscreen = KeyboardFocusSnapshot(window: .other(htmlFullscreenTabID: tabID), responder: .webContent(.primary))
    let dew = "Undo Mark as Done"
    func viaMenu(_ snapshot: KeyboardFocusSnapshot, pagePassedOnIt: Bool) -> EditUndo {
      EditUndo.resolve(snapshot: snapshot, fieldUndoTitle: nil, dewTitle: dew, byKey: true,
                       keyReachesDewUndo: env.commandZReachesDewUndo(snapshot, pagePassedOnIt: pagePassedOnIt))
    }
    // label, where, the popup over it: the menu leaves ⌘Z alone whether a page passed on it or no page saw it
    let rows: [(String, KeyboardFocusSnapshot, UUID?)] = [
      ("mini-window's page", miniPage, nil),
      ("mini-window itself", miniWindow, nil),
      ("Peek / sign-in popup", page, UUID()),
      ("HTML fullscreen", fullscreen, nil),
    ]
    for (label, snapshot, popup) in rows {
      context.popupModalTabID = popup
      XCTAssertFalse(pipeline.handleUnconsumedKeyDown(commandZ, snapshot: snapshot), "\(label): the second pass declines it")
      XCTAssertEqual(viaMenu(snapshot, pagePassedOnIt: true), .none, "\(label): the menu leaves it")
      XCTAssertEqual(viaMenu(snapshot, pagePassedOnIt: false), .none, "\(label): no Undo in its shortcuts")
    }
    context.popupModalTabID = nil
    context.promptingMiniWindowTabID = tabID
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(commandZ, snapshot: miniPage), "a mini-window asking something")
    XCTAssertEqual(viaMenu(miniPage, pagePassedOnIt: true), .none)
    context.promptingMiniWindowTabID = nil
    // The main window's page passing on ⌘Z: the second pass runs it there, so the menu never needs to.
    XCTAssertEqual(viaMenu(page, pagePassedOnIt: true), .none)
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(commandZ, snapshot: page), "the main window's page: Dew's undo, by the second pass")
    XCTAssertEqual(EditUndo.resolve(snapshot: miniPage, fieldUndoTitle: nil, dewTitle: dew, byKey: false, keyReachesDewUndo: false),
                   .dew(title: dew), "a click on it may, anywhere")
  }

  private func makeEnv() -> (PreviewCommandContext, CommandEnvironment) {
    let context = PreviewCommandContext.sample()
    context.focusedArea = .primary
    return (context, CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence()))
  }
}
