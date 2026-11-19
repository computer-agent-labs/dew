import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of FolderDropIn (FolderDropIn.swift): kept apart so the AppKit twin compiles the
// rest without SwiftUI.

extension View {
  /// The icon's one small bounce as a page lands in its closed folder or divider (the mock's 1 → 1.22 → 0.94 → 1). A
  /// list cell that goes on to show another row starts over (`item`), rather than playing as its count of landings
  /// changes.
  func dropInBounce(_ trigger: Int, item: UUID) -> some View {
    keyframeAnimator(initialValue: 1.0, trigger: trigger) { content, scale in
      content.scaleEffect(scale)
    } keyframes: { _ in
      KeyframeTrack {
        CubicKeyframe(1.22, duration: Motion.duration(0.11))
        CubicKeyframe(0.94, duration: Motion.duration(0.11))
        CubicKeyframe(1.0, duration: Motion.duration(0.10))
      }
    }
    .id(item)
  }

  /// The row's one soft accent glow as a page lands (a bit of C's glow on A, 2026-11-09): in fast, out slowly.
  func dropInGlow(_ trigger: Int, item: UUID, color: Color, cornerRadius: CGFloat) -> some View {
    background {
      Color.clear.keyframeAnimator(initialValue: 0.0, trigger: trigger) { content, glow in
        content.background {
          RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(color.opacity(0.2 * glow))
            .shadow(color: color.opacity(0.35 * glow), radius: 5)
        }
      } keyframes: { _ in
        KeyframeTrack {
          CubicKeyframe(1.0, duration: Motion.duration(0.13))
          CubicKeyframe(0.0, duration: Motion.duration(0.42))
        }
      }
      .id(item)
      .allowsHitTesting(false)
    }
  }

  /// Where a closed folder's or divider's icon is on screen (`FolderIconAnchors`), for the drop-in to go into.
  func folderIconAnchor(_ id: UUID) -> some View {
    background(FolderIconAnchorProbe(id: id).allowsHitTesting(false))
  }
}

private struct FolderIconAnchorProbe: NSViewRepresentable {
  let id: UUID
  func makeNSView(context: Context) -> FolderIconAnchorView {
    let view = FolderIconAnchorView()
    view.id = id
    return view
  }
  func updateNSView(_ view: FolderIconAnchorView, context: Context) {
    guard view.id != id else { return }
    if let old = view.id { FolderIconAnchors.unregister(view, id: old) }
    view.id = id
    if view.window != nil { FolderIconAnchors.register(view, id: id) }
  }
}
