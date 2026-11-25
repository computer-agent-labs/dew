import DewCore
import SwiftUI

/// Where saved pages go, on the second ⌘S: Unsorted, each shelf and the folders inside it
/// (as paths, "Recipes › Baking"), in the Tag page list's form. Typing filters them, and a name no shelf has offers a
/// new shelf; "Remove from Shelves" comes last. A place every page is in says "Here". A pick moves the pages there (and
/// only there; when that takes them off other places, "Moved to …" with Undo); ⌥⏎ or an ⌥-click puts them there too, keeping them where they are, and while ⌥ is held the highlighted
/// row says "Also here". Every page selected in the sidebar goes at once (`Commands.savablePages`).
struct ShelfPickerModalView: View {
  @Environment(\.commandEnvironment) private var env
  let request: ShelfPickerRequest

  private var options: [ModalOption] {
    guard let env, let library = env.context.shelfLibrary else { return [] }
    let pages = request.pages
    let here = pages.map { Set(library.shelvedPages(for: $0.url).compactMap(\.parentID)) }.reduce(nil as Set<String>?) { all, page in
      all.map { $0.intersection(page) } ?? page
    } ?? []
    var options = library.shelfPlaces.map { place -> ModalOption in
      // Where the pages are already, ⌥ adds nothing: the row keeps saying "Here".
      let isHere = here.contains(place.id)
      return ModalOption(title: place.path, rightText: isHere ? "Here" : nil, icon: Self.icon(place.icon), applyCircleMask: false,
                  optionRightText: isHere ? nil : "Also here", optionAction: { [pages] in
        for page in pages { library.alsoPlacePage(url: page.url, title: page.title, in: place.id) }
      }) { [pages] in
        env.context.moveOnShelves(pages, to: place.id, placeName: place.path, madeShelf: false)
      }
    }
    if pages.contains(where: { library.isShelved($0.url) }) {
      options.append(ModalOption(title: "Remove from Shelves", icon: .symbol("trash"), applyCircleMask: false) { [pages] in
        let ids = pages.flatMap { library.shelvedPages(for: $0.url).map(\.id) }
        env.context.removeFromShelves(ids, toastTitle: "Removed from Shelves", menuName: "Remove from Shelves", subtitle: Self.subtitle(pages))
      })
    }
    return options
  }

  static func icon(_ name: String) -> IconSpec { DewSymbol(rawValue: name).map { .custom($0.rawValue) } ?? .symbol(name) }

  /// The page's title, or how many pages.
  static func subtitle(_ pages: [ShelfPickerRequest.Page]) -> String {
    pages.count == 1 ? pages[0].title : "\(pages.count) pages"
  }

  private func newShelfOption(_ text: String) -> [ModalOption] {
    guard let env, let library = env.context.shelfLibrary else { return [] }
    let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty,
          !library.shelfPlaces.contains(where: { $0.isShelf && $0.path.caseInsensitiveCompare(name) == .orderedSame }) else { return [] }
    let pages = request.pages
    return [ModalOption(title: "New shelf: \(name)", icon: .symbol("plus"), applyCircleMask: false, optionRightText: "Also here",
                        optionAction: {
      let shelf = library.addShelf(title: name)
      for page in pages { library.alsoPlacePage(url: page.url, title: page.title, in: shelf.id) }
    }) {
      let shelf = library.addShelf(title: name)
      env.context.moveOnShelves(pages, to: shelf.id, placeName: shelf.title, madeShelf: true)
    }]
  }

  var body: some View {
    ModalSearchList(
      placeholder: request.pages.count > 1 ? "Pick a shelf for \(request.pages.count) pages" : "Pick a shelf, or type a new one's name",
      iconName: "books.vertical.fill",
      celebratingCompletion: true,
      options: options,
      searchOptionsOverride: newShelfOption,
      settingsView: nil as (() -> EmptyView)?)
      .accessibilityIdentifier("shelves.picker")
  }
}
