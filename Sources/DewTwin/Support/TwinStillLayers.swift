import QuartzCore

/// The twin's own layers: no implicit animation of their own. Core Animation's default action fades or moves a plain
/// layer's changed property over 0.25 s whatever Dew's "Enable animations" says and on no curve of today's: with
/// animations off the twin's ⌘T and workspace switch still moved for 9 to 20 frames (a real profile). Every motion
/// of the twin's is explicit (`TwinLayerMotion`), and AppKit's own view animations come through the view, so nothing
/// else is lost. Use these wherever a `CALayer`, `CAShapeLayer` or `CAGradientLayer` would be made.
class TwinStillLayer: CALayer {
  override class func defaultAction(forKey event: String) -> CAAction? { nil }
}

class TwinStillShapeLayer: CAShapeLayer {
  override class func defaultAction(forKey event: String) -> CAAction? { nil }
}

class TwinStillGradientLayer: CAGradientLayer {
  override class func defaultAction(forKey event: String) -> CAAction? { nil }
}
