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
