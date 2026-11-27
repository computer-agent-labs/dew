/// An action button's role (`ActionButtonStyle`, ButtonStyles.swift): its colours and its place in a modal's row. Apart
/// from the SwiftUI style so modal models and the AppKit twin (docs/app-ui.md) name it without SwiftUI.
public enum ActionButtonRole: Sendable, CaseIterable {
  case mainAction, secondaryAction, cancelAction, touchIdAction, mildDanger, surpriseDanger
}
