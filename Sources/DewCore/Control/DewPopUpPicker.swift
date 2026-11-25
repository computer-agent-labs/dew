import AppKit
import SwiftUI

/// Settings' menu pickers: an AppKit pop-up button whose menu holds only the chosen item until it opens.
///
/// A SwiftUI menu `Picker` builds every item of its menu each time the view around it updates, to show the chosen one's
/// title and, under `.fixedSize()`, to size itself to the widest. On macOS 26 that was 40–75 % of a Settings tab switch's
/// main-thread time, AI's 83 languages alone about 100 ms. This one keeps the chosen item and fills the rest from the
/// same `DewChoice`s as the menu opens
/// (`menuNeedsUpdate`), which is also when `dew ui click` lists it with Dew in the background (`DewMenuEntry.entries`). On
/// macOS 26 a SwiftUI menu `Picker` is this pop-up button, so it looks, sizes and reads to VoiceOver the same.
///
/// Size: the width offered (`.frame(width:)`), or, under `.fixedSize()`, the widest choice's, as a `Picker`'s.
public struct DewPopUpPicker<Value: Hashable>: NSViewRepresentable {
  private let title: String
  @Binding private var selection: Value
  private let choices: [DewChoice<Value>]

  public init(_ title: String = "", selection: Binding<Value>, choices: [DewChoice<Value>]) {
    self.title = title
    _selection = selection
    self.choices = choices
  }

  public func makeCoordinator() -> DewLazyPopUp<Value> { DewLazyPopUp() }

  public func makeNSView(context: Context) -> NSPopUpButton {
    let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
    context.coordinator.attach(popUp)
    update(popUp, context: context)
    return popUp
  }

  public func updateNSView(_ popUp: NSPopUpButton, context: Context) {
    update(popUp, context: context)
  }

  private func update(_ popUp: NSPopUpButton, context: Context) {
    let lazy = context.coordinator
    lazy.controlSize = NSControl.ControlSize(context.environment.controlSize)
    popUp.isEnabled = context.environment.isEnabled
    if !title.isEmpty { popUp.setAccessibilityLabel(title) }
    let binding = $selection
    lazy.set(choices: choices, selected: selection) { binding.wrappedValue = $0; return binding.wrappedValue }
  }

  public func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
    let ideal = context.coordinator.idealSize
    guard let width = proposal.width, width.isFinite else { return ideal }
    return CGSize(width: width, height: ideal.height)
  }
}

/// The pop-up's menu: only the chosen item until it opens, every choice once it has. Kept apart from SwiftUI so it can be
/// tested with a plain `NSPopUpButton`.
@MainActor
public final class DewLazyPopUp<Value: Hashable>: NSObject, NSMenuDelegate {
  public private(set) weak var popUp: NSPopUpButton?
  public private(set) var choices: [DewChoice<Value>] = []
  /// The chosen choice's place in `choices` (nil: the selection isn't one of them, and the button shows no title).
  public private(set) var selectedIndex: Int?
  /// Whether the menu holds every choice: it has opened, or been listed.
  public private(set) var isFilled = false
  var controlSize: NSControl.ControlSize = .regular {
    didSet {
      guard controlSize != oldValue else { return }
      applyControlSize()
      ideal = nil
    }
  }
  private var fingerprint: Int?
  private var pick: (Value) -> Value = { $0 }
  private var ideal: CGSize?

  public func attach(_ popUp: NSPopUpButton) {
    self.popUp = popUp
    popUp.autoenablesItems = false
    popUp.menu?.delegate = self
    popUp.target = self
    popUp.action = #selector(picked(_:))
    applyControlSize()
  }

  /// The choices and the chosen one, at each update. The menu is emptied back to the chosen item only when the choices
  /// change (their titles, values, symbols, dividers or sections). `pick` sets the selection and returns what it is then.
  public func set(choices: [DewChoice<Value>], selected value: Value, pick: @escaping (Value) -> Value) {
    self.pick = pick
    var hasher = Hasher()
    for choice in choices {
      hasher.combine(choice.title)
      hasher.combine(choice.value)
      hasher.combine(choice.systemImage)
      hasher.combine(choice.dividerBefore)
      hasher.combine(choice.section)
    }
    let key = hasher.finalize()
    let changed = key != fingerprint
    if changed {
      fingerprint = key
      self.choices = choices
      isFilled = false
      ideal = nil
    }
    let index = choices.firstIndex { $0.value == value }
    guard changed || index != selectedIndex else { return }
    selectedIndex = index
    showSelection()
  }

  /// The button's size for its widest choice, as a menu `Picker` under `.fixedSize()` takes; measured on a scratch button
  /// with that one item, kept until the choices or the control size change.
  public var idealSize: CGSize {
    if let ideal { return ideal }
    let scratch = NSPopUpButton(frame: .zero, pullsDown: false)
    scratch.controlSize = controlSize
    scratch.font = Self.font(controlSize)
    let font = Self.font(controlSize)
    let widest = choices.indices.max { width(of: $0, font: font) < width(of: $1, font: font) }
    scratch.menu?.addItem(widest.map(item) ?? NSMenuItem(title: "", action: nil, keyEquivalent: ""))
    scratch.selectItem(at: 0)
    let size = scratch.intrinsicContentSize
    let measured = CGSize(width: ceil(size.width), height: ceil(size.height))
    ideal = measured
    return measured
  }

  // MARK: NSMenuDelegate

  public func menuNeedsUpdate(_ menu: NSMenu) {
    fill()
  }

  /// Every choice into the menu, in order: a section's title over its run (`DewChoice.section`), dividers where asked.
  func fill() {
    guard !isFilled, let menu = popUp?.menu else { return }
    menu.removeAllItems()
    var section: String?
    for (index, choice) in choices.enumerated() {
      if choice.section != section {
        section = choice.section
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        if let section { menu.addItem(.sectionHeader(title: section)) }
      } else if choice.dividerBefore, !menu.items.isEmpty {
        menu.addItem(.separator())
      }
      menu.addItem(item(index))
    }
    isFilled = true
    select()
  }

  // MARK: Choosing

  @objc func picked(_ sender: Any?) {
    let tag = (sender as? NSMenuItem)?.tag ?? popUp?.selectedItem?.tag
    guard let tag, choices.indices.contains(tag) else { return }
    selectedIndex = tag
    select()
    // The selection as it is now, not as picked: a setting can refuse or put off a pick ("Other…" whose folder panel is
    // cancelled), and a binding that didn't change brings no update to correct the button.
    let now = pick(choices[tag].value)
    selectedIndex = choices.firstIndex { $0.value == now }
    select()
  }

  // MARK: Items

  private func showSelection() {
    guard let popUp, let menu = popUp.menu else { return }
    if isFilled {
      select()
      return
    }
    menu.removeAllItems()
    if let selectedIndex { menu.addItem(item(selectedIndex)) }
    select()
  }

  private func select() {
    guard let popUp else { return }
    if let selectedIndex, let item = popUp.menu?.items.first(where: { $0.tag == selectedIndex && !$0.isSeparatorItem && !$0.isSectionHeader }) {
      popUp.select(item)
    } else {
      popUp.select(nil)
    }
  }

  private func item(_ index: Int) -> NSMenuItem {
    let choice = choices[index]
    let item = NSMenuItem(title: choice.title, action: #selector(picked(_:)), keyEquivalent: "")
    item.target = self
    item.tag = index
    if let symbol = choice.systemImage { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    return item
  }

  private func width(of index: Int, font: NSFont) -> CGFloat {
    let choice = choices[index]
    return (choice.title as NSString).size(withAttributes: [.font: font]).width + (choice.systemImage == nil ? 0 : 20)
  }

  private func applyControlSize() {
    popUp?.controlSize = controlSize
    popUp?.font = Self.font(controlSize)
  }

  static func font(_ size: NSControl.ControlSize) -> NSFont {
    .systemFont(ofSize: NSFont.systemFontSize(for: size))
  }
}

extension NSControl.ControlSize {
  init(_ size: SwiftUI.ControlSize) {
    switch size {
    case .mini: self = .mini
    case .small: self = .small
    case .large, .extraLarge: self = .large
    default: self = .regular
    }
  }
}
