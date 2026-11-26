import AppKit
import DewCore
import SwiftUI

/// Start for a project that isn't running. Start shows what runs (the command,
/// the script's own text, its hooks and `.npmrc` settings) and asks, unless the person agreed to exactly that before.
struct DevServerStartButton<Label: View>: View {
  @Environment(AppState.self) private var app
  let plan: DevServerPlan
  let tab: BrowserTab?
  var started: () -> Void = {}
  @ViewBuilder let label: (_ start: @escaping () -> Void) -> Label
  @State private var asking = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      label {
        if app.localProjects.servers.memory.hasAgreed(plan.agreement, in: plan.folder.path) { run() } else { asking = true }
      }
      if asking {
        DevServerAgreement(plan: plan, keeps: app.localProjects.servers.keepsOnQuit, run: run) { asking = false }
          .transition(.opacity)
      }
    }
    .animationWrapper(.easeOut(duration: 0.2), value: asking)
  }

  private func run() {
    asking = false
    app.localProjects.start(plan, from: tab, toasts: app.toasts)
    started()
  }
}

/// "Dew will run `npm run dev`, which runs `vite --host`, in ~/code/storefront", before a Start of something not agreed
/// to yet: its hooks and `.npmrc` settings too, and what served the page last when that was something else.
struct DevServerAgreement: View {
  let plan: DevServerPlan
  let keeps: Bool
  let run: () -> Void
  let cancel: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let last = plan.lastServedBy {
        Label("This page was last served by \(last).", systemImage: "exclamationmark.triangle.fill")
          .font(.system(size: 12, weight: .medium)).foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("devServer.agreement.lastServedBy")
          .e2eFrame("devServer.agreement.lastServedBy")
      }
      Text("Dew will run").font(.system(size: 12)).foregroundStyle(.secondary)
      code(plan.command).accessibilityIdentifier("devServer.agreement.command")
      if !plan.script.isEmpty, plan.script != plan.command {
        Text("which runs").font(.system(size: 12)).foregroundStyle(.secondary)
        code(plan.script).accessibilityIdentifier("devServer.agreement.script").e2eFrame("devServer.agreement.script")
      }
      ForEach(plan.hooks, id: \.self) { hook in
        Text(hook.hasPrefix("pre") ? "first:" : "then:").font(.system(size: 12)).foregroundStyle(.secondary)
        code(hook).accessibilityIdentifier("devServer.agreement.hook")
      }
      if !plan.settings.isEmpty {
        Text("with the project's settings:").font(.system(size: 12)).foregroundStyle(.secondary)
        code(plan.settings.joined(separator: "\n")).accessibilityIdentifier("devServer.agreement.settings")
      }
      Text("in \(ProjectReader.shortPath(plan.folder)). This runs the project's own code. " + (keeps ? "It keeps running when Dew quits." : "It stops when Dew quits."))
        .font(.system(size: 12)).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 6) {
        DevServerButton(title: "Run", id: "devServer.agreement.run", prominent: true, action: run)
        DevServerButton(title: "Cancel", id: "devServer.agreement.cancel", action: cancel)
      }
    }
    .padding(10)
    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    .accessibilityIdentifier("devServer.agreement")
    .e2eFrame("devServer.agreement")
  }

  /// All of it, scrolling when it's long (`DevServerLook.codeScrolls`): this is what the person agrees to run.
  private func code(_ text: String) -> some View {
    let words = Text(text)
      .font(.system(size: 12, design: .monospaced))
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, 8).padding(.vertical, 5)
      .frame(maxWidth: .infinity, alignment: .leading)
    return Group {
      if DevServerLook.codeScrolls(text) {
        ScrollView { words }.frame(height: DevServerLook.codeScrollHeight).scrollIndicators(.visible)
      } else {
        words
      }
    }
    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
  }
}

/// The card's row for a server Dew runs: its state, and Show log, Restart and Stop (or Start again once it ended).
struct DevServerControls: View {
  @Environment(AppState.self) private var app
  let run: DevServers.Run
  let tab: BrowserTab
  /// Its page isn't answering yet.
  var starting = false
  let close: () -> Void

  private var servers: DevServers { app.localProjects.servers }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 7) {
        Circle().fill(DevServerLogDrawer.colour(run.phase)).frame(width: 7, height: 7)
        Text(DevServerLogDrawer.status(run, starting: starting)).font(.system(size: 12, weight: .medium))
          .accessibilityIdentifier("devServer.status")
        Text(run.command).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
          .lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
      }
      HStack(spacing: 6) {
        DevServerButton(title: "Show log", id: "devServer.showLog") {
          servers.drawers.insert(tab.id)
          close()
        }
        if run.isRunning {
          DevServerButton(title: "Restart", id: "devServer.restart") { restart() }
            .disabled(run.phase == .stopping)
          DevServerButton(title: "Stop", id: "devServer.stop") { Task { await servers.stop(run.folder) } }
            .disabled(run.phase == .stopping)
        } else {
          DevServerButton(title: "Start again", id: "devServer.startAgain", prominent: true) { restart() }
        }
      }
    }
    .padding(10)
    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    .accessibilityIdentifier("devServer.controls")
  }

  private func restart() { app.localProjects.restart(run.folder, toasts: app.toasts) }
}

/// The log drawer under a page whose project's server Dew runs: its output with its colours, file:line links into the
/// editor, and the server's controls. Closing it leaves the server running.
struct DevServerLogDrawer: View {
  @Environment(AppState.self) private var app
  let tab: BrowserTab
  let run: DevServers.Run

  static let height: CGFloat = 260
  private var servers: DevServers { app.localProjects.servers }
  /// Dew started it and the page isn't answering yet.
  private var starting: Bool {
    if case .notRunning? = app.localProjects.state(for: tab.url)?.state { return true }
    return tab.liveState.loadState.error != nil
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider().overlay(Color.white.opacity(0.08))
      lines
    }
    .frame(height: Self.height)
    .background(Color(white: 0.11))
    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 10, topTrailingRadius: 10, style: .continuous))
    .shadow(color: .black.opacity(0.25), radius: 12, y: -2)
    .environment(\.colorScheme, .dark)
    .environment(\.openURL, OpenURLAction { url in
      guard let link = EditorLink.fromDrawerURL(url) else { return .systemAction }
      ProjectApps.open(link.file, line: link.line, column: link.column, defaults: app.services.machineDefaults)
      return .handled
    })
    .accessibilityIdentifier("devServer.drawer")
    .e2eFrame("devServer.drawer")
  }

  private var header: some View {
    HStack(spacing: 8) {
      Circle().fill(Self.colour(run.phase)).frame(width: 7, height: 7)
      Text(run.name).font(.system(size: 12, weight: .semibold))
      Text(Self.status(run, starting: starting)).font(.system(size: 11.5)).foregroundStyle(.secondary)
        .accessibilityIdentifier("devServer.drawer.status")
      Text(run.command).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.tertiary)
        .lineLimit(1).truncationMode(.middle)
      Spacer(minLength: 8)
      DrawerIcon(symbol: "doc.on.doc", label: "Copy log", id: "devServer.drawer.copy") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(run.output.log.plainText, forType: .string)
        app.toasts.post(Toast(title: "Copied the log", icon: "doc.on.doc", iconColorRole: .accent))
      }
      if run.isRunning {
        DrawerIcon(symbol: "arrow.clockwise", label: "Restart", id: "devServer.drawer.restart") { app.localProjects.restart(run.folder, toasts: app.toasts) }
        DrawerIcon(symbol: "stop.fill", label: "Stop", id: "devServer.drawer.stop") { Task { await servers.stop(run.folder) } }
      } else {
        DrawerIcon(symbol: "play.fill", label: "Start again", id: "devServer.drawer.startAgain") { app.localProjects.restart(run.folder, toasts: app.toasts) }
      }
      DrawerIcon(symbol: "xmark", label: run.isRunning ? "Hide log" : "Close", id: "devServer.drawer.close") {
        servers.drawers.remove(tab.id)
        if !run.isRunning { Task { await servers.stop(run.folder) } }
      }
    }
    .padding(.horizontal, 12)
    .frame(height: 34)
  }

  /// Only this reads the output: new lines redraw the drawer's list, nothing else. Rows are made as they scroll into
  /// view (`LazyVStack`), each line's links found once (`DevServerOutput.links`).
  private var lines: some View {
    DrawerLines(output: run.output, folder: run.folder, root: run.root)
  }

  static func status(_ run: DevServers.Run, starting: Bool = false) -> String { DevServerLook.status(run, starting: starting) }

  static func colour(_ phase: DevServers.Phase) -> Color { Color(nsColor: DevServerLook.colour(phase)) }
}

private struct DrawerLines: View {
  let output: DevServerOutput
  let folder: URL
  let root: URL?

  var body: some View {
    let log = output.log
    let shown = log.shownLines
    let first = log.dropped
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 1) {
        ForEach(first..<(first + shown.count), id: \.self) { number in
          LogLine(line: shown[number - first], number: number, output: output, folder: folder, root: root)
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .defaultScrollAnchor(.bottom)
    .defaultScrollAnchor(.bottom, for: .sizeChanges)
    .accessibilityIdentifier("devServer.drawer.lines")
  }
}

private struct LogLine: View, Equatable {
  let line: String
  let number: Int
  let output: DevServerOutput
  let folder: URL
  let root: URL?

  nonisolated static func == (a: LogLine, b: LogLine) -> Bool { a.line == b.line && a.number == b.number }

  var body: some View {
    Text(attributed)
      .font(.system(size: 11.5, design: .monospaced))
      .foregroundStyle(Color(white: 0.86))
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// The line's coloured runs, with its file:line references as links into the editor.
  private var attributed: AttributedString {
    let runs = AnsiText.runs(line)
    var out = AttributedString()
    for run in runs {
      var piece = AttributedString(run.text)
      if let colour = run.style.colour { piece.foregroundColor = AnsiPalette.colour(colour) }
      if run.style.dim { piece.foregroundColor = (piece.foregroundColor ?? Color(white: 0.86)).opacity(0.55) }
      if run.style.bold { piece.inlinePresentationIntent = .stronglyEmphasized }
      if run.style.underline { piece.underlineStyle = .single }
      out += piece
    }
    let plain = String(out.characters)
    for link in output.links(number, plain: plain, folder: folder, root: root) {
      guard let url = EditorLink.drawerURL(link) else { continue }
      let from = plain.distance(from: plain.startIndex, to: link.range.lowerBound)
      let length = plain.distance(from: link.range.lowerBound, to: link.range.upperBound)
      let lower = out.characters.index(out.startIndex, offsetBy: from)
      let upper = out.characters.index(lower, offsetBy: length)
      out[lower..<upper].link = url
      out[lower..<upper].underlineStyle = .single
    }
    return out
  }
}

/// The drawer over a page, its own view so only it reads the servers (the pane's content doesn't redraw with them).
struct DevServerDrawerOverlay: View {
  @Environment(AppState.self) private var app
  let tab: BrowserTab

  var body: some View {
    if tab.liveState.miniWindowID == nil, app.localProjects.servers.drawers.contains(tab.id),
       let run = app.localProjects.serverRun(for: tab.url) {
      DevServerLogDrawer(tab: tab, run: run)
        .padding(.horizontal, 10)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
  }
}

/// The 16 terminal colours as the drawer draws them (on its dark background), and the 256-colour cube
/// (`DevServerLook.ansi`).
enum AnsiPalette {
  static func colour(_ index: Int) -> Color { Color(nsColor: DevServerLook.ansi(index)) }
}

private struct DrawerIcon: View {
  let symbol: String
  let label: String
  let id: String
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
        .frame(width: 24, height: 22)
        .background(Color.white.opacity(hovering ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .foregroundStyle(Color(white: 0.8))
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .dewToolTip([DewToolTip(label)])
    .accessibilityLabel(label)
    .accessibilityIdentifier(id)
    .e2eFrame(id)
  }
}

/// The card's and the agreement's buttons.
struct DevServerButton: View {
  @Environment(Palette.self) private var palette
  let title: String
  let id: String
  var prominent = false
  let action: () -> Void

  var body: some View {
    Button(action: action) { Text(title).lineLimit(1) }
      .buttonStyle(StandardButtonStyle(color: prominent ? palette.accent : Color.primary.opacity(0.06),
                                       hoveredColor: prominent ? palette.accent.opacity(0.85) : Color.primary.opacity(0.11), radius: 7,
                                       font: .system(size: 12.5, weight: .medium), horizontalPadding: 10, verticalPadding: 6))
      .foregroundStyle(prominent ? Color.white : Color.primary)
      .accessibilityIdentifier(id)
      .e2eFrame(id)
  }
}
