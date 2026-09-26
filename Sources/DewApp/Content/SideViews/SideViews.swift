import AppKit
import DewCore
import SwiftUI

/// Right-panel home: "+ New Side Page" plus quick actions, simplified to the actions
/// the right panel actually offers.
struct SplitScreenHomeView: View {
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    VStack(spacing: 10) {
      Button { app.actions.newPage(inSide: true) } label: {
        VStack(spacing: 10) {
          (Text(Image(systemName: "plus")) + Text(" New Side Page"))
            .foregroundStyle(.primary)
            .font(.title.weight(.semibold))
            .lineLimit(1)

          HStack(spacing: 5) {
            ContentKeyCapView(keyboardShortcut: "shift", style: .secondary)
            ContentKeyCapView(keyboardShortcut: "space", style: .secondary)
          }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
      }
      .buttonStyle(StandardButtonStyle(color: palette.background, scaleAmount: 0.97, scaleStyle: .content))
      .accessibilityIdentifier("sideView.home.newSidePage")

      actionRow(icon: "puzzlepiece.extension.fill", title: "Extensions", shortcuts: ["option", "E"], id: "sideView.home.extensions") {
        show(.extensions)
      }
      actionRow(icon: "arrow.down.circle.fill", title: "Downloads", shortcuts: nil, id: "sideView.home.downloads") {
        show(.downloadManager)
      }
      actionRow(icon: "rectangle.righthalf.inset.fill.arrow.right", title: "Send page to side", shortcuts: ["shift", "arrow.right"],
               id: "sideView.home.sendToSide") {
        if let tab = app.currentWorkspace?.primaryTab { app.actions.toggleTabInSideView(tab) }
      }

      Spacer(minLength: 0)
    }
    .padding(20)
    .frame(maxWidth: .infinity, alignment: .top)
  }

  private func show(_ type: SideViewType) {
    app.rightPanel.sideViewType = type
    app.rightPanel.showing = true
  }

  private func actionRow(icon: String, title: String, shortcuts: [String]?, id: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 5) {
        ContentIconView(icon: icon)
          .font(.title2.weight(.semibold))
          .padding(.trailing, 5)

        Text(title)
          .font(.title3.weight(.medium))
          .foregroundStyle(.primary)
          .frame(maxWidth: .infinity, alignment: .leading)

        if let shortcuts {
          ContentKeyCapRow(keys: shortcuts, size: 18, style: .text)
            .opacity(0.5)
        }
      }
      .padding(10)
      .frame(height: 50)
    }
    .buttonStyle(StandardButtonStyle(color: palette.background, animateHover: false))
    .accessibilityIdentifier(id)
  }
}

/// Downloads side view: file icon, name
/// (strike-through if cancelled), relative time, Open/Show, hover-to-cancel, 3 pt progress.
struct DownloadsSideView: View {
  @Environment(AppState.self) private var app

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      header
      ScrollView {
        LazyVStack(spacing: 5) {
          ForEach(app.downloads.entries) { entry in
            DownloadRow(entry: entry)
          }
          if app.downloads.entries.isEmpty {
            Text("No downloads yet")
              .foregroundStyle(.secondary)
              .padding(.top, 30)
          }
        }
      }
    }
    .padding(15)
  }

  private var header: some View {
    HStack(alignment: .firstTextBaseline) {
      Button { app.rightPanel.sideViewType = .home } label: {
        HStack(spacing: 3) {
          Image(systemName: "chevron.left").font(.body)
          Text("Back").font(.body)
        }
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("sideView.downloads.back")

      Text("Downloads").font(.title3.bold())

      Spacer()

      if app.downloads.hasDownloads {
        Button("Clear all") { app.downloads.clearInactive() }
          .buttonStyle(.plain)
          .font(.callout)
          .foregroundStyle(Color.secondary.opacity(0.6))
          .accessibilityIdentifier("sideView.downloads.clearAll")
      }
    }
  }
}

private struct DownloadRow: View {
  let entry: DownloadEntry
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var hovering = false

  private var isPDF: Bool { entry.destination?.pathExtension.lowercased() == "pdf" }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        if let path = entry.destination?.path {
          Image(nsImage: NSWorkspace.shared.icon(forFile: path))
            .resizable()
            .frame(width: 40, height: 40)
        } else {
          Image(systemName: "arrow.down.circle")
            .resizable()
            .frame(width: 40, height: 40)
            .foregroundStyle(.secondary)
        }

        VStack(alignment: .leading, spacing: 0) {
          Text(entry.filename)
            .fontWeight(.medium)
            .strikethrough(entry.state == .cancelled)
            .lineLimit(2)
          Text(RelativeTimeCopy.string(for: entry.startedAt))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }

        Spacer(minLength: 0)

        if entry.state == .completed {
          Button(isPDF ? "Open" : "Show", action: openOrShow)
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(hovering ? palette.accent : Color.secondary)
        } else if entry.isActive {
          Button { entry.item?.cancel() } label: {
            Image(systemName: "multiply.circle.fill")
          }
          .buttonStyle(.plain)
          .foregroundStyle(.secondary)
          .opacity(hovering ? 1 : 0)
        }
      }

      if entry.state == .inProgress {
        GeometryReader { proxy in
          ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5).fill(palette.background)
            RoundedRectangle(cornerRadius: 1.5).fill(palette.accent)
              .frame(width: proxy.size.width * max(0, min(1, entry.progress)))
          }
        }
        .frame(height: 3)
      }
    }
    .padding(10)
    .background(palette.background.highlighted(.low))
    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    .onHover { hovering = $0 }
    .onTapGesture(perform: openOrShow)
    .accessibilityIdentifier("sideView.downloads.row")
  }

  private func openOrShow() {
    guard let destination = entry.destination else { return }
    if isPDF, let workspace = app.currentWorkspace {
      app.actions.createTab(in: workspace, url: destination, switchToTab: true, parent: workspace.primaryTab)
    } else {
      NSWorkspace.shared.activateFileViewerSelecting([destination])
    }
  }
}

/// Installed-extensions manager, built on the flat `ExtensionsController` (no per-workspace activation,
/// just enable/pin/uninstall).
struct ExtensionsSideView: View {
  @Environment(AppState.self) private var app

  private var model: ExtensionsListModel {
    ContentAssociated.value(for: app.engine.extensions, key: ContentAssociationKeys.extensions) {
      ExtensionsListModel(controller: app.engine.extensions)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("My Extensions").font(.title3.bold())

      ScrollView {
        LazyVStack(spacing: 8) {
          ForEach(model.installed) { info in
            ExtensionRow(info: info, model: model)
          }
          if model.installed.isEmpty {
            Text("No extensions installed").foregroundStyle(.secondary).padding(.top, 30)
          }
        }
      }

      VStack(spacing: 8) {
        ContentNavigationButton(title: "Chrome Web Store", icon: "cart.fill", style: .main, bloated: true) {
          app.actions.createTab(in: app.currentWorkspace, url: model.webStoreURL, switchToTab: true)
        }
        ContentNavigationButton(title: "Load unpacked…", icon: "folder.fill", style: .cancel, bloated: true, action: loadUnpacked)
      }
    }
    .padding(15)
    .task { await model.refresh() }
  }

  private func loadUnpacked() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.begin { response in
      MainActor.assumeIsolated {
        guard response == .OK, let url = panel.url else { return }
        model.loadUnpacked(at: url)
      }
    }
  }
}

private struct ExtensionRow: View {
  let info: ExtensionInfo
  let model: ExtensionsListModel
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var hovering = false

  private var isPinned: Bool { app.currentWorkspace?.pinnedExtensionIds.contains(info.id) ?? false }
  private var canPin: Bool { isPinned || (app.currentWorkspace?.pinnedExtensionIds.count ?? 0) < 3 }

  var body: some View {
    HStack(spacing: 10) {
      icon

      VStack(alignment: .leading, spacing: 2) {
        Text(info.name).font(.body.weight(.medium)).lineLimit(1)
        Text("\(info.version) · \(info.description)")
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }

      Spacer(minLength: 8)

      Button(action: togglePin) {
        Image(systemName: isPinned ? "pin.fill" : "pin")
      }
      .buttonStyle(.plain)
      .foregroundStyle(isPinned ? palette.accent : Color.secondary)
      .disabled(!canPin)
      .help(isPinned ? "Unpin from left panel" : "Pin to left panel (max 3)")

      Toggle("", isOn: Binding(get: { info.isEnabled }, set: { model.setEnabled(info.id, $0) }))
        .toggleStyle(.switch)
        .labelsHidden()

      Button(action: confirmRemove) {
        Image(systemName: "trash")
      }
      .buttonStyle(.plain)
      .foregroundStyle(.secondary)
      .opacity(hovering ? 1 : 0.5)
    }
    .padding(8)
    .background(palette.background.highlighted(.low))
    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    .onHover { hovering = $0 }
    .accessibilityIdentifier("sideView.extensions.row")
  }

  @ViewBuilder private var icon: some View {
    if let data = info.iconPNG, let image = NSImage(data: data) {
      Image(nsImage: image).resizable().frame(width: 28, height: 28)
    } else {
      Image(systemName: "puzzlepiece.extension.fill").frame(width: 28, height: 28)
    }
  }

  private func togglePin() {
    guard let workspace = app.currentWorkspace else { return }
    if isPinned {
      workspace.pinnedExtensionIds.removeAll { $0 == info.id }
    } else if canPin {
      workspace.pinnedExtensionIds.append(info.id)
    }
  }

  private func confirmRemove() {
    app.modals.present(.confirmation(ConfirmationRequest(
      title: "Remove \(info.name)?", message: "This will uninstall the extension from Dew.", icon: "trash.fill",
      buttons: [
        ConfirmationRequest.Button(title: "Remove", style: .danger) { model.uninstall(info.id); app.modals.dismiss() },
        ConfirmationRequest.Button(title: "Cancel", style: .cancel) { app.modals.dismiss() }
      ])))
  }
}

/// Mini-window header chrome: 35 pt row with its
/// own small traffic lights (acting on the hosting window, not the main one), back/forward, centred
/// favicon+title (click copies the link), and a trailing lock/done + pop-out-exit pair.
struct MiniWindowHeaderView: View {
  let tab: BrowserTab
  let onClose: () -> Void

  @Environment(AppState.self) private var app
  @State private var showWorkspaceTitle = false
  @State private var hoveringDone = false

  var body: some View {
    ZStack(alignment: .center) {
      HStack(spacing: 0) {
        MiniWindowTrafficLights()
        Spacer(minLength: 10)
      }

      HStack(alignment: .center, spacing: 8) {
        TabFaviconView(tab: tab, size: 15)
          .saturation(hoveringDone ? 0.2 : 1.1)
        Text(tab.titleForTabRow)
          .foregroundStyle(.primary.opacity(0.8))
          .contentAnimatedStrikethrough(hoveringDone)
      }
      .lineLimit(1)
      .font(.body.weight(.medium))
      .contentShape(Rectangle())
      .onTapGesture { copyLink() }
      .accessibilityIdentifier("miniWindow.title")

      HStack {
        Spacer()
        HStack(spacing: 0) {
          if tab.locked {
            Button { app.actions.removeTab(tab); onClose() } label: {
              Image(systemName: "lock.fill")
            }
          } else {
            Button { app.actions.removeTab(tab); onClose() } label: {
              Image(systemName: "checkmark")
            }
            .onHover { hoveringDone = $0 }
          }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("miniWindow.done")

        Button { onClose() } label: {
          Image(systemName: "pip.exit").scaleEffect(x: -1)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .padding(.leading, 6)
        .accessibilityIdentifier("miniWindow.popOutExit")
      }
    }
    .padding(.horizontal, 14)
    .frame(maxWidth: .infinity, maxHeight: 35)
    .contentShape(Rectangle())
  }

  private func copyLink() {
    guard let url = tab.url else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url.absoluteString, forType: .string)
    app.toasts.post(Toast(title: "Copied!", icon: "doc.on.doc.fill", iconColorRole: .success))
  }
}

/// Small traffic lights that act on the window hosting them (a mini-window), not the main app window.
private struct MiniWindowTrafficLights: View {
  var body: some View {
    HStack(spacing: Metrics.stoplightSpacing) {
      light(.accentComplement, icon: "multiply") { NSApp.keyWindow?.close() }
      light(.accentMain, icon: "minus") { NSApp.keyWindow?.miniaturize(nil) }
      light(.accentSide, icon: "arrow.up.backward.and.arrow.down.forward") {
        if NSApp.currentEvent?.modifierFlags.contains(.option) ?? false {
          NSApp.keyWindow?.zoom(nil)
        } else {
          NSApp.keyWindow?.toggleFullScreen(nil)
        }
      }
    }
  }

  private func light(_ color: Color, icon: String, action: @escaping () -> Void) -> some View {
    MiniWindowTrafficLightButton(color: color, icon: icon, action: action)
  }
}

private struct MiniWindowTrafficLightButton: View {
  let color: Color
  let icon: String
  let action: () -> Void
  @State private var hovered = false

  private let size = Metrics.stoplightSize
  private var glyphSize: CGFloat { icon == "minus" ? (size / 2) * 2.squareRoot() : size / 2 }

  var body: some View {
    Button(action: action) {
      ZStack {
        Circle().fill(color)
        Circle().strokeBorder(color.opacity(0.5), lineWidth: 1).blendMode(.multiply)
        Image(systemName: icon)
          .resizable()
          .font(.system(size: 12, weight: .heavy, design: .rounded))
          .foregroundStyle(color.opacity(0.5))
          .opacity(hovered ? 1 : 0)
          .blendMode(.multiply)
          .aspectRatio(contentMode: .fit)
          .frame(width: glyphSize, height: glyphSize)
      }
      .frame(width: size, height: size)
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .animationWrapper(.easeInOut(duration: 0.1), value: hovered)
  }
}
