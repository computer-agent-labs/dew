#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The lag suites' input and layout helpers (moved out of UILagTests.swift): SwiftUI-free, so the AppKit twin
// (docs/app-ui.md) shares it.

@MainActor enum LagInput {
  /// A configured shortcut, pressed with its modifiers.
  static func press(_ shortcut: Shortcut, in w: NSWindow) async {
    if let (key, mods) = input(shortcut) { await E2EInput.press(key, modifiers: mods, in: w) }
  }

  /// The same at once (`E2EInput.pressNow`): no yield, nothing of the app runs before it returns.
  static func pressNow(_ shortcut: Shortcut, in w: NSWindow) {
    if let (key, mods) = input(shortcut) { E2EInput.pressNow(key, modifiers: mods, in: w) }
  }

  private static func input(_ shortcut: Shortcut) -> (E2EInput.Key, NSEvent.ModifierFlags)? {
    var mods: NSEvent.ModifierFlags = []
    if shortcut.modifiers.contains(.command) { mods.insert(.command) }
    if shortcut.modifiers.contains(.shift) { mods.insert(.shift) }
    if shortcut.modifiers.contains(.option) { mods.insert(.option) }
    if shortcut.modifiers.contains(.control) { mods.insert(.control) }
    let special: [ShortcutKey: E2EInput.Key] = [.upArrow: .upArrow, .downArrow: .downArrow, .leftArrow: .leftArrow,
                                                .rightArrow: .rightArrow, .escape: .escape, .space: .space, .return: .returnKey]
    return (special[shortcut.key] ?? E2EInput.Key.character(shortcut.key.character)).map { ($0, mods) }
  }
}

@MainActor enum LagLayout {
  /// The sidebar docked and shown (as the tests expect); returns how to put it back.
  static func dock(_ app: AppState) -> @MainActor () -> Void {
    let layout = app.layout
    let (floating, shown, focus) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel, app.focus.focusMode)
    if focus { app.setFocusMode(false) }
    if floating { layout.leftPanelFloatingEnabled = false }
    if !shown { layout.showLeftPanel = true }
    return {
      if app.focus.focusMode != focus { app.setFocusMode(focus) }
      if layout.showLeftPanel != shown { layout.showLeftPanel = shown }
      if layout.leftPanelFloatingEnabled != floating { layout.leftPanelFloatingEnabled = floating }
    }
  }
}
