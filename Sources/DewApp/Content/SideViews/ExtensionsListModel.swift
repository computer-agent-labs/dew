import Foundation
import Observation
import DewCore

/// Thin `@Observable` wrapper around `ExtensionsController`: mirrors `installed` and refreshes
/// it whenever the controller reports a change (install/uninstall/enable/update). One instance lives per engine
/// (`ContentAssociated`), so multiple `ExtensionsSideView` mounts share the same list and `onChange` hook.
@MainActor
@Observable
final class ExtensionsListModel {
  @ObservationIgnored private let controller: any ExtensionsController
  private(set) var installed: [ExtensionInfo] = []

  init(controller: any ExtensionsController) {
    self.controller = controller
    installed = controller.installed
    controller.onChange = { [weak self] in
      guard let self else { return }
      installed = self.controller.installed
    }
  }

  var webStoreURL: URL { controller.webStoreURL }

  func refresh() async {
    await controller.refresh()
    installed = controller.installed
  }

  func setEnabled(_ id: String, _ enabled: Bool) {
    Task { try? await controller.setEnabled(id, enabled: enabled) }
  }

  func uninstall(_ id: String) {
    Task { try? await controller.uninstall(id) }
  }

  func loadUnpacked(at url: URL) {
    Task { _ = try? await controller.loadUnpacked(at: url) }
  }
}
