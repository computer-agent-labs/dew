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
  /// Old `Shortcut.Mode.Preference.getMode(overrideMode:focusMode:ignoreTextField:includePanelOverride:)`.
  static func mode(_ inputs: ShortcutModeInputs) -> ShortcutMode {
    var preference = inputs.preference
    if !inputs.ignoreTextField {
      if inputs.firstResponderIsWebContent {
        if inputs.webContentEditableFocused { preference = .preferWebsite }
      } else {
        return .preferDew
      }
    }
    switch preference {
    case .preferDew: return ShortcutMode.preferDew.invert(if: inputs.overrideMode)
    // The page first; the second pass runs what it passes on (`KeyEventPipeline.secondPassMatch`).
    case .preferWebsite: return ShortcutMode.preferWebsite.invert(if: inputs.overrideMode)
    case .preferWebsiteInFocusMode:
      guard inputs.mappingState == .app else { return ShortcutMode.preferDew.invert(if: inputs.overrideMode) }
      if inputs.includePanelOverride, inputs.focusMode, inputs.chromePeeking { return .preferDew }
      return (inputs.focusMode ? ShortcutMode.preferWebsite : .preferDew).invert(if: inputs.overrideMode)
    }
  }
}

/// Modern (single-key friendly, default) or Traditional (all browser-classic ⌘ shortcuts).
public enum ShortcutMappingMode: String, Codable, CaseIterable, Sendable {
  case modern, traditional
  public var title: String { rawValue.capitalizingFirstLetter() }
}

/// Hold-to-invert override modifier.
public enum OverrideModifier: String, Codable, CaseIterable, Sendable {
  case function, control
  public var flag: ShortcutModifiers { self == .function ? .function : .control }
}
