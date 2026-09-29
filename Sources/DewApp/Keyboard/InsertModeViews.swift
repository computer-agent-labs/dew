import DewCore
import SwiftUI

/// Sticky "Insert mode — Shortcuts are deactivated." toast, pinned bottom-trailing of the focused
/// web area by the shell. Fades to 0.2 two seconds after appearing (or after the pointer leaves); hover restores it;
/// dismissing collapses it to a 7 pt dot (accent for main, accentAlt for split) that re-expands on hover.
struct InsertModeToastView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let primary: Bool
  var onExit: (() -> Void)?

  @State private var opacity: Double = 1
  @State private var dismissed = false
  @State private var hidden = false
  @State private var fade = DelayedAction()

  private func scheduleFade() {
    fade.schedule(after: 2) {
      withAppAnimation(.easeInOut(duration: 2)) { opacity = 0.2 }
    }
  }

  var body: some View {
    Group {
      if dismissed {
        Circle()
          .fill(primary ? theme.accent : theme.accentAlt)
          .frame(width: 7, height: 7)
          .padding(.trailing, 5)
          .padding(.bottom, 20)
          .cmdHover { hovering in
            hidden = !hovering
            opacity = 1
            if !hovering { scheduleFade() }
          }
      }
      if !hidden {
        VStack(alignment: .leading, spacing: 5) {
          HStack(alignment: .center, spacing: 0) {
            Image(systemName: "keyboard")
              .font(.system(size: 18, weight: .bold, design: .rounded))
              .foregroundColor(primary ? theme.accent : theme.accentAlt)
              .frame(width: 30, alignment: .leading)
            Text("Insert mode")
              .font(.body.weight(.medium))
              .foregroundColor(.primary)
              .lineLimit(1)
            Spacer()
            Button {
              dismissed = true
              hidden = true
            } label: {
              Image(systemName: "multiply")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.secondary.opacity(0.9))
                .frame(width: 13, height: 13)
            }
            .buttonStyle(.plain)
            .padding(.leading, 5)
          }
          Text("Shortcuts are deactivated.")
            .font(.body)
            .foregroundColor(.secondary)
            .padding(.trailing, 20)
            .padding(.leading, 30)
        }
        .padding(.top, 15)
        .padding(.horizontal, 18)
        .padding(.bottom, 15)
        .background(theme.background)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .circular))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary, lineWidth: 0.5).opacity(0.3))
        .frame(width: 260)
        .opacity(opacity)
        .cmdHover { hovering in
          if hovering {
            fade.cancel()
            opacity = 1
          } else {
            scheduleFade()
          }
        }
        .padding(.trailing, 8 + 5)
        .padding(.bottom, 8)
        .onAppear(perform: scheduleFade)
        .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .animationWrapper(.spring(), value: hidden)
    .animationWrapper(.spring(), value: dismissed)
  }
}

/// Dim overlay while the override key is held / Insert mode is on: in prefer-website mode every
/// area except the focused one dims; in prefer-Dew mode the web areas dim. Tapping it exits Insert mode.
struct OverrideDimView: View {
  enum Area { case background, main, side }
  let env: CommandEnvironment
  let area: Area

  private var dimmed: Bool {
    guard env.keyboard.overrideMode else { return false }
    guard area == .background || env.context.chrome.leftPanelShowing else { return false }
    let focused: Area? = env.context.focusedArea == .primary ? .main : env.context.focusedArea == .secondary ? .side : nil
    if env.currentShortcutMode == .preferWebsite { return area != focused }
    return area != .background
  }

  var body: some View {
    if dimmed {
      Color.black.opacity(0.4)
        .onTapGesture { env.exitInsertMode() }
        .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.fastSnap)))
    }
  }
}
