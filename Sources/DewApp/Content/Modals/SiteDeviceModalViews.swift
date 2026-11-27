import DewCore
import SwiftUI

/// A site's device chooser (WebUSB, WebHID, Web Serial, Web Bluetooth): Chromium's chooser, which it would show in a
/// bubble of its own (Chromium patch 0018). The list follows the engine's as devices come and go.
struct DeviceChooserModalView: View {
  let request: any DeviceChooserRequest
  let onDismiss: () -> Void

  @State private var state: DeviceChooserState
  @State private var selected: Set<Int> = []

  init(request: any DeviceChooserRequest, onDismiss: @escaping () -> Void) {
    self.request = request
    self.onDismiss = onDismiss
    _state = State(initialValue: request.state)
  }

  private var canConnect: Bool { state.isPrompt || !selected.isEmpty }

  private func connect() {
    guard canConnect else { return }
    request.select(state.isPrompt ? [] : selected.sorted())
    onDismiss()
  }

  private func cancel() {
    request.cancel()
    onDismiss()
  }

  /// Connect only once there is a device to pick (a prompt's Allow always).
  private var buttons: [ContentModalButton] {
    let cancelButton = ContentModalButton(title: state.cancelLabel, role: .cancelAction) { cancel() }
    guard state.isPrompt || !state.options.isEmpty else { return [cancelButton] }
    return [ContentModalButton(title: state.okLabel, role: .mainAction, shortcutEnabled: canConnect) { connect() }, cancelButton]
  }

  /// Chromium's title names the site by its origin ("http://127.0.0.1:8080 wants to connect"): without the scheme.
  private var title: String { Self.title(state) }

  static func title(_ state: DeviceChooserState) -> String {
    for scheme in ["https://", "http://"] where state.title.hasPrefix(scheme) { return String(state.title.dropFirst(scheme.count)) }
    return state.title
  }

  private var note: String? { Self.note(state) }

  static func note(_ state: DeviceChooserState) -> String? {
    if state.notAllowed { return "Bluetooth is off for Dew in System Settings › Privacy & Security › Bluetooth." }
    if state.adapterOff { return "Bluetooth is off on this Mac." }
    return nil
  }

  /// What the chooser says when it has no list to show (Bluetooth off, nothing found yet): the card's own text, centred
  /// under the title as every Dew prompt's one-line message is (`ContentModalCard`'s `text`).
  private var message: String? { Self.message(state) }

  static func message(_ state: DeviceChooserState) -> String? {
    if let note = note(state) { return note }
    guard state.options.isEmpty else { return nil }
    return state.isScanning ? state.scanningLabel : state.noOptionsText
  }

  /// A choice stays on its device when the list changes around it, or the device's signal or pairing does (Chromium
  /// names repeated devices apart).
  static func keep(_ selected: Set<Int>, from previous: [DeviceChooserState.Option], in state: DeviceChooserState) -> Set<Int> {
    Set(selected.compactMap { index in
      guard index < previous.count else { return nil }
      return state.options.firstIndex { $0.name == previous[index].name }
    })
  }

  var body: some View {
    ContentModalCard(title: title, icon: .icon("cable.connector"), text: message, buttons: buttons,
                     contentSpacing: message == nil ? 12 : nil) {
      // Nothing under a lone message (no gap below it), as in the other prompts.
      if message == nil || state.isScanning || state.canRescan {
        VStack(alignment: message == nil ? .leading : .center, spacing: 8) {
          if message != nil {
            if state.isScanning && note == nil { ProgressView().controlSize(.small) }
          } else {
            ScrollView {
              VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(state.options.enumerated()), id: \.offset) { index, option in
                  row(index, option)
                }
              }
            }
            .frame(maxHeight: 180)
            if state.isScanning {
              HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(state.scanningLabel).font(.callout).foregroundStyle(.tertiary)
              }
            }
          }
          if state.canRescan && !state.isScanning {
            Button("Look again") { request.rescan() }
              .buttonStyle(.link).dewButtonPointer()
              .accessibilityIdentifier("modal.deviceChooser.rescan")
          }
        }
        .frame(maxWidth: .infinity, alignment: message == nil ? .leading : .center)
      }
    }
    .modalKeyHandling(buttons)
    .background(ContentKeyMonitor { event in moveSelection(event) })
    .accessibilityIdentifier("modal.deviceChooser")
    .onAppear { request.onChange = { refresh() } }
  }

  private func refresh() {
    let previous = state.options
    state = request.state
    selected = Self.keep(selected, from: previous, in: state)
  }

  /// ↑ / ↓ pick the device above / below (the first or last when none is picked).
  private func moveSelection(_ event: NSEvent) -> Bool {
    guard !state.isPrompt, !state.options.isEmpty, event.keyCode == 125 || event.keyCode == 126 else { return false }
    // Plain ↑ / ↓ only, and not while a text field elsewhere in the window (the sidebar's) has the keyboard.
    guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
          !(event.window?.firstResponder is NSText) else { return false }
    let down = event.keyCode == 125
    let current = down ? selected.max() : selected.min()
    let next = current.map { min(max($0 + (down ? 1 : -1), 0), state.options.count - 1) } ?? (down ? 0 : state.options.count - 1)
    selected = [next]
    return true
  }

  private func row(_ index: Int, _ option: DeviceChooserState.Option) -> some View {
    DeviceChooserRow(index: index, option: option, state: state, selected: $selected)
  }
}

/// One device in a chooser's list: a click picks it (or adds it, where several may be picked).
struct DeviceChooserRow: View {
  let index: Int
  let option: DeviceChooserState.Option
  let state: DeviceChooserState
  @Binding var selected: Set<Int>

  var body: some View {
    let isSelected = selected.contains(index)
    return Button {
      guard !state.isPrompt else { return }
      if state.allowsMultiple {
        if isSelected { selected.remove(index) } else { selected.insert(index) }
      } else {
        selected = [index]
      }
    } label: {
      HStack(spacing: 8) {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
          .opacity(state.isPrompt ? 0 : 1)
        Text(option.name).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 4)
        if option.isConnected { Text("Connected").font(.caption).foregroundStyle(.tertiary) }
        else if option.isPaired { Text("Paired").font(.caption).foregroundStyle(.tertiary) }
      }
      .padding(.vertical, 4)
      .padding(.horizontal, 6)
      .contentShape(Rectangle())
      .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? Color.accentColor.opacity(0.12) : .clear))
    }
    .buttonStyle(.dewPlain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier("modal.deviceChooser.option.\(index)")
  }
}

/// A site's question about files on the Mac (File System Access) that Chromium would ask in a dialog of its own
/// (Chromium patch 0018).
struct FileAccessModalView: View {
  let question: any FileAccessQuestion
  let onDismiss: () -> Void

  private func respond(_ answer: FileAccessAnswer) {
    question.respond(answer)
    onDismiss()
  }

  var site: String { PromptCopy.host(question.origin) }
  var name: String { question.files.first?.name ?? "this file" }
  var isFolder: Bool { question.files.first?.isDirectory ?? question.isDirectory }
  var wantsWrite: Bool { question.files.contains { $0.access != .read } }

  var title: String {
    switch question.kind {
    case .access: return wantsWrite ? "Let \(site) edit \(isFolder ? "files" : "“\(name)”")?" : "Let \(site) view files?"
    case .restore: return "Let \(site) open its files again?"
    case .restrictedFolder: return "\(site) can't open this \(question.isDirectory ? "folder" : "file")"
    case .dangerousFile: return "Save “\(name)”?"
    }
  }

  var text: String {
    switch question.kind {
    case .access:
      if isFolder && wantsWrite { return "It can make changes to files in “\(name)” until you close its pages." }
      if isFolder { return "It can see files in “\(name)” until you close its pages." }
      return "It can save changes to “\(name)” until you close its pages."
    case .restore:
      let names = question.files.map { "“\($0.name)”" }.joined(separator: ", ")
      return "You allowed it before: \(names)."
    case .restrictedFolder: return "It has system files. Choose another \(question.isDirectory ? "folder" : "file")."
    case .dangerousFile: return "This type of file can harm your Mac. \(site) wants to save it."
    }
  }

  var buttons: [ContentModalButton] {
    switch question.kind {
    case .access:
      return [ContentModalButton(title: wantsWrite ? "Allow edits" : "Allow", role: .mainAction) { respond(.allow) },
              ContentModalButton(title: "Don't allow", role: .cancelAction) { respond(.deny) }]
    case .restore:
      return [ContentModalButton(title: "Allow on every visit", role: .mainAction) { respond(.allowEveryVisit) },
              ContentModalButton(title: "Allow this time", role: .secondaryAction) { respond(.allow) },
              ContentModalButton(title: "Don't allow", role: .cancelAction) { respond(.deny) }]
    case .restrictedFolder:
      return [ContentModalButton(title: "Choose another", role: .mainAction) { respond(.allow) },
              ContentModalButton(title: "Cancel", role: .cancelAction) { respond(.deny) }]
    case .dangerousFile:
      return [ContentModalButton(title: "Cancel", role: .mainAction) { respond(.deny) },
              ContentModalButton(title: "Save anyway", role: .mildDanger) { respond(.allow) }]
    }
  }

  var icon: String {
    switch question.kind {
    case .dangerousFile, .restrictedFolder: return "exclamationmark.triangle.fill"
    default: return isFolder ? "folder.fill" : "doc.fill"
    }
  }

  var body: some View {
    ContentModalCard(title: title, icon: .icon(icon), text: text, buttons: buttons) { EmptyView() }
      .modalKeyHandling(buttons)
      .accessibilityIdentifier("modal.fileAccess")
  }
}
