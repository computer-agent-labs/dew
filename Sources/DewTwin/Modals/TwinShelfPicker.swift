import AppKit
import DewCore

/// Where a saved page goes, on the second ⌘S (Modals/Screens/ShelfPickerModalView.swift's `ShelfPickerModalView`, in
/// AppKit): the twin's list modal (`TwinModalSearchList`) with the books' icon and the celebration on picking, its rows
/// Unsorted, each shelf and the folders inside it as paths ("Recipes › Baking"), "Here" at the right of the places the
/// page is in now, then "Remove from Shelves" while it's on any; typing filters them, and a name no shelf has offers
/// "New shelf: <name>", which makes the shelf and puts the page on it.
@MainActor
enum TwinShelfPicker {
  static func view(for modal: Modal, env: CommandEnvironment, app: AppState) -> NSView? {
    guard case .shelfPicker(let request) = modal else { return nil }
    let list = TwinModalSearchList(env: env, app: app, placeholder: "Pick a shelf, or type a new one's name", iconName: "books.vertical.fill",
                                   celebratingCompletion: true, options: options(request, env: env),
                                   searchOptionsOverride: { text in newShelfOption(text, request: request, env: env) })
    list.setAccessibilityIdentifier("shelves.picker")
    // Today's `options` is a computed property, read again whenever the shelves change while it's open (a page saved or a
    // shelf made elsewhere): the rows follow, what's typed stays.
    let observation = TwinObservation(read: {
      guard let library = env.context.shelfLibrary else { return }
      _ = library.shelfPlaces
      _ = library.shelvedPages(for: request.url)
    }, changed: { [weak list] _ in list?.replaceOptions(options(request, env: env)) })
    objc_setAssociatedObject(list, &observationKey, observation, .OBJC_ASSOCIATION_RETAIN)
    return list
  }

  private nonisolated(unsafe) static var observationKey: UInt8 = 0

  /// `ShelfPickerModalView.icon`: one of Dew's own symbols by its name, else an SF Symbol name or an emoji.
  static func icon(_ name: String) -> IconSpec { DewSymbol(rawValue: name).map { .custom($0.rawValue) } ?? .symbol(name) }

  private static func options(_ request: ShelfPickerRequest, env: CommandEnvironment) -> [TwinModalOption] {
    guard let library = env.context.shelfLibrary else { return [] }
    let here = Set(library.shelvedPages(for: request.url).compactMap(\.parentID))
    var options = library.shelfPlaces.map { place in
      TwinModalOption(title: place.path, rightText: here.contains(place.id) ? "Here" : nil, icon: icon(place.icon), applyCircleMask: false) {
        library.placePage(url: request.url, title: request.title, in: place.id)
      }
    }
    if !here.isEmpty {
      options.append(TwinModalOption(title: "Remove from Shelves", icon: .symbol("trash"), applyCircleMask: false) {
        let ids = library.shelvedPages(for: request.url).map(\.id)
        env.context.removeFromShelves(ids, toastTitle: "Removed from Shelves", subtitle: request.title)
      })
    }
    return options
  }

  /// A typed name no shelf has: "New shelf: <name>" makes it and puts the page on it.
  private static func newShelfOption(_ text: String, request: ShelfPickerRequest, env: CommandEnvironment) -> [TwinModalOption] {
    guard let library = env.context.shelfLibrary else { return [] }
    let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty,
          !library.shelfPlaces.contains(where: { $0.isShelf && $0.path.caseInsensitiveCompare(name) == .orderedSame }) else { return [] }
    return [TwinModalOption(title: "New shelf: \(name)", icon: .symbol("plus"), applyCircleMask: false) {
      let shelf = library.addShelf(title: name)
      library.placePage(url: request.url, title: request.title, in: shelf.id)
    }]
  }
}
