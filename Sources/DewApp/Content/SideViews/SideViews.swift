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

      // The actionable side views first, "Ask Dew" at the top (`SideViewType.allCases`).
      actionRow(icon: "ellipses.bubble.fill", title: "Ask Dew", shortcuts: app.keycaps(.toggleAssistant), id: "sideView.home.askDew") {
        show(.assistant)
      }
      actionRow(icon: "terminal.fill", title: "Agents", shortcuts: app.keycaps(.toggleAgents), id: "sideView.home.agents") {
        show(.agents)
      }
      actionRow(icon: "puzzlepiece.extension.fill", title: "Extensions", shortcuts: app.keycaps(.toggleExtensionsManager), id: "sideView.home.extensions") {
        show(.extensions)
      }
      actionRow(icon: "arrow.down.circle.fill", title: "Downloads", shortcuts: nil, id: "sideView.home.downloads") {
        show(.downloadManager)
      }
      actionRow(icon: "rectangle.righthalf.inset.fill.arrow.right", title: "Send page to side", shortcuts: app.keycaps(.sendToSideView),
               id: "sideView.home.sendToSide") {
        if let tab = app.currentWorkspace?.primaryTab { app.actions.sendPagesAcross([tab], toSide: true) }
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
    .e2eFrame(id)
  }
}

/// Downloads side view: file icon, name
/// (strike-through if cancelled), relative time (a name Dew Agent gave: the first one, struck through, and Undo),
/// Open/Show, hover-to-cancel, 3 pt progress.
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
      .buttonStyle(.dewPlain)
      .accessibilityIdentifier("sideView.downloads.back")

      Text("Downloads").font(.title3.bold())

      Spacer()

      if app.downloads.hasDownloads {
        Button("Clear all") { app.downloads.clearInactive() }
          .buttonStyle(.dewPlain)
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
          if entry.danger != .none, entry.isActive {
            Text(entry.danger == .uncommon ? "Not commonly downloaded" : "May be harmful")
              .foregroundStyle(Color.alert)
              .lineLimit(1)
          } else if case .failed = entry.state {
            // Its toast goes after a while: the row still says it, else it read as a finished file without Show.
            Text("Couldn't download")
              .foregroundStyle(Color.alert)
              .lineLimit(1)
              .accessibilityIdentifier("sideView.downloads.failed")
          } else if let tidied = entry.tidied {
            // Tidy Downloads: the name it came with, struck through (Arc's "Download renamed to:" card).
            Text(tidied.original.lastPathComponent)
              .strikethrough()
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
              .dewToolTip("Renamed by Dew Agent from \(tidied.original.lastPathComponent)")
              .accessibilityIdentifier("sideView.downloads.originalName")
          } else {
            Text(RelativeTimeCopy.string(for: entry.startedAt))
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }

        Spacer(minLength: 0)

        if entry.state == .completed {
          if entry.tidied != nil {
            Button("Undo") { app.effects.undoTidy(entry) }
              .buttonStyle(.dewPlain)
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(Color.secondary)
              .dewToolTip("Give the file its first name back")
              .accessibilityIdentifier("sideView.downloads.undoRename")
          }
          Button(isPDF ? "Open" : "Show", action: openOrShow)
            .buttonStyle(.dewPlain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(hovering ? palette.accent : Color.secondary)
        } else if entry.isActive {
          if entry.danger != .none {
            Button("Keep") { app.effects.keepDownload(entry) }
              .buttonStyle(.dewPlain)
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(hovering ? palette.accent : Color.secondary)
          }
          Button { entry.item?.cancel() } label: {
            Image(systemName: "multiply.circle.fill")
          }
          .buttonStyle(.dewPlain)
          .dewToolTip(entry.danger != .none ? "Delete" : "Cancel download")
          .accessibilityLabel(entry.danger != .none ? "Delete" : "Cancel download")
          .foregroundStyle(.secondary)
          .opacity(hovering || entry.danger != .none ? 1 : 0)
        }
      }

      if entry.state == .inProgress, entry.danger == .none {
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
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .onTapGesture(perform: openOrShow)
    .accessibilityIdentifier("sideView.downloads.row")
  }

  /// The row's click, as its Open / Show: only a finished file. A PDF still downloading, held by Safe Browsing, cancelled
  /// or failed isn't there to open (it opened in a page anyway), nor in Finder.
  private func openOrShow() {
    guard entry.state == .completed else { return }
    app.effects.openOrShow(entry, isPDF: isPDF)
  }
}
