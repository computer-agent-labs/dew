import Foundation
import Observation

/// Live keyboard state: insert mode, override mode and modifier tracking.
/// The shell observes it for the Insert-mode toast, the focus overlay and ⌘-hold hints.
@MainActor
@Observable
public final class KeyboardModeState {
  /// Sticky Insert mode: Dew shortcuts are off until ⌘⎋ / tab switch.
  public var inInsertMode = false
  /// Area Insert mode was entered for (toast placement: main → accent dot, side → accentAlt dot).
  public var insertModeArea: FocusArea = .primary
  /// Override modifier (fn/🌐 or ⌃) held, or Insert mode active: inverts the shortcut preference.
  public internal(set) var overrideMode = false

  /// Currently held modifiers (∩ flagsThatMatter).
  public internal(set) var currentModifiers: ShortcutModifiers = []
  public internal(set) var currentModifiersTimestamp: TimeInterval = 0
  /// Current modifiers were held ≥ 0.8 s (long press).
  public internal(set) var modifiersLongPressed = false
  /// Current modifiers equal the previous non-empty flags pressed within 0.3 s (double tap).
  public internal(set) var modifiersDoubleTapped = false
  @ObservationIgnored public internal(set) var lastNonEmptyModifiers: (flags: ShortcutModifiers, timestamp: TimeInterval)?
  /// Increments on every modifier double-tap / long-press edge (Lazy Search locks modifiers on it).
  public internal(set) var modifierLockGestureCount = 0
  @ObservationIgnored public internal(set) var lastLockGestureModifiers: ShortcutModifiers = []

  /// The applet places (0-based) whose ⌥ number badges are on screen (⌥ held alone 0.8 s; set by the shell from
  /// `CommandEnvironment.appletShortcutPlaces`). While they show, ⌥ + a shown number opens that applet, also from a
  /// page's text field (2026-10-01).
  public var appletBadgePlaces: Set<Int> = []

  /// Shortcut being recorded in the remap UI (`nil` shortcut = add a new one).
  public var recording: (id: CommandID, shortcut: Shortcut?)? = nil

  public init() {}

  public nonisolated static let longPressInterval: TimeInterval = 0.8
  public nonisolated static let doubleTapInterval: TimeInterval = 0.3
}
