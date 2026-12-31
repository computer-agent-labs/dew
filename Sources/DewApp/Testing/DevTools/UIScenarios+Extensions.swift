#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Extensions per profile: the manager, the install prompt, Workspace Settings and the folders page,
/// with a second profile ("Work") so the profile parts show.
extension UIScenarios {
  /// The profile `extprofiles…` scenarios add (their reset deletes it).
  static var extensionScenarioProfile: BrowserProfile?

  static func setUpExtensionScenario(_ scenario: Scenario, app: AppState, ws: Workspace?) async {
    app.preferences.colorScheme = .light
    app.updatePalette()
    giveKnownExtensionsTheirIcons(app)
    extensionScenarioProfile = app.actions.createProfile(name: "Work")
    if let ws, let model = app.extensions?.model {
      // 1Password pinned on this workspace's profile, Grammar Helper off.
      if !model.isPinned("aeblfdkhhhdcdjpifhhbdiojplfjncoa", in: ws.id) {
        model.setPinned("aeblfdkhhhdcdjpifhhbdiojplfjncoa", in: ws.id, pinned: true)
        pinnedByScenario.append("aeblfdkhhhdcdjpifhhbdiojplfjncoa")
      }
    }
    switch scenario {
    case .extmanager:
      app.rightPanel.sideViewType = .extensions
      app.rightPanel.showing = true
    case .extinstall:
      app.commandSystem?.env.modals.present(.installExtensionPrompt(extensionName: "Dark Reader", icon: .symbol("puzzlepiece.extension.fill"),
                                                                     isTest: false))
    case .extwssettings:
      ws?.liveState.editingAttribute = .settings
    case .extunpacked:
      // `dew://unpacked-extensions` with two from folders, its "Adds to <Profile>" chip over them.
      guard let extensions = app.extensions else { break }
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-ui-unpacked", isDirectory: true)
      let personal = BrowserProfile.personalID
      extensions.recordUnpacked([
        ImportedExtension(id: "kmgnfhlkbjpacbgcjimjhmkdlgmepcfo", name: "Fixture Dev Tool", manifest: #"{"permissions":["tabs"]}"#,
                          folder: folder.appendingPathComponent("dev-tool")).landing(in: personal),
        ImportedExtension(id: "lcbmlnhaonmckfjnbgkbjmkphanmoeid", name: "Reading Ruler", manifest: "{}", isEnabled: false,
                          folder: folder.appendingPathComponent("ruler")).landing(in: personal),
      ], browser: "Chrome")
      extensions.openUnpackedExtensionsPage()
    default:
      break
    }
    try? await Task.sleep(for: .milliseconds(600))
  }

  static func resetExtensionScenario(_ scenario: Scenario, app: AppState) async {
    switch scenario {
    case .extunpacked:
      if let tab = app.commandSystem?.env.context.tabs.first(where: { DewPage.page($0.url) == .unpackedExtensions }) {
        app.closeTab(tab.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
      }
      app.extensions?.unpackedRecord = UnpackedExtensionsRecord()
      app.extensions?.unpackedOffer = nil
    case .extinstall:
      app.commandSystem?.env.modals.dismiss()
    case .extwssettings:
      app.currentWorkspace?.liveState.editingAttribute = nil
    default:
      break
    }
    if let ws = app.currentWorkspace, let model = app.extensions?.model {
      for id in pinnedByScenario { model.setPinned(id, in: ws.id, pinned: false) }
    }
    pinnedByScenario = []
    if let profile = extensionScenarioProfile { app.actions.deleteProfile(profile.id) }
    extensionScenarioProfile = nil
    app.preferences.colorScheme = .magic
    app.updatePalette()
  }
}
