import DewCore
import SwiftUI

/// `.extensionLauncher`: rows are the active extensions, numbered, plus
/// "See all other extensions" (⌥E) which opens the extensions side view.
struct ExtensionLauncherModalView: View {
  @Environment(\.commandEnvironment) private var env

  private var options: [ModalOption] {
    let extensions = env?.activeExtensions ?? []
    var options = extensions.enumerated().map { index, ext -> ModalOption in
      let icon: IconSpec = ext.iconURL.map { .image($0, fallback: "puzzlepiece.extension.fill") } ?? .symbol("puzzlepiece.extension.fill")
      return ModalOption(title: ext.name, icon: icon, shortcutLabels: ["\(index + 1)"]) {
        env?.toggleExtensionPopup(ext.id)
      }
    }
    options.append(ModalOption(title: "See all other extensions", icon: .symbol("puzzlepiece.extension.fill"), shortcutLabels: env?.shortcuts.keycaps(for: .toggleExtensionsManager) ?? []) {
      env?.run(.toggleExtensionsManager)
    })
    return options
  }

  var body: some View {
    ModalSearchList(placeholder: "Search active extensions", iconName: "star.fill", celebratingCompletion: false, options: options)
  }
}
