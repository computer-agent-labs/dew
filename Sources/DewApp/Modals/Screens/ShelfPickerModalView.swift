import DewCore
import SwiftUI

/// Where a saved page goes, on the second ⌘S: Unsorted, each shelf and the folders inside it
/// (as paths, "Recipes › Baking"), in the Tag page list's form. Typing filters them, and a name no shelf has offers a
/// new shelf; "Remove from Shelves" comes last. The place the page is now says "Here".
struct ShelfPickerModalView: View {
  @Environment(\.commandEnvironment) private var env
  let request: ShelfPickerRequest

  private var options: [ModalOption] {
    guard let env, let library = env.context.shelfLibrary else { return [] }
    let here = Set(library.shelvedPages(for: request.url).compactMap(\.parentID))
    var options = library.shelfPlaces.map { place in
      ModalOption(title: place.path, rightText: here.contains(place.id) ? "Here" : nil, icon: Self.icon(place.icon), applyCircleMask: false) {
        [request] in
        library.placePage(url: request.url, title: request.title, in: place.id)
      }
    }
    if !here.isEmpty {
      options.append(ModalOption(title: "Remove from Shelves", icon: .symbol("trash"), applyCircleMask: false) { [request] in
        let ids = library.shelvedPages(for: request.url).map(\.id)
        env.context.removeFromShelves(ids, toastTitle: "Removed from Shelves", subtitle: request.title)
      })
    }
    return options
  }

  static func icon(_ name: String) -> IconSpec { DewSymbol(rawValue: name).map { .custom($0.rawValue) } ?? .symbol(name) }

  private func newShelfOption(_ text: String) -> [ModalOption] {
    guard let env, let library = env.context.shelfLibrary else { return [] }
    let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty,
          !library.shelfPlaces.contains(where: { $0.isShelf && $0.path.caseInsensitiveCompare(name) == .orderedSame }) else { return [] }
    return [ModalOption(title: "New shelf: \(name)", icon: .symbol("plus"), applyCircleMask: false) { [request] in
      let shelf = library.addShelf(title: name)
      library.placePage(url: request.url, title: request.title, in: shelf.id)
    }]
  }

  var body: some View {
    ModalSearchList(
      placeholder: "Pick a shelf, or type a new one's name",
      iconName: "books.vertical.fill",
      celebratingCompletion: true,
      options: options,
      searchOptionsOverride: newShelfOption,
      settingsView: nil as (() -> EmptyView)?)
      .accessibilityIdentifier("shelves.picker")
  }
}
