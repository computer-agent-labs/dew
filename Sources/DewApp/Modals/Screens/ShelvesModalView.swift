import AppKit
import DewCore
import SwiftUI

/// Shelves: the Archived Workspaces modal's panel and card strip, with Unsorted's card first,
/// then a card per shelf and a "New shelf" card. A card lists its loose pages, then each folder's under a divider (a
/// deeper folder named by its path). Unsorted's pages fade as they age (`ShelfAging`). Open puts a shelf's pages in this
/// workspace as a folder and leaves the shelf as it is; ⋯ renames, changes the icon or deletes (Undo puts it back), and
/// exports every shelf as a bookmarks file (`ShelfExport`).
/// A page row's pencil renames the page, and visits give it that name (`BrowserLibrary.renameShelfPage`).
struct ShelvesModalView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment
  /// What ages are read against (`ShelvesModalView.clock`; a UI scenario sets it).
  var now: Date { Self.clock() }
  @MainActor static var clock: () -> Date = { Date() }
  /// A UI scenario's hovered page row and the row being renamed, with its typed name (no pointer or keys there); or the
  /// shelf whose name is being edited in its header, or the New shelf card's name being typed, with `draft`.
  struct ScenarioRows {
    var hovered: String?; var renaming: String?; var draft = ""
    var renamingShelf: String?; var newShelf = false
  }
  @MainActor static var scenarioRows = ScenarioRows()

  static let cardWidth = ArchivedWorkspacesModalView.cardWidth
  static let cardHeight = ArchivedWorkspacesModalView.cardHeight
  static let buttonHeight = ArchivedWorkspacesModalView.buttonHeight

  var body: some View {
    let library = env.context.shelfLibrary
    let shelves = library?.shelves ?? []
    let empty = (library?.unsortedPages.isEmpty ?? true) && shelves.isEmpty
    let background = theme.background
    let now = self.now
    VStack(spacing: 5) {
      HStack(alignment: .center, spacing: 8) {
        Image(systemName: "books.vertical.fill").foregroundColor(theme.accent)
        Text("Shelves").foregroundColor(.primary)
      }
      .font(.title.weight(.bold))
      .padding(.horizontal, 35)

      Text(empty ? ShortcutSentences.shelvesEmpty(keys: saveKeys) : "Pages you kept, on shelves.")
        .foregroundColor(.secondary)
        .padding(.bottom, 10)

      ZStack {
        ScrollView(.horizontal, showsIndicators: false) {
          LazyHStack(spacing: 20) {
            ShelfCardView(env: env, shelfID: ShelfItem.unsortedID, now: now, saveKeys: saveKeys)
            ForEach(shelves) { shelf in
              ShelfCardView(env: env, shelfID: shelf.id, now: now, saveKeys: saveKeys)
            }
            NewShelfCard(env: env)
            ForEach(0..<max(0, 1 - shelves.count), id: \.self) { _ in ShelfPlaceholderCard() }
          }
          .padding(.horizontal, 45)
        }
        .mask { if LiquidGlass.isAvailable { SideFadeMask(width: 45) } else { Color.black } }

        if !LiquidGlass.isAvailable {
          LinearGradient(colors: [background, background.opacity(0)], startPoint: .leading, endPoint: .trailing)
            .frame(width: 45)
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
          LinearGradient(colors: [background.opacity(0), background], startPoint: .leading, endPoint: .trailing)
            .frame(width: 45)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .allowsHitTesting(false)
        }
      }
      .frame(height: 540)
    }
    .padding(.vertical, 35)
    .background {
      if LiquidGlass.isAvailable { PanelGlass(cornerRadius: 18, rimInset: 1) } else { background }
    }
    .panelOverlay(showOverlay: true, cornerRadius: 18)
    .accessibilityIdentifier("shelves.modal")
  }

  /// Save page's keys as shown ("⌘S"); nil when it has none, and the lines don't name a key.
  private var saveKeys: String? { env.shortcuts.saveGlyphs }

  /// Open: the shelf's pages as a folder in this workspace (`BrowserActions.openShelf`), its first page shown. Past
  /// `shelfOpenConfirmLimit` pages it asks first, and Cancel comes back here.
  @MainActor
  static func open(_ shelfID: String, env: CommandEnvironment) {
    guard let library = env.context.shelfLibrary, let shelf = library.shelfItem(shelfID) else { return }
    let count = library.shelfPageCount(shelfID)
    guard count > 0 else { return }
    let name = shelf.isUnsorted ? ShelfItem.unsortedTitle : shelf.displayTitle
    guard count <= BrowserLibrary.shelfOpenConfirmLimit else {
      env.modals.present(.modalAlert(ModalContent(
        title: "Open \(count) pages?", icon: .symbol("books.vertical.fill"),
        text: "They open here, in a folder “\(name)”. The shelf stays as it is.",
        buttons: [
          ModalButton(title: "Open \(count) pages", style: .mainAction) { openNow(shelfID, env: env) },
          ModalButton(title: "Cancel", style: .cancelAction) { env.modals.present(.shelves) },
        ]), large: false))
      return
    }
    openNow(shelfID, env: env)
  }

  @MainActor
  private static func openNow(_ shelfID: String, env: CommandEnvironment) {
    env.modals.dismiss()
    env.context.openShelf(shelfID)
  }
}

// MARK: - A shelf's card

private struct ShelfCardView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment
  let shelfID: String
  let now: Date
  let saveKeys: String?
  @State private var hoveringCard = false
  @State private var hoveringOpen = false
  @State private var hoveredRow: String?
  @State private var renaming = false
  @State private var draft = ""
  @State private var pickingIcon = false
  @FocusState private var titleFocused: Bool
  /// The page row being renamed (its pencil), and the name typed.
  @State private var renamingRow: String?
  @State private var rowDraft = ""
  /// Per row, so a field going away isn't read as the next row's focus loss.
  @FocusState private var focusedRow: String?

  private var isUnsorted: Bool { shelfID == ShelfItem.unsortedID }

  var body: some View {
    let library = env.context.shelfLibrary
    let shelf = library?.shelfItem(shelfID)
    let sections = library?.shelfSections(shelfID) ?? []
    let count = sections.reduce(0) { $0 + $1.pages.count }
    let title = isUnsorted ? ShelfItem.unsortedTitle : (shelf?.displayTitle ?? "")
    let background = theme.background
    VStack(alignment: .leading, spacing: 5) {
      HStack(alignment: .firstTextBaseline, spacing: 4) {
        Image(systemName: isUnsorted ? "clock" : "doc.on.doc").font(.caption.weight(.semibold))
        Text(caption(count: count)).font(.caption.weight(.medium))
      }
      .foregroundColor(Color.secondary.opacity(0.5))

      VStack(alignment: .leading, spacing: 10) {
        ZStack {
          VStack(alignment: .leading, spacing: 10) {
            header(title: title, shelf: shelf)
            if sections.isEmpty {
              emptyState
            } else {
              ScrollView(.vertical) {
                LazyVStack(spacing: 5) {
                  ForEach(sections) { section in
                    Section(header: section.title.map { AnyView(divider($0)) } ?? AnyView(EmptyView())) {
                      rows(section.pages, shelfTitle: title)
                    }
                  }
                }
              }
              .padding(.horizontal, 2)
            }
          }
          LinearGradient(colors: [background.opacity(0), background], startPoint: .top, endPoint: .bottom)
            .frame(height: 40)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .allowsHitTesting(false)
        }
        buttons(count: count, title: title)
      }
      .padding(20)
      .frame(width: ShelvesModalView.cardWidth, height: ShelvesModalView.cardHeight)
      .background(background)
      .smoothCornerRadius(15)
      .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Color.secondary.opacity(0.2), lineWidth: 0.5))
      .compositingGroup()
      .cmdHover { hoveringCard = $0 }
      .shadow(color: Color(white: 0.1).opacity(hoveringCard ? 0.1 : 0), radius: 3, y: 2)
    }
    .offset(y: hoveringCard ? -2 : 0)
    .animationWrapper(.spring(), value: hoveringCard)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("shelves.card.\(shelfID)")
    .savesOnClickAway(editing: renamingRow) { commitRowRename($0) }
    .savesOnClickAway(editing: renaming) { commitRename() }
    .onAppear {
      let rows = ShelvesModalView.scenarioRows
      let here = Set(sections.flatMap { $0.pages.map(\.id) })
      if let id = rows.hovered, here.contains(id) { hoveredRow = id }
      if let id = rows.renaming, here.contains(id) { rowDraft = rows.draft; renamingRow = id }
      if rows.renamingShelf == shelfID { draft = rows.draft; renaming = true }
    }
  }

  private func caption(count: Int) -> String {
    let pages = "\(count) \("page".pluralize(count: count))"
    return isUnsorted ? "\(pages) · fades after a week" : pages
  }

  @ViewBuilder private func header(title: String, shelf: ShelfItem?) -> some View {
    HStack(spacing: 2) {
      if renaming {
        TextField("Shelf name", text: $draft)
          .textFieldStyle(.plain)
          .font(.title2.weight(.medium))
          .focused($titleFocused)
          .task { titleFocused = true }
          .onSubmit { commitRename() }
          .onExitCommand { renaming = false }
          .onChange(of: titleFocused) { _, focused in if !focused { commitRename() } }
      } else {
        Text(title)
          .font(.title2)
          .foregroundColor(Color.primary.opacity(0.8))
          .fontWeight(.medium)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
      Button { if !isUnsorted { pickingIcon = true } } label: {
        IconGlyph(icon: shelf?.iconSpec ?? .symbol(ShelfItem.unsortedIcon), font: .system(size: 15, weight: .medium), size: 18)
          .frame(width: 28, height: 28)
          .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentComplement.opacity(0.15)))
      }
      .buttonStyle(.dewPlain)
      .disabled(isUnsorted)
      .accessibilityLabel(isUnsorted ? "Unsorted" : "Change icon")
      .dewPopover(isPresented: $pickingIcon, arrowEdge: .bottom) {
        FolderIconPicker(selected: shelf?.icon) { icon in
          env.context.shelfLibrary?.setShelfIcon(shelfID, to: icon ?? ShelfItem.defaultShelfIcon)
          pickingIcon = false
        }
      }
    }
    .padding(.bottom, 5)
  }

  private func commitRename() {
    guard renaming else { return }
    renaming = false
    env.context.shelfLibrary?.renameShelfItem(shelfID, to: draft)
  }

  private var emptyState: some View {
    VStack(spacing: 6) {
      Image(systemName: isUnsorted ? "tray" : "books.vertical").font(.system(size: 22)).foregroundColor(.secondary.opacity(0.5))
      Text(isUnsorted ? ShortcutSentences.shelvesEmpty(keys: saveKeys) : ShortcutSentences.shelfEmpty(keys: saveKeys))
        .font(.callout)
        .foregroundColor(.secondary)
        .multilineTextAlignment(.center)
    }
    .padding(.horizontal, 10)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func divider(_ title: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(title).lineLimit(1).truncationMode(.head)
      Spacer()
    }
    .font(.system(size: 14).weight(.medium))
    .foregroundColor(theme.accent)
    .padding(.top, 2)
  }

  private func rows(_ pages: [ShelfItem], shelfTitle: String) -> some View {
    ForEach(pages) { page in
      let hovered = hoveredRow == page.id
      HStack(spacing: 10) {
        IconGlyph(icon: page.rowIcon, font: .system(size: 13), size: 15, imageCornerRadius: 3.2)
        if renamingRow == page.id {
          // Empty gives the page its own title back (`BrowserLibrary.renameShelfPage`).
          TextField("The page's own title", text: $rowDraft)
            .textFieldStyle(.plain)
            .focused($focusedRow, equals: page.id)
            .task { focusedRow = page.id }
            .onSubmit { commitRowRename(page.id) }
            .onExitCommand { if renamingRow == page.id { renamingRow = nil } }
            .onChange(of: focusedRow) { old, new in if old == page.id, new != page.id { commitRowRename(page.id) } }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("shelves.rowName.\(page.id)")
        } else {
          Text(page.displayTitle)
            .foregroundColor(Color.secondary.opacity(0.8))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if hovered && renamingRow != page.id {
          Button {
            // Another row's edit is kept first (its focus loss came after this and read this row).
            if let editing = renamingRow { commitRowRename(editing) }
            rowDraft = page.title
            renamingRow = page.id
          } label: {
            Image(systemName: "pencil").font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
              .frame(width: 22, height: 22)
              .contentShape(Rectangle())
          }
          .buttonStyle(.dewPlain)
          .accessibilityLabel("Rename \(page.displayTitle)")
          Button {
            if isUnsorted {
              env.context.removeFromShelves([page.id], toastTitle: "Cleared from Unsorted", subtitle: page.displayTitle)
            } else {
              env.context.removeFromShelves([page.id], toastTitle: "Removed from \(shelfTitle)", subtitle: page.displayTitle)
            }
          } label: {
            Image(systemName: isUnsorted ? "checkmark" : "xmark").font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
              .frame(width: 22, height: 22)
              .contentShape(Rectangle())
          }
          .buttonStyle(.dewPlain)
          .accessibilityLabel(isUnsorted ? "Clear \(page.displayTitle)" : "Remove \(page.displayTitle)")
        }
      }
      .opacity(isUnsorted ? ShelfAging(addedAt: page.addedAt, now: now).opacity : 1)
      .frame(height: 36)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .onTapGesture { if renamingRow != page.id { openPage(page) } }
      .cmdHover { hovering in
        if hovering { hoveredRow = page.id } else if hoveredRow == page.id { hoveredRow = nil }
      }
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isButton)
      .accessibilityIdentifier("shelves.row.\(page.id)")
    }
  }

  /// The pencil's name for row `id`, for every copy of the page; unchanged, nothing (a plain row isn't marked by just
  /// looking). Only while `id` is the row being edited: a field's late focus loss doesn't end another row's edit.
  private func commitRowRename(_ id: String) {
    guard renamingRow == id else { return }
    renamingRow = nil
    guard let page = env.context.shelfLibrary?.shelfItem(id),
          rowDraft.trimmingCharacters(in: .whitespacesAndNewlines) != page.title else { return }
    env.context.renameShelfPage(id, to: rowDraft)
  }

  private func openPage(_ page: ShelfItem) {
    guard let url = page.url else { return }
    env.modals.dismiss()
    env.context.createTab(url: url, options: TabOpenOptions(switchToTab: true))
  }

  private func buttons(count: Int, title: String) -> some View {
    let background = theme.background
    return HStack(spacing: 8) {
      Button { ShelvesModalView.open(shelfID, env: env) } label: {
        HStack(spacing: 5) {
          Image(systemName: hoveringOpen ? "folder.fill.badge.plus" : "folder.badge.plus")
          Text(hoveringCard ? "Open" : "")
            .font(.system(.body, design: .rounded))
            .opacity(hoveringCard ? 1 : 0)
        }
        .font(.system(size: 16, weight: .semibold, design: .rounded))
        .animationWrapper(.easeInOut(duration: 0.5).delay(hoveringCard ? 1 : 0), value: hoveringCard)
      }
      .buttonStyle(.standard(color: theme.accent.saturate(by: -30), hoveredColor: theme.accent, radius: 10, foregroundColor: background,
                             fillContainer: true))
      .disabled(count == 0)
      .opacity(count == 0 ? 0.5 : 1)
      .cmdHover { hoveringOpen = $0 }
      .accessibilityLabel("Open \(title)")
      .accessibilityIdentifier("shelves.open.\(shelfID)")

      Menu {
        if isUnsorted {
          let faded = (env.context.shelfLibrary?.unsortedPages ?? []).filter { ShelfAging(addedAt: $0.addedAt, now: now) == .faded }
          Button("Clear faded (\(faded.count))") {
            env.context.removeFromShelves(faded.map(\.id), toastTitle: "Cleared \(faded.count) faded \("page".pluralize(count: faded.count))",
                                          subtitle: nil)
          }
          .disabled(faded.isEmpty)
          Button("Clear all") {
            let ids = env.context.shelfLibrary?.unsortedPages.map(\.id) ?? []
            env.context.removeFromShelves(ids, toastTitle: "Cleared Unsorted", subtitle: nil)
          }
          .disabled(count == 0)
        } else {
          Button("Rename") {
            draft = title
            renaming = true
          }
          Button("Change icon") { pickingIcon = true }
          Divider()
          Button("Delete shelf") {
            env.context.removeFromShelves([shelfID], toastTitle: "Deleted shelf", subtitle: title)
          }
        }
        Divider()
        // Every shelf, not just this one: the file other browsers import (`ShelfExport`).
        Button("Export all bookmarks…") { env.run(.exportShelves) }
      } label: {
        Image(systemName: "ellipsis")
          .font(.system(size: 16, weight: .semibold, design: .rounded))
          .foregroundColor(background)
          .frame(width: 44, height: ShelvesModalView.buttonHeight)
          .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.secondary.opacity(0.3)))
      }
      .menuStyle(.button)
      // `.plain`: a button-style Menu takes only a ButtonStyle (`.dewPlain` drew its bezel), so the hand is its own.
      .buttonStyle(.plain)
      .dewPointerStyle(.link)
      .menuIndicator(.hidden)
      .fixedSize()
      .accessibilityLabel("More for \(title)")
    }
    .frame(height: ShelvesModalView.buttonHeight)
  }
}

// MARK: - New shelf

private struct NewShelfCard: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment
  @State private var naming = false
  @State private var name = ""
  @State private var hovering = false
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(" ").font(.caption.weight(.medium))
      VStack(spacing: 12) {
        Image(systemName: "plus").font(.system(size: 26, weight: .medium)).foregroundColor(theme.accent.opacity(hovering || naming ? 1 : 0.6))
        if naming {
          TextField("Shelf name", text: $name)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(.title3.weight(.medium))
            .focused($focused)
            .task { focused = true }
            .onSubmit { create() }
            .onExitCommand { naming = false; name = "" }
            .frame(width: 200)
        } else {
          Text("New shelf").font(.title3.weight(.medium)).foregroundColor(.secondary)
        }
      }
      .frame(width: ShelvesModalView.cardWidth, height: ShelvesModalView.cardHeight)
      .background(theme.background.opacity(hovering || naming ? 1 : 0.6))
      .smoothCornerRadius(15)
      .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
        .strokeBorder(Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
      .contentShape(Rectangle())
      .onTapGesture {
        naming = true
      }
      .cmdHover { hovering = $0 }
      .accessibilityElement(children: .contain)
      .accessibilityAddTraits(.isButton)
      .accessibilityIdentifier("shelves.newShelf")
    }
    .savesOnClickAway(editing: naming) { create() }
    .onAppear {
      if ShelvesModalView.scenarioRows.newShelf { name = ShelvesModalView.scenarioRows.draft; naming = true }
    }
  }

  /// A name makes the shelf; empty, the field just closes.
  private func create() {
    guard naming else { return }
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    naming = false
    name = ""
    guard !trimmed.isEmpty else { return }
    env.context.shelfLibrary?.addShelf(title: trimmed)
  }
}

// MARK: - Clicking away

extension View {
  /// While `editing` is set (a name field open for it), a click anywhere but a text field saves that edit, as Return
  /// does: clicking empty space takes no focus, so focus loss alone never saw it. The edit is the one open at the click,
  /// saved a beat later so a button's own action goes first (another row's pencil, which saves it itself). Clicks in a
  /// text field are left to focus. The monitor is there only while editing, and goes with the view.
  fileprivate func savesOnClickAway<ID: Equatable>(editing: ID?, save: @escaping (ID) -> Void) -> some View {
    modifier(ClickAwaySave(editing: editing, save: save))
  }

  fileprivate func savesOnClickAway(editing: Bool, save: @escaping () -> Void) -> some View {
    savesOnClickAway(editing: editing ? true : nil) { _ in save() }
  }
}

private struct ClickAwaySave<ID: Equatable>: ViewModifier {
  let editing: ID?
  let save: (ID) -> Void
  @State private var monitor: Any?

  func body(content: Content) -> some View {
    content
      .onChange(of: editing) { _, id in watch(id) }
      .onAppear { watch(editing) }
      .onDisappear { watch(nil) }
  }

  private func watch(_ id: ID?) {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    guard let id else { return }
    let save = self.save
    // Pointer action: none — a click outside keeps the name being typed
    monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
      // From the frame view, which holds the modal layers beside the content view.
      let root = event.window?.contentView?.superview ?? event.window?.contentView
      let hit = root?.hitTest(event.locationInWindow)
      if !(hit is NSTextView || hit is NSTextField) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { save(id) }
      }
      return event
    }
  }
}

/// A faint card that keeps the strip from looking empty with no shelves yet (as Archived's placeholders).
private struct ShelfPlaceholderCard: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }

  var body: some View {
    let bar = Color.secondary.opacity(0.1)
    VStack(alignment: .leading, spacing: 5) {
      Text(" ").font(.caption.weight(.medium))
      VStack(alignment: .leading, spacing: 13) {
        HStack(spacing: 15) {
          RoundedRectangle(cornerRadius: 2, style: .continuous).fill(bar).frame(width: 70, height: 12)
          Spacer()
          RoundedRectangle(cornerRadius: 10, style: .continuous).fill(bar).frame(width: 28, height: 28)
        }
        .padding(.vertical, 6)
        ForEach(0...5, id: \.self) { _ in
          HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 3.2, style: .continuous).fill(bar).frame(width: 15, height: 15)
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(bar).frame(width: 50, height: 8)
          }
          .frame(height: 36)
        }
        Spacer()
      }
      .padding(20)
      .frame(width: ShelvesModalView.cardWidth, height: ShelvesModalView.cardHeight)
      .opacity(0.7)
      .background(theme.background)
      .brightness(-0.02)
      .smoothCornerRadius(15)
      .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Color.secondary.opacity(0.2), lineWidth: 0.5))
    }
    .accessibilityHidden(true)
  }
}
