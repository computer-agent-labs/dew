import AppKit
import DewCore
import SwiftUI

/// The card's errors: the project's switch, "Watch for errors" (off until the
/// person turns it on), then the page's errors with where they are in the project, each with Open (the
/// editor at the line) and Copy for an agent (what "Fix with <agent>" will send once the Agents hub can start one here).
struct LocalPageErrorsSection: View {
  @Environment(AppState.self) private var app
  let tab: BrowserTab
  let project: LocalProject
  let close: () -> Void

  private var watch: LocalPageErrorWatch { app.localProjects.errors }

  var body: some View {
    let watched = watch.list.watches(project.folder)
    VStack(alignment: .leading, spacing: 6) {
      Toggle(isOn: Binding(get: { watched }, set: { app.localProjects.watchErrors(project.folder, $0) })) {
        VStack(alignment: .leading, spacing: 1) {
          Text("Watch for errors").font(.system(size: 12.5, weight: .medium))
          Text("Counts what this project's pages throw. Stays on this Mac.").font(.system(size: 11)).foregroundStyle(.secondary)
        }
      }
      .toggleStyle(.switch)
      .controlSize(.small)
      .accessibilityIdentifier("localProject.watchErrors")
      .e2eFrame("localProject.watchErrors")
      if watched {
        let errors = watch.errors[tab.id] ?? []
        if errors.isEmpty {
          Text("No errors on this page since it loaded.").font(.system(size: 11.5)).foregroundStyle(.secondary)
            .accessibilityIdentifier("localProject.errors.none")
            .e2eFrame("localProject.errors.none")
        } else {
          HStack {
            Text(LocalProjectChip.errorsText(errors.count)).font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
            Spacer()
            Button("Clear") { watch.clear(tab) }.buttonStyle(.link).font(.system(size: 11.5))
              .accessibilityIdentifier("localProject.errors.clear")
              .e2eFrame("localProject.errors.clear")
          }
          .padding(.top, 4)
          ScrollView {
            VStack(alignment: .leading, spacing: 6) {
              ForEach(errors.reversed()) { error in
                LocalPageErrorRow(error: error, tab: tab, project: project, close: close)
              }
            }
          }
          .frame(maxHeight: 220)
          .fixedSize(horizontal: false, vertical: errors.count < 3)
        }
      }
    }
  }
}

private struct LocalPageErrorRow: View {
  @Environment(AppState.self) private var app
  let error: LocalPageError
  let tab: BrowserTab
  let project: LocalProject
  let close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: "exclamationmark.octagon.fill").font(.system(size: 10.5)).foregroundStyle(.red)
        Text(error.message).font(.system(size: 12)).lineLimit(3).textSelection(.enabled)
        if error.repeats > 1 {
          Text("×\(error.repeats)").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
        }
      }
      HStack(spacing: 8) {
        if let file = error.file {
          Button {
            ProjectApps.open(file, line: error.fileLine ?? 1, column: error.fileColumn, defaults: app.services.machineDefaults)
            close()
          } label: {
            Text(place(file)).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.head)
          }
          .buttonStyle(.link)
          .dewToolTip([DewToolTip("Open in your editor at this line")])
          .accessibilityIdentifier("localProject.error.open")
        } else if let script = error.script {
          Text(script.lastPathComponent + (error.line.map { ":\($0)" } ?? "")).font(.system(size: 11.5, design: .monospaced))
            .foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 4)
        Button {
          let text = LocalPageErrors.handoff(error, page: tab.url, project: project)
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(text, forType: .string)
          app.toasts.post(Toast(title: "Copied for an agent", text: "Paste it to your agent.",
                                icon: "doc.on.doc", iconColorRole: .accent))
        } label: {
          Label("Copy for an agent", systemImage: "doc.on.doc").font(.system(size: 11.5))
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("localProject.error.copyForAgent")
        .e2eFrame("localProject.error.copyForAgent")
      }
    }
    .padding(8)
    .background(Color.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .accessibilityIdentifier("localProject.error")
  }

  private func place(_ file: URL) -> String {
    LocalPageErrors.relative(file, to: project.root ?? project.folder) + (error.fileLine.map { ":\($0)" } ?? "") + (error.fileColumn.map { ":\($0)" } ?? "")
  }
}
