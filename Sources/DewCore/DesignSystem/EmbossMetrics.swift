import CoreGraphics

/// The emboss's numbers containers lay out with (`EmbossedEdges`, Embossed.swift): SwiftUI-free, so the AppKit
/// twin shares them.
public enum EmbossMetrics {
  /// How far the shadow shows beyond the shape (offset plus blur: under half a level is left 4 pt out): a container that
  /// clips leaves this much room.
  public static let shadowReach: CGFloat = 5
}
