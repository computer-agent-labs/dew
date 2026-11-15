import AppKit
import SwiftUI

// SwiftUI's menu content drawn from `DewMenuItem`s (DewMenuItem.swift): kept apart so the AppKit twin
// shares the items without SwiftUI.

extension DewMenuRole {
  var buttonRole: ButtonRole {
    switch self {
    case .destructive: return .destructive
    case .cancel: return .cancel
    }
  }
}

/// A menu's items from `DewMenuItem`s: `Menu { DewMenuContent(items) } label: { … }.opensMenu(items)`.
public struct DewMenuContent: View {
  let items: [DewMenuItem]

  public init(_ items: [DewMenuItem]) { self.items = items }

  public var body: some View {
    ForEach(items.indices, id: \.self) { index in row(items[index]) }
  }

  @ViewBuilder
  private func row(_ item: DewMenuItem) -> some View {
    switch item.kind {
    case .action(let action):
      Button(role: item.role.map(\.buttonRole), action: action) { label(item) }.disabled(!item.enabled)
    case .submenu(let children):
      Menu { DewMenuContent(children) } label: { label(item) }.disabled(!item.enabled)
    case .divider:
      Divider()
    case .section(let children):
      Section(item.title) { DewMenuContent(children) }
    }
  }

  @ViewBuilder
  private func label(_ item: DewMenuItem) -> some View {
    if item.checked {
      Label(item.title, systemImage: "checkmark")
    } else if let image = item.image {
      Image(nsImage: image)
      Text(item.title)
    } else if let symbol = item.systemImage {
      Label(item.title, systemImage: symbol)
    } else {
      Text(item.title)
    }
  }
}

/// One choice of a menu `Picker`, as `DewPicker` draws it and `dew ui` lists it. From macOS 27 SwiftUI draws a menu
/// `Picker` itself, with no AppKit pop-up button under it to read (seen on 27.2.1, 2026-11-14), so its choices are
/// given as data: the same list draws the menu and is what `dew` lists and picks from.
public struct DewChoice<Value: Hashable> {
  public var title: String
  public var value: Value
  public var systemImage: String?
  /// A divider above it in the menu.
  public var dividerBefore: Bool
  /// The titled group it's in: choices next to each other with the same section are one group.
  public var section: String?

  public init(_ title: String, _ value: Value, systemImage: String? = nil, dividerBefore: Bool = false, section: String? = nil) {
    self.title = title
    self.value = value
    self.systemImage = systemImage
    self.dividerBefore = dividerBefore
    self.section = section
  }

  /// `choices` in runs of one section (nil: none).
  static func groups(_ choices: [DewChoice]) -> [(section: String?, choices: [DewChoice])] {
    choices.reduce(into: []) { groups, choice in
      if let last = groups.indices.last, groups[last].section == choice.section {
        groups[last].choices.append(choice)
      } else {
        groups.append((choice.section, [choice]))
      }
    }
  }

  /// What `dew ui click` lists for `choices`, the selected one checked; a pick sets `selection`, as choosing it does.
  @MainActor public static func items(_ choices: [DewChoice], selection: Binding<Value>) -> [DewMenuItem] {
    groups(choices).flatMap { group -> [DewMenuItem] in
      let items = group.choices.flatMap { choice in
        (choice.dividerBefore ? [DewMenuItem.divider] : [])
          + [.button(choice.title, checked: choice.value == selection.wrappedValue) { selection.wrappedValue = choice.value }]
      }
      return group.section.map { [.section($0, items)] } ?? items
    }
  }
}

/// A menu `Picker` drawn from `DewChoice`s and marked with them (`.opensMenu(_:)`), so with Dew in the background
/// `dew ui click` lists its choices and `dew ui pick` chooses one without the menu opening, on macOS 27 too. Style,
/// size and accessibility go on it as on a `Picker`.
public struct DewPicker<Value: Hashable>: View {
  private let title: String
  @Binding private var selection: Value
  private let choices: [DewChoice<Value>]

  public init(_ title: String = "", selection: Binding<Value>, choices: [DewChoice<Value>]) {
    self.title = title
    _selection = selection
    self.choices = choices
  }

  public var body: some View {
    let groups = DewChoice.groups(choices)
    Picker(title, selection: $selection) {
      ForEach(groups.indices, id: \.self) { index in
        if let section = groups[index].section {
          Section(section) { rows(groups[index].choices) }
        } else {
          rows(groups[index].choices)
        }
      }
    }
    .opensMenu(DewChoice.items(choices, selection: $selection))
  }

  private func rows(_ choices: [DewChoice<Value>]) -> some View {
    ForEach(choices.indices, id: \.self) { index in
      let choice = choices[index]
      if choice.dividerBefore { Divider() }
      if let symbol = choice.systemImage {
        HStack { Image(systemName: symbol); Text(choice.title) }.tag(choice.value)
      } else {
        Text(choice.title).tag(choice.value)
      }
    }
  }
}
