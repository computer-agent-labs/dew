import Foundation
import Observation

/// Live keyboard state: override mode and modifier tracking.
/// The shell observes it for the focus overlay and ⌘-hold hints.
@MainActor
@Observable
public final class KeyboardModeState {
  /// Override modifier (fn/🌐 or ⌃) held: Dew has the keys, whatever the shortcut preference.
  public internal(set) var overrideMode = false

  /// Currently held modifiers (∩ flagsThatMatter).
  public internal(set) var currentModifiers: ShortcutModifiers = [] {
    didSet { if currentModifiers != oldValue { onCommandPreloadModifiersChanged?() } }
  }
  /// Invoked when `currentModifiers` changes (owned exclusively by `CommandSystem` to re-evaluate speculative
  /// preloading when `⌥` / `⌘` / `⇧` changes while Lazy Search is open). Never observed by views.
  @ObservationIgnored public var onCommandPreloadModifiersChanged: (@MainActor () -> Void)?
  public internal(set) var currentModifiersTimestamp: TimeInterval = 0
  /// Current modifiers were held ≥ 0.8 s (long press).
  public internal(set) var modifiersLongPressed = false
  /// Current modifiers equal the previous non-empty flags pressed within 0.3 s (double tap).
  public internal(set) var modifiersDoubleTapped = false
  @ObservationIgnored public internal(set) var lastNonEmptyModifiers: (flags: ShortcutModifiers, timestamp: TimeInterval)?
  /// Increments on every modifier double-tap / long-press edge (Lazy Search locks modifiers on it).
  public internal(set) var modifierLockGestureCount = 0
  @ObservationIgnored public internal(set) var lastLockGestureModifiers: ShortcutModifiers = []

  /// The favorite places (0-based) whose ⌥ number badges are on screen (⌥ held alone 0.8 s; set by the shell from
  /// `CommandEnvironment.favoriteShortcutPlaces`). While they show, ⌥ + a shown number opens that favorite, also from a
  /// page's text field.
  public var favoriteBadgePlaces: Set<Int> = []

  /// Shortcut being recorded in the remap UI (`nil` shortcut = add a new one).
  public var recording: (id: CommandID, shortcut: Shortcut?)? = nil {
    didSet { if recordingRefused != nil { recordingRefused = nil } }
  }
  /// Keys this recording refused (⌘Q: `ShortcutStore.refusal`): its popover says why and it goes on recording. Any
  /// change of `recording` (a key taken, Esc, the popover closing, another slot) clears it.
  public var recordingRefused: Shortcut?
  /// Dew Agent's shortcut card ("Press the shortcut you want"): the next key combination goes here instead of to a command,
  /// nil for Esc, and nothing is written (the card checks it and the person confirms).
  @ObservationIgnored public var capture: (@MainActor (Shortcut?) -> Void)?
  /// Whether a capture is waiting (the card's field shows it).
  public var capturing = false

  public init() {}

  public nonisolated static let longPressInterval: TimeInterval = 0.8
  public nonisolated static let doubleTapInterval: TimeInterval = 0.3
}
