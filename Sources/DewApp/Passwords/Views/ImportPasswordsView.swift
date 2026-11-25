import AppKit
import DewCore
import SwiftUI
import UniformTypeIdentifiers

/// `.importView(.passwords)`: "Import your passwords into Dew!" with numbered export steps
/// for Chrome (its own icon, as in the import grid) / Safari & the Passwords app (the Apple logo) / other, "Select file"
/// → open panel → "Importing N passwords to Dew" → "Passwords imported" + offer to delete the CSV.
struct ImportPasswordsView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: PasswordsSystem

  enum Source: String, CaseIterable { case chrome, safari, other }

  /// DevTools only (`--ui-scenario=importpasswords…`): the tab the dialog opens on.
  @MainActor static var scenarioSource: Source?

  @State private var source: Source = Self.scenarioSource ?? .safari
  @State private var hovered: Source?
  @State private var errorMessage: String?

  /// One numbered step: words and the things to click (tags), in reading order. Two tags in a row are a menu path,
  /// joined by "›"; words that start with punctuation (", then") hug the tag before them.
  struct Step: Equatable {
    enum Piece: Equatable {
      case words(String)
      case tag(String)
    }

    var pieces: [Piece]

    init(_ pieces: Piece...) { self.pieces = pieces }
  }

  /// The export steps for Chrome and the Passwords app; nil for "other", which gets `otherText` instead. Chrome's follow
  /// its help page (support.google.com/chrome/answer/13068232); the Passwords app's are the same on macOS 15 and later.
  static func steps(_ source: Source) -> [Step]? {
    let comeBack = Step(.words("Come back here and select the file"))
    switch source {
    case .chrome:
      return [Step(.words("In Chrome's ⋮ menu, choose"), .tag("Passwords and autofill"), .tag("Google Password Manager")),
              Step(.words("Click"), .tag("Settings"), .words(", then"), .tag("Download file"), .words("under Export passwords")),
              comeBack]
    case .safari:
      return [Step(.words("Open the **Passwords** app")),
              Step(.words("In the menu bar, choose"), .tag("File"), .tag("Export All Passwords to File")),
              comeBack]
    case .other:
      return nil
    }
  }

  static let otherText = "Select any .csv file of passwords. For Brave, Arc, Edge, Vivaldi or Opera, follow the Chrome steps."

  var body: some View {
    ModalDialogView(
      title: "Import your passwords into Dew!",
      icon: .symbol("key.fill"),
      buttons: [ModalButton(title: errorMessage ?? "Select file", style: .mainAction) { chooseFile() }]
    ) {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 3) {
          Text("Instructions for:").foregroundColor(.secondary).padding(.trailing, 2)
          sourceButton(.chrome, icon: chromeIcon)
          sourceButton(.safari, icon: .symbol("apple.logo"))
          sourceButton(.other, icon: .symbol("ellipsis"))
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 8)
        .animationWrapper(.easeInOut(duration: 0.1), value: hovered)
        .animationWrapper(.easeInOut(duration: 0.1), value: source)

        if let steps = Self.steps(source) {
          VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in stepRow(index + 1, step) }
          }
        } else {
          Text(Self.otherText).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  /// A number in an accent circle (the Select file button's colours), then the step's words and tags, wrapping at the
  /// dialog's width (`units`). The words and the tags share a height, so their text sits on one baseline.
  private func stepRow(_ number: Int, _ step: Step) -> some View {
    HStack(alignment: .top, spacing: 8) {
      Text("\(number)")
        .font(.system(size: 11, weight: .bold))
        .foregroundColor(theme.background)
        .frame(width: 18, height: 18)
        .background(Circle().fill(theme.accent))
        .frame(height: Self.stepLineHeight)
      StepWordsFlow(spacing: 4) {
        ForEach(Array(Self.units(step).enumerated()), id: \.offset) { _, unit in
          HStack(spacing: 0) {
            ForEach(Array(unit.enumerated()), id: \.offset) { index, bit in
              stepBit(bit).padding(.leading, index == 0 ? 0 : bit.hugs ? 1 : 4)
            }
          }
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Self.spoken(number, step))
  }

  /// A piece of a step as laid out: a "›" after a tag that another tag follows.
  enum StepBit: Equatable {
    case piece(Step.Piece)
    case chevron

    /// Punctuation that sits right after the tag before it.
    var hugs: Bool {
      if case .piece(.words(let text)) = self, let first = text.first { return first.isPunctuation }
      return false
    }
  }

  /// The step's pieces in the units the flow wraps: each piece starts one, except that a "›" and words starting with
  /// punctuation stay on the line of the tag before them (a line never starts with either).
  static func units(_ step: Step) -> [[StepBit]] {
    var units: [[StepBit]] = []
    for (index, piece) in step.pieces.enumerated() {
      let bit = StepBit.piece(piece)
      if bit.hugs, !units.isEmpty { units[units.count - 1].append(bit) } else { units.append([bit]) }
      if case .tag = piece, index + 1 < step.pieces.count, case .tag = step.pieces[index + 1] {
        units[units.count - 1].append(.chevron)
      }
    }
    return units
  }

  @ViewBuilder private func stepBit(_ bit: StepBit) -> some View {
    switch bit {
    case .piece(.words(let text)):
      Text(LocalizedStringKey(text))
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: Self.stepLineHeight)
    case .piece(.tag(let text)):
      Text(text)
        .fontWeight(.medium)
        .padding(.horizontal, 5)
        .frame(height: Self.stepLineHeight)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
    case .chevron:
      Text("›").foregroundColor(.secondary)
    }
  }

  /// A step's line height: a menu tag's (text and 2 pt above and below).
  static let stepLineHeight: CGFloat = 20

  /// What VoiceOver reads for a step: "Step 2: In the menu bar, choose File, then Export All Passwords to File", or
  /// "Step 2: Click Settings, then Download file under Export passwords".
  static func spoken(_ number: Int, _ step: Step) -> String {
    var line = "Step \(number):"
    var previousWasTag = false
    for piece in step.pieces {
      switch piece {
      case .words(let text):
        let plain = (try? AttributedString(markdown: text)).map { String($0.characters) } ?? text
        line += (plain.first?.isPunctuation == true ? "" : " ") + plain
        previousWasTag = false
      case .tag(let text):
        line += (previousWasTag ? ", then " : " ") + text
        previousWasTag = true
      }
    }
    return line
  }

  /// Chrome's own icon, as the import grid shows it (`ImportSystem.icon(for:)`: the installed app's, else Dew's copy, else
  /// the stand-in symbol).
  private var chromeIcon: IconSpec {
    system.commands.importer?.icon(for: .chrome) ?? .symbol(ImportBrowser.chrome.iconFallback)
  }

  /// An app icon's artwork fills only about 80% of its canvas (the macOS icon grid's margin), so at the symbols' 23 pt
  /// box Chrome's logo looked ~3 pt smaller than the Apple logo and "…": 27 pt brings it to their optical size.
  static let chromeIconSize: CGFloat = 27

  private func sourceButton(_ value: Source, icon: IconSpec) -> some View {
    IconGlyph(icon: icon, font: .system(size: 20), size: value == .chrome ? Self.chromeIconSize : 23)
      .frame(width: 35, height: 35)
      .background(source == value ? theme.accent.opacity(0.3) : hovered == value ? theme.accent.opacity(0.1) : .clear)
      .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
      .contentShape(Rectangle())
      .onTapGesture { source = value }
      .cmdHover { hovered = $0 ? value : nil }
      .dewToolTip(value == .safari ? "Safari & Passwords app" : value.rawValue.capitalized)
      // Only an icon: VoiceOver reads the source's name.
      .accessibilityLabel(value == .safari ? "Safari & Passwords app" : value.rawValue.capitalized)
  }

  private func flash(_ text: String) {
    errorMessage = text
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(2))
      errorMessage = nil
    }
  }

  private func chooseFile() {
    let panel = NSOpenPanel()
    panel.title = "Choose your passwords .csv file"
    panel.message = "Please choose exported passwords file"
    panel.prompt = "Select file"
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.commaSeparatedText]
    panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    panel.isFloatingPanel = true
    panel.begin { response in
      MainActor.assumeIsolated {
        guard response == .OK, let url = panel.url else { return }
        load(url)
      }
    }
  }

  static func passwordCount(_ count: Int) -> String { "\(count) password\(count == 1 ? "" : "s")" }
  /// " and 3 one-time codes", or nothing.
  static func codeCount(_ count: Int) -> String { count == 0 ? "" : " and \(count) one-time code\(count == 1 ? "" : "s")" }

  private func load(_ url: URL) {
    guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
      flash("Could not read file. Try again?")
      return
    }
    let parsed: PasswordCSV.Parsed
    do {
      parsed = try PasswordCSV.credentials(fromCSV: text)
    } catch {
      flash("File is invalid. Try again?")
      return
    }
    let rows = parsed.rows
    guard !rows.isEmpty else {
      flash("No passwords found in this file")
      return
    }
    let env = system.env
    env.modals.present(.sensitiveOperation(SensitiveOperation(
      title: nil, message: "Importing \(Self.passwordCount(rows.count)) to Dew", icon: nil,
      buttons: [ModalButton(title: "Continue?", style: .mainAction) { [system] in
        system.context.showToast(ToastRequest(title: "Importing credentials…", icon: "seal.fill", importance: .critical))
        Task { @MainActor in
          let result = await system.importLogins(rows)
          guard result.failed == 0 else {
            // Some didn't save: the file may be the only copy of those, so it stays.
            env.modals.present(.sensitiveOperation(SensitiveOperation(
              title: result.saved == 0 ? "Couldn't import passwords" : "Imported \(result.saved) of \(Self.passwordCount(rows.count))",
              message: result.firstFailure ?? "Keychain error",
              icon: .symbol("exclamationmark.triangle.fill"),
              buttons: [ModalButton(title: "OK", style: .mainAction) {}])))
            return
          }
          // One-time codes the file had and Dew didn't keep (not a time-based code, or the Keychain refused): the file
          // still has them, so it isn't offered for the Trash.
          let codesMissed = parsed.codesSkipped + rows.filter { $0.oneTimeCode != nil }.count - result.codes
          guard codesMissed == 0 else {
            env.modals.present(.sensitiveOperation(SensitiveOperation(
              title: "Passwords imported",
              message: "Imported \(Self.passwordCount(result.saved))\(Self.codeCount(result.codes)). " +
                "\(codesMissed) one-time code\(codesMissed == 1 ? "" : "s") couldn't be imported: keep the file to add \(codesMissed == 1 ? "it" : "them") by hand.",
              icon: .symbol("key.icloud"),
              buttons: [ModalButton(title: "OK", style: .mainAction) {}])))
            return
          }
          env.modals.present(.sensitiveOperation(SensitiveOperation(
            title: "Passwords imported",
            message: "Imported \(Self.passwordCount(result.saved))\(Self.codeCount(result.codes)).\n\nWould you like to remove this file [\(url.lastPathComponent)]?",
            icon: .symbol("key.icloud"),
            buttons: [
              ModalButton(title: "Yes, please!", style: .mainAction) { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) },
              ModalButton(title: "Keep it for now", style: .cancelAction) {},
            ])))
        }
      }])))
  }
}

/// A step's words and tags in lines, wrapping at the dialog's width.
private struct StepWordsFlow: Layout {
  var spacing: CGFloat = 6

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
    let width = rows.map { $0.width }.max() ?? 0
    let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
    return CGSize(width: min(width, proposal.width ?? width), height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var y = bounds.minY
    for row in arrange(width: bounds.width, subviews: subviews) {
      var x = bounds.minX
      for index in row.items {
        let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
        x += min(size.width, bounds.width) + spacing
      }
      y += row.height + spacing
    }
  }

  private func arrange(width: CGFloat, subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
    var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
    var current: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
    for index in subviews.indices {
      let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
      let w = min(size.width, width)
      if !current.items.isEmpty, current.width + spacing + w > width {
        rows.append(current)
        current = ([], 0, 0)
      }
      current.width += (current.items.isEmpty ? 0 : spacing) + w
      current.height = max(current.height, size.height)
      current.items.append(index)
    }
    if !current.items.isEmpty { rows.append(current) }
    return rows
  }
}
