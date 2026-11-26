import AppKit
import SwiftUI

/// Dew's own list for a control's menu, in place of AppKit's: in Dew's popover under the control (`dewPopover`: our
/// glass bubble with its tip, as every Dew popover), filled solid with the theme's background (the list was
/// see-through; it opens over a card's text, which read through the frame's glass fill), with rows like the sidebar's
/// create menu (`SidebarCreateMenu`). Rows come from `DewMenuItem`s (`DewMenuListRows`): an action each, a divider as a
/// hairline, a section's or submenu's items under its title.
///
/// The pointer or ↑ ↓ pick a row, a click or Return / Space run it, Esc or a click outside closes it (`DewPopover`'s
/// `.transient`). The keys reach it only while it's open: its window takes the keyboard as it shows. VoiceOver opens it from its control and presses a row. At
/// most `maxWidth` wide (a longer title ends in …) and `maxHeight` tall (more rows scroll).
public extension View {
  /// Shows `items` in Dew's list under this control while `isPresented` (`DewMenuList`). `id`: the list's E2E and
  /// accessibility id; each row's is `<id>.<index>`, by its place in `DewMenuListRows.rows`. `hiddenFromAgents`:
  /// `dew ui state` doesn't list its window (a list on a card only the person answers).
  func dewMenuList(isPresented: Binding<Bool>, items: [DewMenuItem], id: String, label: String,
                   hiddenFromAgents: Bool = false) -> some View {
    dewPopover(isPresented: isPresented, arrowEdge: .bottom) {
      DewMenuList(items: items, id: id, label: label, hiddenFromAgents: hiddenFromAgents) { isPresented.wrappedValue = false }
    }
  }
}

/// The rows Dew's list draws from its items, and how the keys move through them.
public enum DewMenuListRows {
  public enum Row {
    /// An item with an action; `enabled` is false when it or the submenu it's in is off.
    case action(DewMenuItem, enabled: Bool)
    /// A section's or submenu's title, over its items.
    case header(String)
    case divider

    /// It runs when picked.
    public var runs: Bool {
      guard case .action(_, let enabled) = self else { return false }
      return enabled
    }
  }

  /// `items` as rows: a section's and a submenu's items follow its title, inline (a list this small doesn't open a
  /// second one); a submenu that's off turns its items off.
  public static func rows(_ items: [DewMenuItem], enabled: Bool = true) -> [Row] {
    items.flatMap { item -> [Row] in
      switch item.kind {
      case .action: [.action(item, enabled: enabled && item.enabled)]
      case .divider: [.divider]
      case .section(let children): (item.title.isEmpty ? [] : [.header(item.title)]) + rows(children, enabled: enabled)
      case .submenu(let children): [.header(item.title)] + rows(children, enabled: enabled && item.enabled)
      }
    }
  }

  /// The rows that run, by index.
  public static func runnable(_ rows: [Row]) -> [Int] { rows.indices.filter { rows[$0].runs } }

  /// ↑ (`step` -1) or ↓ (1): the next row that runs from `selected`, staying at the ends; from none, the first (↓) or
  /// the last (↑). Nil when no row runs.
  public static func move(_ selected: Int?, by step: Int, in rows: [Row]) -> Int? {
    let runnable = runnable(rows)
    guard !runnable.isEmpty else { return nil }
    guard let selected, let current = runnable.firstIndex(of: selected) else {
      return step > 0 ? runnable.first : runnable.last
    }
    return runnable[min(max(0, current + step), runnable.count - 1)]
  }

  /// The row Return or Space runs: the picked one, when it runs; nothing when none is picked.
  public static func pick(_ selected: Int?, in rows: [Row]) -> Int? {
    guard let selected, rows.indices.contains(selected), rows[selected].runs else { return nil }
    return selected
  }
}

public struct DewMenuList: View {
  /// The identifier of a list's window that `dew ui state` leaves out (`hiddenFromAgents`).
  public static let hiddenWindow = NSUserInterfaceItemIdentifier("dew.menuList.hidden")
  /// The create menu's.
  public static let rowHeight: CGFloat = 32
  public static let minWidth: CGFloat = 140
  public static let maxWidth: CGFloat = 280
  /// About eleven rows; more scroll.
  public static let maxHeight: CGFloat = 360
  /// The sidebar's pill corners, less the 6 pt the rows sit in from the list's edge.
  static let rowRadius: CGFloat = Metrics.tabRowCornerRadius - 2

  let rows: [DewMenuListRows.Row]
  let id: String
  let label: String
  let hiddenFromAgents: Bool
  let dismiss: () -> Void
  @Environment(Palette.self) private var palette: Palette?
  @FocusState private var focused: Bool
  @State private var selected: Int?
  /// The row the keys moved to, scrolled into view.
  @State private var keyed: Int?

  public init(items: [DewMenuItem], id: String, label: String, hiddenFromAgents: Bool = false, dismiss: @escaping () -> Void) {
    self.rows = DewMenuListRows.rows(items)
    self.id = id
    self.label = label
    self.hiddenFromAgents = hiddenFromAgents
    self.dismiss = dismiss
  }

  /// A leading column for icons and checks, when any row has one: titles line up.
  private var hasLeading: Bool {
    rows.contains { row in
      guard case .action(let item, _) = row else { return false }
      return item.checked || item.image != nil || item.systemImage != nil
    }
  }

  public var body: some View {
    ScrollViewReader { proxy in
      DewMenuListFrame {
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 2) {
            ForEach(rows.indices, id: \.self) { index in rowView(index).id(index) }
          }
          .padding(6)
        }
        .scrollBounceBehavior(.basedOnSize)
      }
      .onChange(of: keyed) { _, row in if let row { proxy.scrollTo(row) } }
    }
    // Solid, not the frame's glass fill (`popoverFill`): its rows lie over a card's words and buttons.
    .background((palette?.background ?? .staticBackground).padding(-60))
    .dewPopoverFilled()
    .background(DewMenuListWindowMark(hidden: hiddenFromAgents).allowsHitTesting(false))
    // The keyboard: the popover's window takes it as it shows (on the next turn, as the create menu's does).
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .onAppear { Task { @MainActor in focused = true } }
    .onKeyPress(.downArrow) { move(1); return .handled }
    .onKeyPress(.upArrow) { move(-1); return .handled }
    .onKeyPress(.return) { runSelected(); return .handled }
    .onKeyPress(.space) { runSelected(); return .handled }
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(label)
    .accessibilityIdentifier(id)
    .e2eFrame(id)
  }

  @ViewBuilder
  private func rowView(_ index: Int) -> some View {
    switch rows[index] {
    case .action(let item, let enabled): actionRow(item, enabled: enabled, index: index)
    case .header(let title):
      Text(title)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 8)
        .padding(.top, index == 0 ? 2 : 6)
        .padding(.bottom, 2)
        .accessibilityAddTraits(.isHeader)
        .e2eFrame("\(id).\(index)")
    case .divider:
      Divider().opacity(0.6).padding(.horizontal, 8).padding(.vertical, 4)
    }
  }

  private func actionRow(_ item: DewMenuItem, enabled: Bool, index: Int) -> some View {
    Button { run(index) } label: {
      HStack(spacing: 8) {
        if hasLeading {
          Group {
            if item.checked {
              Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold))
            } else if let image = item.image {
              Image(nsImage: image).resizable().scaledToFit().frame(width: 16, height: 16)
            } else if let symbol = item.systemImage {
              Image(systemName: symbol).font(.system(size: 13))
            }
          }
          .frame(width: 16)
        }
        Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 0)
      }
      .foregroundStyle(item.role == .destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(HierarchicalShapeStyle.primary))
      .padding(.horizontal, 8)
      .frame(height: Self.rowHeight)
      .contentShape(Rectangle())
      .opacity(enabled ? 1 : 0.4)
    }
    .buttonStyle(DewMenuRowStyle(selected: enabled && selected == index))
    .disabled(!enabled)
    .dewPointerStyle(enabled ? .link : nil)
    // Pointer action: none — highlights the row
    .onHover { inside in
      if inside, enabled { selected = index } else if selected == index { selected = nil }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(item.title)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { run(index) }
    .accessibilityIdentifier("\(id).\(index)")
    .e2eFrame("\(id).\(index)")
  }

  /// Closes the list and runs the row (its action decides whether whoever pressed it may).
  private func run(_ index: Int) {
    guard let index = DewMenuListRows.pick(index, in: rows), case .action(let item, _) = rows[index],
          case .action(let action) = item.kind else { return }
    dismiss()
    action()
  }

  private func move(_ step: Int) {
    selected = DewMenuListRows.move(selected, by: step, in: rows)
    keyed = selected
  }

  private func runSelected() {
    guard let row = DewMenuListRows.pick(selected, in: rows) else { return }
    run(row)
  }
}

/// The list's size: as wide as its widest row, from `minWidth` to `maxWidth` (a longer title is cut short), and as tall
/// as its rows up to `maxHeight` (its scroll view scrolls the rest). A popover takes its content's own size, so the caps
/// can't be a plain frame: a title would be measured at its full length.
private struct DewMenuListFrame: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let content = subviews.first else { return .zero }
    let width = min(max(content.sizeThatFits(.unspecified).width, DewMenuList.minWidth), DewMenuList.maxWidth)
    let height = content.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
    return CGSize(width: width, height: min(height, DewMenuList.maxHeight))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}

/// A row's fill: the sidebar's quiet hover while picked (pointer or keys), a step darker while pressed.
private struct DewMenuRowStyle: ButtonStyle {
  let selected: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(RoundedRectangle(cornerRadius: DewMenuList.rowRadius, style: .continuous)
        .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : selected ? 0.08 : 0)))
      .animationWrapper(.easeOut(duration: 0.1), value: selected)
  }
}

/// Marks the list's window for `dew ui state` (`DewMenuList.hiddenWindow`) when it's hidden from agents.
private struct DewMenuListWindowMark: NSViewRepresentable {
  let hidden: Bool

  func makeNSView(context: Context) -> MarkView {
    let view = MarkView()
    view.hides = hidden
    return view
  }

  func updateNSView(_ view: MarkView, context: Context) {
    view.hides = hidden
    view.mark()
  }

  final class MarkView: NSView {
    var hides = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      mark()
    }

    func mark() {
      guard hides, let window else { return }
      window.identifier = DewMenuList.hiddenWindow
    }
  }
}
