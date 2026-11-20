import Foundation

/// The twin's name for the statics shared code reads from the theme picker (ThemePickerView.swift is SwiftUI; the twin's
/// picker is DewTwin's `TwinThemePicker`).
public enum ThemePickerView {
  /// What the picker (and Settings' Theme row) says in an incognito workspace, in place of its controls. The picker's
  /// card puts each sentence in its own paragraph; elsewhere it's one line. (`ThemePickerView.incognitoMessageParts`.)
  public static let incognitoMessageParts = ["Incognito has its own look.", "Switch to another workspace to change your theme."]
  public static let incognitoMessage = incognitoMessageParts.joined(separator: " ")
}
