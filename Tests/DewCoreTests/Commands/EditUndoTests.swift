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

  func testWhatUndoDoesWhereTheKeyboardIs() {
    let dew = "Undo Mark as Done"
    let rows: [(String, KeyboardFocusSnapshot, String?, String?, Bool, Bool, EditUndo)] = [
      // label, where, field's typing, Dew's step, by key, key reaches Dew's undo → what it does
      ("Dew's field with typing", dewField, "Undo Typing", dew, true, true, .responder(title: "Undo Typing")),
      ("Dew's field, nothing typed", dewField, nil, dew, true, true, .dew(title: dew)),
      ("page's field", typingInPage, nil, dew, true, true, .responder(title: "Undo")),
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

  /// ⌘Z reaching Edit ▸ Undo runs Dew's undo as the second pass would: under every preference outside Focus mode, in
  /// Focus mode only where Dew is preferred (or the override key is held), and only while ⌘Z is one of Undo's keys.
  func testCommandZReachesDewUndoWhereTheKeyMay() {
    let context = PreviewCommandContext.sample()
    context.focusedArea = .primary
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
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
      XCTAssertEqual(env.commandZReachesDewUndo(page), reaches, "\(mapping), \(env.settings.settings.shortcutPreference), Focus \(focusMode)")
    }
    env.keyboard.overrideMode = true
    XCTAssertTrue(env.commandZReachesDewUndo(page), "the override key held gives Dew the key")
    env.keyboard.overrideMode = false
    context.chrome.focusMode = false
    XCTAssertTrue(env.commandZReachesDewUndo(sidebar))
    env.shortcuts.setShortcuts([Shortcut("u")], for: .undoLastAction)
    XCTAssertFalse(env.commandZReachesDewUndo(page), "⌘Z taken off Undo: the item's ⌘Z only undoes typing")
  }
}
