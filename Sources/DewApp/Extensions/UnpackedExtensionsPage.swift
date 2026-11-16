import AppKit
import DewCore
import SwiftUI

// `dew://unpacked-extensions`: the other browsers' extensions from folders (developer mode's "Load unpacked"), to add
// one by one. Imports record what they found (`UnpackedExtensionsRecord`); the page lists that record and never opens a
// folder, so it brings no macOS prompt by itself: only Add reads the folder.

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

  /// On in every workspace, or off (as it was in the other browser): where the import's other extensions land.
  private func land(_ id: String, as ext: ImportedExtension) {
    model.move(id, to: ext.isEnabled ? .global : .disabled, from: nil)
  }

  /// Opens the page (the one open in this workspace, if there is one).
  func openUnpackedExtensionsPage() {
    let url = DewPage.unpackedExtensions.url
    if let open = context.tabs.first(where: { DewPage.page($0.url) == .unpackedExtensions && $0.workspaceID == currentWorkspaceID }) {
      context.goToTab(open.id)
    } else {
      context.createTab(url: url, options: TabOpenOptions(createLast: true))
    }
  }

  /// Right after setup: the page opens once by itself, when an import found some not in Dew yet ("Open the page
  /// once").
  func openUnpackedExtensionsPageAfterSetup() {
    guard !unpackedRecord.openedAfterSetup, unpackedToAdd > 0 else { return }
    unpackedRecord.openedAfterSetup = true
    unpackedStore.save(unpackedRecord)
    openUnpackedExtensionsPage()
  }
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

/// Dew's own page in a pane (`PaneCards`): today, only `dew://unpacked-extensions`.
struct DewPageView: View {
  let page: DewPage
  @Environment(AppState.self) private var app

  var body: some View {
    switch page {
    case .unpackedExtensions:
      if let extensions = app.commandSystem?.extensions {
        UnpackedExtensionsPageView(system: extensions)
      }
    }
  }
}

/// "From folders on your Mac": one row each, with its own icon, its name, what it can reach in a few words (Chrome's
/// lines when opened), and Add / Added.
struct UnpackedExtensionsPageView: View {
  let system: ExtensionsSystem
  @Environment(Palette.self) private var palette: Palette?
  @State private var expanded: Set<String> = []
  @State private var hovered: String?
  private var theme: CommandTheme { CommandTheme(palette) }

  var body: some View {
    let offer = system.unpackedOfferForPage()
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        header(offer)
        if offer.items.isEmpty {
          Text("No extensions from folders on this Mac. When you import from another browser, the ones you loaded there with developer mode show up here.")
            .font(.system(size: 13.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
          VStack(spacing: 0) {
            ForEach(Array(offer.items.enumerated()), id: \.element.id) { index, item in
              row(item, offer: offer, last: index == offer.items.count - 1)
            }
          }
          .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .textBackgroundColor).opacity(0.78)))
          .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
          .e2eFrame("unpacked.list")
          VStack(alignment: .leading, spacing: 4) {
            Text("Nothing is copied: each stays in its folder, and your changes there show up after Dew restarts.")
            Text("Back here any time from the Extensions manager.")
          }
          .font(.system(size: 12.5)).foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: 640, alignment: .leading)
      .padding(.horizontal, 32)
      .padding(.top, 64)
      .padding(.bottom, 40)
      .frame(maxWidth: .infinity)
    }
    .e2eFrame("unpacked.page")
  }

  // MARK: Header

  private func header(_ offer: ImportFolderExtensions) -> some View {
    let browsers = Array(Set(system.unpackedRecord.entries.map(\.browser))).sorted()
    let named = browsers.isEmpty ? "another browser" : browsers.formatted(.list(type: .or))
    return VStack(alignment: .leading, spacing: 10) {
      Text("From folders on your Mac").font(.system(size: 26, weight: .bold))
      Text("Extensions you loaded in \(named) with developer mode. Each runs code from its folder, with everything it asks for, so nothing is added until you pick it.")
        .font(.system(size: 14)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }

  // MARK: Rows

  private func row(_ item: ImportFolderExtensions.Item, offer: ImportFolderExtensions, last: Bool) -> some View {
    let open = expanded.contains(item.id)
    let entry = system.unpackedRecord.entries.first { $0.id == item.id }
    return VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .center, spacing: 12) {
        icon(item)
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(verbatim: item.ext.name).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
            if !item.ext.isEnabled {
              Text("off in \(entry?.browser ?? "the other browser")").font(.system(size: 12)).foregroundStyle(.tertiary)
            }
          }
          if case .failed(let reason) = item.state {
            Text(verbatim: reason).font(.system(size: 12.5)).foregroundStyle(Color.orange).lineLimit(2)
              .e2eFrame("unpacked.failed.\(item.id)")
          } else {
            Text(verbatim: ExtensionPermissionMessages.summary(item.lines)).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Button {
          withAnimation(.easeInOut(duration: 0.18)) { if open { expanded.remove(item.id) } else { expanded.insert(item.id) } }
        } label: {
          Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .rotationEffect(.degrees(open ? 180 : 0)).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.dewPlain)
        .accessibilityLabel(open ? "Hide details" : "Show details")
        .e2eFrame("unpacked.expand.\(item.id)")
        addButton(item, offer: offer)
      }
      if open { details(item) }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .overlay(alignment: .bottom) {
      if !last { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5).padding(.leading, 60) }
    }
    .e2eFrame("unpacked.row.\(item.id)")
  }

  private func icon(_ item: ImportFolderExtensions.Item) -> some View {
    Group {
      if let file = item.ext.iconFile, let image = NSImage(contentsOf: file) {
        Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
      } else {
        Image(systemName: "puzzlepiece.extension.fill").font(.system(size: 17)).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
      }
    }
    .frame(width: 32, height: 32)
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
  }

  /// Chrome's lines, the folder and Show in Finder.
  private func details(_ item: ImportFolderExtensions.Item) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      if item.lines.isEmpty {
        Text("It asks for no special access.").font(.system(size: 12.5))
      } else {
        ForEach(item.lines, id: \.self) { line in
          Text(verbatim: "•  \(line)").font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
      }
      if let folder = item.ext.folder {
        HStack(spacing: 8) {
          Text(verbatim: (folder.path as NSString).abbreviatingWithTildeInPath).font(.system(size: 12)).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle)
          Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            .buttonStyle(.dewPlain).font(.system(size: 12, weight: .medium)).foregroundStyle(theme.accent)
        }
        .padding(.top, 2)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
    .padding(.leading, 44)
    .e2eFrame("unpacked.details.\(item.id)")
  }

  /// Add, a spinner, then "Added" (hovered: "Remove", which takes it out of Dew, for one Dew added from here).
  @ViewBuilder private func addButton(_ item: ImportFolderExtensions.Item, offer: ImportFolderExtensions) -> some View {
    Group {
      if item.state.isBusy {
        ProgressView().controlSize(.small).frame(width: 92, height: 28)
      } else if item.state == .added {
        let removable = offer.canTurnOff(item.id)
        let removing = removable && hovered == item.id
        Button { Task { await offer.toggle(item.id) } } label: {
          Text(removing ? "Remove" : item.landsOn ? "✓ Added" : "✓ Added, off")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(removing ? Color.red : Color.green)
            .frame(width: 92, height: 28)
            .background(Capsule().fill((removing ? Color.red : Color.green).opacity(0.12)))
        }
        .buttonStyle(.dewPlain)
        .disabled(!removable)
        // Pointer action: none — the hover look
        .onHover { hovered = $0 ? item.id : (hovered == item.id ? nil : hovered) }
        .dewToolTip(removable ? "Remove it from Dew" : "It's already in Dew")
      } else {
        Button { Task { await offer.toggle(item.id) } } label: {
          Text("Add").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 92, height: 28)
            .background(Capsule().fill(theme.accent))
        }
        .buttonStyle(.dewPlain)
      }
    }
    .e2eFrame("unpacked.add.\(item.id)")
  }
}
