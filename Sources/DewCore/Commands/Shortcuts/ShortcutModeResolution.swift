import Foundation

/// The "If shortcuts conflict…" preference (`ShortcutMode` lives in `DewCore/Shell`).
public typealias ShortcutModePreference = ShortcutMode.Preference

extension ShortcutMode.Preference: Codable {}

public extension ShortcutMode.Preference {
  var text: String {
    switch self {
    case .preferDew: return "Always Dew"
    case .preferWebsiteInFocusMode: return "Dew (not in Focus)"
    case .preferWebsite: return "Always the website"
    }
  }

  var modeDescription: String {
    switch self {
    case .preferDew: return "prefer Dew shortcuts"
    case .preferWebsiteInFocusMode: return "prefer website shortcuts in Focus mode"
    case .preferWebsite: return "prefer website shortcuts"
    }
  }
}

/// Which mapping applies for the key window.
public enum ShortcutMappingState: Sendable, Equatable { case app, popup, popout }

/// Inputs of the shortcut-mode computation, gathered by the caller.
public struct ShortcutModeInputs: Sendable {
  public var preference: ShortcutModePreference
  public var overrideMode: Bool
  public var focusMode: Bool
  /// Skip the text-field check: Esc asks which shortcuts apply once the page's field is left.
  public var ignoreTextField: Bool
  public var includePanelOverride: Bool
  public var mappingState: ShortcutMappingState
  /// First responder is a web view (vs. native UI / window).
  public var firstResponderIsWebContent: Bool
  /// That web view has an editable element focused.
  public var webContentEditableFocused: Bool
  /// Left panel or top bar currently showing (peeking at the chrome in focus mode).
  public var chromePeeking: Bool

  public init(preference: ShortcutModePreference, overrideMode: Bool = false, focusMode: Bool = false, ignoreTextField: Bool = false,
              includePanelOverride: Bool = false, mappingState: ShortcutMappingState = .app, firstResponderIsWebContent: Bool = true,
              webContentEditableFocused: Bool = false, chromePeeking: Bool = false) {
    self.preference = preference; self.overrideMode = overrideMode; self.focusMode = focusMode; self.ignoreTextField = ignoreTextField
    self.includePanelOverride = includePanelOverride; self.mappingState = mappingState
    self.firstResponderIsWebContent = firstResponderIsWebContent; self.webContentEditableFocused = webContentEditableFocused
    self.chromePeeking = chromePeeking
  }
}

public extension ShortcutMode.Preference {
  /// The override key, held, gives Dew the keys everywhere. Intentionally not a swap to the other side, which would
  /// send the key to the website where Dew had it already (a page not being typed in, outside Focus mode).
  static func mode(_ inputs: ShortcutModeInputs) -> ShortcutMode {
    inputs.overrideMode ? .preferDew : withoutOverride(inputs)
  }

  /// Which side has the keys with the override key up.
  static func withoutOverride(_ inputs: ShortcutModeInputs) -> ShortcutMode {
    var preference = inputs.preference
    if !inputs.ignoreTextField {
      if inputs.firstResponderIsWebContent {
        if inputs.webContentEditableFocused { preference = .preferWebsite }
      } else {
        return .preferDew
      }
    }
    switch preference {
    case .preferDew: return .preferDew
    // The page first; the second pass runs what it passes on (`KeyEventPipeline.secondPassMatch`).
    case .preferWebsite: return .preferWebsite
    case .preferWebsiteInFocusMode:
      guard inputs.mappingState == .app else { return .preferDew }
      if inputs.includePanelOverride, inputs.focusMode, inputs.chromePeeking { return .preferDew }
      return inputs.focusMode ? .preferWebsite : .preferDew
    }
  }
}

/// Modern (single-key friendly, default) or Traditional (all browser-classic ⌘ shortcuts).
public enum ShortcutMappingMode: String, Codable, CaseIterable, Sendable {
  case modern, traditional
  public var title: String { rawValue.capitalizingFirstLetter() }
}

/// The override modifier: held, Dew has the keys (`ShortcutModePreference.mode`).
public enum OverrideModifier: String, Codable, CaseIterable, Sendable {
  case function, control
  public var flag: ShortcutModifiers { self == .function ? .function : .control }
}
