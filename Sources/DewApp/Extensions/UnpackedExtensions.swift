import AppKit
import DewCore

// What `dew://unpacked-extensions` (UnpackedExtensionsPage.swift) lists and how an import records it, apart from the
// page's views.

extension ExtensionsSystem {
  /// An import's extensions from folders: kept for the page (icons copied), merged with earlier imports'.
  func recordUnpacked(_ found: [ImportedExtension], browser: String) {
    guard !found.isEmpty else { return }
    unpackedRecord.merge(unpackedStore.entries(found, browser: browser))
    unpackedStore.save(unpackedRecord)
    unpackedOffer = nil // made again, with the new rows, when a page shows them
  }

  /// Those not in Dew yet (the Extensions manager's row, the command bar's).
  var unpackedToAdd: Int {
    let installed = Set(model.installed.map(\.id))
    return unpackedRecord.entries.filter { !installed.contains($0.dewID) }.count
  }

  /// Dew's list changed: an extension Dew added from the page that isn't in Dew any more is no longer Dew's (saved), so
  /// Remove never takes out a copy loaded again another way. Only on a current list (an early empty one isn't).
  func unpackedInstalledDidChange() {
    guard controller.isInstalledListCurrent, !unpackedRecord.entries.isEmpty else { return }
    let installed = Set(model.installed.map(\.id))
    unpackedOffer?.reconcile(installed: installed)
    if unpackedRecord.forgetOwnershipNotIn(installed) { unpackedStore.save(unpackedRecord) }
  }

  /// The page's rows: Dew's list decides which show added; `addedByDew` which can be turned off.
  func unpackedOfferForPage() -> ImportFolderExtensions {
    if let unpackedOffer { return unpackedOffer }
    let installed = Set(model.installed.map(\.id))
    let offer = ImportFolderExtensions(
      extensions: unpackedRecord.entries.map { $0.imported(iconFile: unpackedStore.iconURL($0)) },
      loader: EngineFolderExtensionLoader(extensions: self), installed: installed, owned: unpackedRecord.owned)
    offer.willLoad = { [weak self] ext in self?.expectImportedInstall(ext) ?? ext.isEnabled }
    offer.didLoad = { [weak self] ext, id in
      guard let self else { return }
      // Chrome gave it another id (its folder's path read differently): it lands where this one would have.
      if id != ext.id { self.land(id, as: ext) }
      self.adoptImportedDefault(ext)
    }
    offer.didNotLoad = { [weak self] ext in self?.model.cancelExpectedInstall(ext.id) }
    offer.didChange = { [weak self, weak offer] in
      guard let self, let offer else { return }
      if self.unpackedRecord.setOwned(offer.owned) { self.unpackedStore.save(self.unpackedRecord) }
    }
    unpackedOffer = offer
    return offer
  }

  /// On in the profiles `ext` came for (off in the others), or in every profile when it names none.
  private func land(_ id: String, as ext: ImportedExtension) {
    let all = model.profileIDs
    let ext = ext.landing(among: all)
    let on = ext.profiles.isEmpty ? (ext.isEnabled ? all : []) : all.filter(ext.onProfiles.contains)
    model.setOn(id, true, inProfiles: on)
    model.setOn(id, false, inProfiles: all.filter { !on.contains($0) })
  }

  /// The profiles they're added to (empty: every profile), for rows not in Dew yet (saved). One in Dew is on where
  /// Settings › Profiles and the panel say, and changed as there (`unpackedProfiles`).
  func setUnpackedProfiles(_ profiles: Set<UUID>, for ids: Set<String>) {
    let offer = unpackedOfferForPage()
    offer.setProfiles(profiles, for: ids)
    for item in offer.items where ids.contains(item.id) {
      guard let i = unpackedRecord.entries.firstIndex(where: { $0.id == item.id }) else { continue }
      unpackedRecord.entries[i].profiles = Array(item.ext.profiles)
      unpackedRecord.entries[i].onProfiles = Array(item.ext.onProfiles)
    }
    unpackedStore.save(unpackedRecord)
  }

  /// A folders page row's profiles: its picker's words and menu (nil with one profile: everything is Personal's).
  /// - In Dew (added, whoever added it): where it's on now, read and changed as Settings › Profiles does
  ///   (`profilesSummary`, `profilesMenu(for:)`), so the page never says other than Settings and the panel.
  /// - Not yet: where Add lands it (`ImportedExtension.landing(among:)`): "All profiles" or the profiles it came for.
  ///   A pick changes that row's only, never to none (`setUnpackedProfiles`). Held while it's being added or taken out.
  // Design exception K20 (X30): an added one's on and off in each profile on its row too, read and changed as Settings ›
  // Profiles does, so the page never contradicts it (2027-01-01).
  func unpackedProfiles(_ item: ImportFolderExtensions.Item, offer: ImportFolderExtensions) -> UnpackedProfiles? {
    guard namesProfiles else { return nil }
    if item.state == .added {
      let id = offer.installedID(of: item.id)
      let shown = profilesSummary(for: id)
      return UnpackedProfiles(text: shown.text, profile: shown.profile, enabled: true) { [weak self] in self?.profilesMenu(for: id) ?? [] }
    }
    let all = profiles.map(\.id)
    let lands = item.ext.landing(among: all).profiles
    let ticked = lands.isEmpty ? Set(all) : lands
    let shown = profilesSummary(of: profiles.filter { ticked.contains($0.id) })
    let id = item.id
    return UnpackedProfiles(text: shown.text, profile: shown.profile, enabled: !item.state.isBusy) { [weak self] in
      guard let self else { return [] }
      return Self.profilesMenu(self.profiles, ticked: ticked, keepsOne: true,
                               all: { [weak self] in self?.setUnpackedProfiles([], for: [id]) },
                               pick: { [weak self] profile, on in
                                 let next = on ? ticked.subtracting([profile]) : ticked.union([profile])
                                 self?.setUnpackedProfiles(next.count == all.count ? [] : next, for: [id])
                               })
    }
  }

  /// Opens the page (the one open in this workspace, if there is one).
  func openUnpackedExtensionsPage() { context.openDewPage(.unpackedExtensions) }

  /// The page still opens once by itself (`openUnpackedExtensionsPageAfterSetup`).
  var opensUnpackedPageAfterSetup: Bool { !unpackedRecord.openedAfterSetup && unpackedToAdd > 0 }

  /// Right after setup: the page opens once by itself, when an import found some not in Dew yet ("Open the page
  /// once").
  func openUnpackedExtensionsPageAfterSetup() {
    guard opensUnpackedPageAfterSetup else { return }
    unpackedRecord.openedAfterSetup = true
    unpackedStore.save(unpackedRecord)
    openUnpackedExtensionsPage()
  }
}

/// A folders page row's picker (`ExtensionsSystem.unpackedProfiles`): its words (with the profile's badge when it's
/// one), whether it takes clicks, and its menu.
struct UnpackedProfiles {
  var text: String
  var profile: BrowserProfile?
  var enabled: Bool
  var menu: @MainActor () -> [DewMenuItem]
}

extension String {
  /// nil for an empty string.
  var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// The engine behind the page's Add: Chrome's "Load unpacked" with the folder, nothing shown
/// (`ExtensionsController.loadUnpacked`), and the model's uninstall to take one out again.
@MainActor
final class EngineFolderExtensionLoader: FolderExtensionLoading {
  let extensions: ExtensionsSystem

  init(extensions: ExtensionsSystem) { self.extensions = extensions }

  func load(_ folder: URL) async -> Result<String, FolderExtensionLoadError> {
    do {
      let id = try await extensions.controller.loadUnpacked(at: folder)
      extensions.installedDidChange()
      return .success(id)
    } catch {
      return .failure(FolderExtensionLoadError("\(error)"))
    }
  }

  func installedIDs() -> Set<String> { Set(extensions.controller.installed.map(\.id)) }

  func remove(_ id: String) async -> Bool {
    do {
      try await extensions.model.uninstall(id)
      extensions.installedDidChange()
      return true
    } catch {
      return false
    }
  }
}
