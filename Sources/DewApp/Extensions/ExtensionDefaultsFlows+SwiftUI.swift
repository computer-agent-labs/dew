import DewCore
import Foundation
import SwiftUI

// SwiftUI's side of ExtensionDefaultsFlows (ExtensionDefaultsFlows.swift): kept apart so the AppKit twin
// compiles the rest without SwiftUI.

/// "Choose a password manager" / "Choose an ad blocker".
struct ExtensionDefaultChooserView: View {
  enum Kind { case passwordManager, adBlocker }
  let system: ExtensionsSystem
  let kind: Kind

  var body: some View {
    let choices = kind == .passwordManager ? system.passwordManagerChoices : system.adBlockerChoices
    ModalSearchList(
      placeholder: kind == .passwordManager ? "Choose a password manager" : "Choose an ad blocker",
      iconName: kind == .passwordManager ? "key.fill" : "shield.checkerboard",
      celebratingCompletion: true,
      options: choices.enumerated().map { index, choice in
        ModalOption(title: choice.title, subtitle: choice.subtitle, icon: choice.icon, iconSize: 23, applyCircleMask: choice.isExtension,
                    shortcutLabels: ["\(index + 1)"]) { [system] in
          if kind == .passwordManager { system.setDefaultPasswordManager(choice.id) } else { system.setDefaultAdBlocker(choice.id) }
        }
      })
  }
}
