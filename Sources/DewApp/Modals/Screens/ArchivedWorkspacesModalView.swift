import DewCore
import SwiftUI

/// "Archived Workspaces" (840 pt): header with "Delete all", then a horizontal strip of
/// 300×500 cards (newest first, padded with placeholders to 3) with Revive / Trash buttons.
struct ArchivedWorkspacesModalView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment
  @State private var hoveringDeleteAll = false

  static let cardWidth: CGFloat = 300
  static let cardHeight: CGFloat = 500
  static let buttonHeight: CGFloat = 36
  static let archiveButtonWidth: CGFloat = 170

  private var archived: [WorkspaceSummary] {
    env.context.archivedWorkspaces.sorted { ($0.archivedAt ?? .distantPast) > ($1.archivedAt ?? .distantPast) }
  }

  var body: some View {
    let archived = self.archived
    let background = theme.background
    VStack(spacing: 5) {
      ZStack {
        HStack(alignment: .center, spacing: 8) {
          Image(systemName: "tray.full.fill").foregroundColor(theme.accent)
          Text("Archived Workspaces").foregroundColor(.primary)
        }
        .font(.title.weight(.bold))

        HStack {
          // Back to the Workspaces sheet (`WorkspaceOverviewModalView`), which has the way here.
          Button { env.modals.present(.workspaceOverview) } label: {
            HStack(spacing: 5) {
              Image(systemName: "chevron.left")
              Text("All workspaces")
            }
            .font(.system(size: 13, weight: .medium))
          }
          .buttonStyle(.standard(color: Color.secondary.opacity(0.12), hoveredColor: Color.secondary.opacity(0.2), radius: 10))
          .e2eFrame("archivedWorkspaces.allWorkspaces")
          Spacer()
          if !archived.isEmpty {
            Button { env.modals.present(.deleteWorkspace(.multiple(workspacesCount: archived.count))) } label: {
              HStack {
                Image(systemName: hoveringDeleteAll ? "trash.fill" : "trash")
                Text("Delete all")
              }
              .foregroundColor(background)
            }
            .buttonStyle(.standard(color: Color.secondary.opacity(0.3), hoveredColor: .alert, foregroundColor: background))
            .cmdHover { hoveringDeleteAll = $0 }
            .frame(maxWidth: .infinity, alignment: .trailing)
          }
        }
      }
      .padding(.horizontal, 35)

      Text("Nice place you got, want to revive an old workspace?")
        .foregroundColor(.secondary)
        .padding(.bottom, 10)

      ZStack {
        ScrollView(.horizontal, showsIndicators: false) {
          LazyHStack(spacing: 20) {
            ForEach(archived) { workspace in
              ArchivedWorkspaceCardView(env: env, workspace: workspace)
            }
            ForEach(0..<max(0, 3 - archived.count), id: \.self) { _ in
              ArchivedWorkspacePlaceholderCard()
            }
          }
          .padding(.horizontal, 45)
        }
        .compositingGroup()
        .blur(radius: archived.isEmpty ? 2 : 0)
        // On the glass the cards fade out at the sides (a mask); on the solid card, the card's colour over them.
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

        if archived.isEmpty {
          VStack(spacing: 5) {
            Text("Looks like you have no archived workspaces!").font(.body.bold())
            Text("Right-click > Archive").foregroundColor(.secondary)
          }
        }
      }
      .frame(height: 540)
    }
    .padding(.vertical, 35)
    .background {  // the Lazy Search glass from macOS 26, like the dialogs (2026-10-29)
      if LiquidGlass.isAvailable { PanelGlass(cornerRadius: 18, rimInset: 1) } else { background }
    }
    .panelOverlay(showOverlay: true, cornerRadius: 18)
  }
}

/// Opaque in the middle, fading to clear over `width` at the leading and trailing edges.
struct SideFadeMask: View {
  let width: CGFloat

  var body: some View {
    HStack(spacing: 0) {
      LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: width)
      Color.black
      LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: width)
    }
  }
}

private struct ArchivedWorkspaceCardView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment
  let workspace: WorkspaceSummary
  @State private var hoveringCard = false
  @State private var hoveringRevive = false
  @State private var hoveringTrash = false

  private var tabs: [TabSummary] { env.context.tabs(inWorkspace: workspace.id) }

  var body: some View {
    let tabs = self.tabs
    let side = tabs.filter(\.isInSideView)
    let main = tabs.filter { !$0.isInSideView }
    let background = theme.background
    VStack(alignment: .leading, spacing: 5) {
      // An incognito workspace keeps no times (`SessionStore.record(for:)`): no "archived …" for it.
      if let archivedAt = workspace.archivedAt, !workspace.isPrivate {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
          Image(systemName: "clock").font(.caption.weight(.semibold))
          Text("archived " + RelativeTime.full(archivedAt)).font(.caption.weight(.medium))
        }
        .foregroundColor(Color.secondary.opacity(0.5))
      }
      VStack(alignment: .leading, spacing: 10) {
        ZStack {
          VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 2) {
              Text(workspace.title)
                .font(.title2)
                .foregroundColor(Color.primary.opacity(0.8))
                .fontWeight(.medium)
                .lineLimit(1)
                .strikethrough(hoveringTrash, color: Color.secondary.opacity(0.7))
              Spacer(minLength: 0)
              IconGlyph(icon: workspace.iconSpec, font: .system(size: 15, weight: .medium), size: 18)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentComplement.opacity(0.15)))
            }
            .padding(.bottom, 5)

            ScrollView(.vertical) {
              LazyVStack(spacing: 5) {
                Section(header: !side.isEmpty && !main.isEmpty
                  ? AnyView(divider("Main", icon: nil, color: theme.accent)) : AnyView(EmptyView())) {
                  rows(main)
                }
                if !side.isEmpty {
                  Section(header: divider("Side", icon: "rectangle.righthalf.inset.fill", color: theme.accentAlt)) { rows(side) }
                }
              }
            }
            .padding(.horizontal, 2)
          }
          LinearGradient(colors: [background.opacity(0), background], startPoint: .top, endPoint: .bottom)
            .frame(height: 40)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .allowsHitTesting(false)
        }

        HStack(spacing: 8) {
          Button { env.context.unarchiveWorkspace(workspace.id) } label: {
            HStack(spacing: 5) {
              ZStack {
                Image(systemName: "tray.and.arrow.up.fill").opacity(hoveringRevive ? 1 : 0)
                Image(systemName: "tray.and.arrow.up").opacity(hoveringRevive ? 0 : 1)
              }
              Text(hoveringCard ? "Revive" : "")
                .font(.system(.body, design: .rounded))
                .opacity(hoveringCard ? 1 : 0)
            }
            .font(.system(size: 16, weight: .semibold, design: .rounded))
            .animationWrapper(.easeInOut(duration: 0.5).delay(hoveringCard ? 1 : 0), value: hoveringCard)
          }
          .buttonStyle(.standard(color: theme.accent.saturate(by: -30), hoveredColor: theme.accent, radius: 10, foregroundColor: background,
                                 fillContainer: true))
          .cmdHover { hoveringRevive = $0 }
          .accessibilityLabel("Revive \(workspace.title)")

          Button { env.modals.present(.deleteWorkspace(.single(workspaceID: workspace.id))) } label: {
            Image(systemName: hoveringTrash ? "trash.fill" : "trash")
              .font(.system(size: 16, weight: .semibold, design: .rounded))
          }
          .foregroundColor(background)
          .buttonStyle(.standard(color: Color.secondary.opacity(0.3), hoveredColor: .alert, radius: 10, foregroundColor: background))
          .cmdHover { hoveringTrash = $0 }
          .accessibilityLabel("Delete \(workspace.title)")
        }
        .frame(height: ArchivedWorkspacesModalView.buttonHeight)
      }
      .padding(20)
      .frame(width: ArchivedWorkspacesModalView.cardWidth, height: ArchivedWorkspacesModalView.cardHeight)
      .opacity(hoveringCard ? 1 : 0.7)
      .saturation(hoveringCard ? 1.05 : 0.2)
      .background(background)
      .brightness(hoveringRevive ? 0 : -0.02)
      .smoothCornerRadius(15)
      .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Color.secondary.opacity(0.2), lineWidth: 0.5))
      .compositingGroup()
      .cmdHover { hoveringCard = $0 }
      .shadow(color: Color(white: 0.1).opacity(hoveringCard ? 0.1 : 0), radius: 3, y: 2)
    }
    .offset(y: hoveringCard ? -2 : 0)
    .animationWrapper(.slowSmooth, value: hoveringRevive)
    .animationWrapper(.spring(), value: hoveringCard)
  }

  private func divider(_ title: String, icon: String?, color: Color) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(title).lineLimit(1)
      if let icon { Image(systemName: icon) }
      Spacer()
    }
    .font(.system(size: 14).weight(.medium))
    .foregroundColor(color)
    .padding(.top, 2)
  }

  private func rows(_ tabs: [TabSummary]) -> some View {
    ForEach(tabs) { tab in
      HStack(spacing: 10) {
        // An incognito workspace's page asks no server for its icon: one on this Mac, else the globe (`TabSummary.rowIcon`).
        IconGlyph(icon: tab.rowIcon, font: .system(size: 13), size: 15, imageCornerRadius: 3.2)
          .environment(\.commandImagesOffline, tab.isPrivate)
        Text(tab.rowTitle)
          .foregroundColor(Color.secondary.opacity(0.8))
          .lineLimit(1)
          .strikethrough(hoveringTrash, color: .secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
        if tab.isLocked {
          Image(systemName: "lock.fill").font(.system(size: 11)).foregroundColor(.secondary)
        }
      }
      .padding(.leading, tab.parentID != nil ? 14 : 0)
      .frame(height: 36)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

private struct ArchivedWorkspacePlaceholderCard: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }

  var body: some View {
    let bar = Color.secondary.opacity(0.1)
    VStack(alignment: .trailing, spacing: 5) {
      Text("")
      VStack(alignment: .leading, spacing: 13) {
        HStack(spacing: 15) {
          RoundedRectangle(cornerRadius: 2, style: .continuous).fill(bar).frame(width: 70, height: 12)
          RoundedRectangle(cornerRadius: 10, style: .continuous).fill(bar).frame(width: 28, height: 28)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        VStack(alignment: .leading, spacing: 4) {
          ForEach(0...5, id: \.self) { _ in
            HStack(spacing: 12) {
              RoundedRectangle(cornerRadius: 3.2, style: .continuous).fill(bar).frame(width: 15, height: 15)
              RoundedRectangle(cornerRadius: 2, style: .continuous).fill(bar).frame(width: 50, height: 8)
            }
            .frame(height: 36)
          }
        }
        Spacer()
        HStack(alignment: .bottom, spacing: 10) {
          RoundedRectangle(cornerRadius: 10, style: .continuous).fill(bar).frame(width: ArchivedWorkspacesModalView.archiveButtonWidth)
          RoundedRectangle(cornerRadius: 10, style: .continuous).fill(bar)
        }
        .frame(height: ArchivedWorkspacesModalView.buttonHeight)
      }
      .padding(20)
      .frame(width: ArchivedWorkspacesModalView.cardWidth, height: ArchivedWorkspacesModalView.cardHeight)
      .compositingGroup()
      .opacity(0.7)
      .saturation(0.2)
      .background(theme.background)
      .brightness(-0.02)
      .smoothCornerRadius(15)
      .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Color.secondary.opacity(0.2), lineWidth: 0.5))
    }
  }
}
