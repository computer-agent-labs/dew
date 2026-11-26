import AppKit
import DewCore

/// Settings' menu pickers (Control/DewPopUpPicker.swift's `DewPopUpPicker` and `DewLazyPopUp`, in AppKit; main
/// a29e95050): a pop-up button whose menu holds only the chosen item until it opens, then every choice, filled in
/// `menuNeedsUpdate` (which is also when `dew ui click` lists it with Dew in the background: `DewMenuEntry.entries` asks
/// the menu's delegate first). The menu goes back to the chosen item alone only when the choices change.
///
/// Size, as today's: the width it's given (`.frame(width:)`), or its widest choice's (`idealSize`, under `.fixedSize()`),
/// measured once per choice list on a scratch button holding that one item.
///
/// Choices are by place (`index`); a pick calls `picked` with it, and then the button shows what `selected` says the
/// selection is now (a setting can refuse or put off a pick: "Other…" whose folder panel is cancelled).
@MainActor
final class TwinLazyPopUp: NSPopUpButton, NSMenuDelegate {
  struct Choice: Equatable {
    var title: String
    /// An SF Symbol before the title (`DewChoice.systemImage`).
    var symbol: String?
    /// A separator above it (`DewChoice.dividerBefore`).
    var dividerBefore = false

    init(_ title: String, symbol: String? = nil, dividerBefore: Bool = false) {
      self.title = title
      self.symbol = symbol
      self.dividerBefore = dividerBefore
    }
  }

  private(set) var choices: [Choice] = []
  /// The chosen choice's place (nil: the selection isn't one of them, and the button shows no title).
  private(set) var selectedIndex: Int?
  /// Whether the menu holds every choice: it has opened, or been listed.
  private(set) var isFilled = false
  /// A person's (or `dew ui`'s) pick, by place.
  var picked: ((Int) -> Void)?
  /// The selection after a pick, by place (nil: keep the picked one).
  var selected: (() -> Int?)?
  private var ideal: CGSize?

  init() {
    super.init(frame: .zero, pullsDown: false)
    autoenablesItems = false
    menu?.delegate = self
    target = self
    action = #selector(pick(_:))
    applyControlSize()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var controlSize: NSControl.ControlSize {
    didSet {
      guard controlSize != oldValue else { return }
      applyControlSize()
      ideal = nil
    }
  }

  /// The choices and the chosen one. The menu is emptied back to the chosen item only when the choices change.
  func set(_ choices: [Choice], selected index: Int?) {
    let changed = choices != self.choices
    if changed {
      self.choices = choices
      isFilled = false
      ideal = nil
    }
    let index = index.flatMap { choices.indices.contains($0) ? $0 : nil }
    guard changed || index != selectedIndex else { return }
    selectedIndex = index
    showSelection()
  }

  /// The chosen one alone changed (a setting written elsewhere, Reset).
  func show(selected index: Int?) { set(choices, selected: index) }

  /// The button's size for its widest choice, as a menu `Picker` under `.fixedSize()` takes; kept until the choices or the
  /// control size change.
  var idealSize: CGSize {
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

  func menuNeedsUpdate(_ menu: NSMenu) { fill() }

  /// Every choice into the menu, in order, dividers where asked.
  func fill() {
    guard !isFilled, let menu else { return }
    menu.removeAllItems()
    for index in choices.indices {
      if choices[index].dividerBefore, !menu.items.isEmpty { menu.addItem(.separator()) }
      menu.addItem(item(index))
    }
    isFilled = true
    selectShown()
  }

  // MARK: Choosing

  @objc private func pick(_ sender: Any?) {
    let tag = (sender as? NSMenuItem)?.tag ?? selectedItem?.tag
    guard let tag, choices.indices.contains(tag) else { return }
    selectedIndex = tag
    selectShown()
    picked?(tag)
    // The selection as it is now, not as picked.
    if let now = selected?() { selectedIndex = choices.indices.contains(now) ? now : nil }
    selectShown()
  }

  // MARK: Items

  private func showSelection() {
    guard let menu else { return }
    if isFilled { return selectShown() }
    menu.removeAllItems()
    if let selectedIndex { menu.addItem(item(selectedIndex)) }
    selectShown()
  }

  private func selectShown() {
    if let selectedIndex, let item = menu?.items.first(where: { $0.tag == selectedIndex && !$0.isSeparatorItem }) {
      select(item)
    } else {
      select(nil)
    }
  }

  private func item(_ index: Int) -> NSMenuItem {
    let choice = choices[index]
    let item = NSMenuItem(title: choice.title, action: #selector(pick(_:)), keyEquivalent: "")
    item.target = self
    item.tag = index
    if let symbol = choice.symbol { item.image = TwinSettingsRowView.menuImage(symbol) }
    return item
  }

  private func width(of index: Int, font: NSFont) -> CGFloat {
    let choice = choices[index]
    return (choice.title as NSString).size(withAttributes: [.font: font]).width + (choice.symbol == nil ? 0 : 20)
  }

  private func applyControlSize() {
    font = Self.font(controlSize)
  }

  static func font(_ size: NSControl.ControlSize) -> NSFont {
    .systemFont(ofSize: NSFont.systemFontSize(for: size))
  }
}
