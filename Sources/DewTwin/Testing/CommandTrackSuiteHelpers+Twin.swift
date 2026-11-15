import AppKit
import Carbon.HIToolbox
import DewCore

// The command-bar track's key helpers (CommandBar/E2E/KeyboardTypingSuites.swift's, which waits for its surface:
// Config/twin-waiting.txt), for the suites the twin compiles that use them (RealWorldSuite.swift). Today's, word for word;
// they go when that file comes back.
extension CommandTrackSuites {
  /// A key's press and release (with its modifiers' flagsChanged around it), to post in one go.
  @MainActor static func keyEvents(_ character: Character, modifiers: NSEvent.ModifierFlags = [], in w: NSWindow) -> [NSEvent] {
    E2EInput.Key.character(character).map { keyEvents($0, modifiers: modifiers, in: w) } ?? []
  }

  @MainActor static func keyEvents(_ key: E2EInput.Key, modifiers: NSEvent.ModifierFlags = [], in w: NSWindow) -> [NSEvent] {
    let command = modifiers.contains(.command)
    return [command ? E2EInput.flagsChanged(.command, keyCode: UInt16(kVK_Command), in: w) : nil,
            E2EInput.keyEvent(.keyDown, key: key, modifiers: modifiers, in: w),
            E2EInput.keyEvent(.keyUp, key: key, modifiers: modifiers, in: w),
            command ? E2EInput.flagsChanged([], keyCode: UInt16(kVK_Command), in: w) : nil].compactMap { $0 }
  }
}
