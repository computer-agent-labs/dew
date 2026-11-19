import CoreGraphics
import Foundation
import ObjectiveC

/// Which route draws the twin's SwiftUI-made shadow pictures (`DEW_TWIN_RENDER`, read once), the sibling of
/// `DEW_TWIN_GRADIENT`: `renderbox` (the default: RenderBox, the private framework SwiftUI's `ImageRenderer`
/// draws with, `TwinRenderBoxShadow`), or `public` / `cg` (the twin's own Accelerate Gaussian, 1-3 levels off on the
/// ramp). There is no exact public route for these: today's slice is RenderBox's GPU blur (its own Metal shaders,
/// `filter_blur_fragment`: paired linear taps, half precision, a 0.875-scale layer for a 6 pt blur), and the GPU's own
/// rounding differs between Macs (two Macs can give different bytes for the same slice). `public` and `cg` both name
/// the twin's maths here. The launch line names the route (`TwinBuild.launchLine`).
enum TwinRenderPath: String {
  case renderbox, `public`, cg

  static let chosen: TwinRenderPath = TwinRenderPath(rawValue: ProcessInfo.processInfo.environment["DEW_TWIN_RENDER"] ?? "") ?? .renderbox
}

/// Today's card-shadow slice (`CardLevitationShadow.slice`: `ImageRenderer` over `Cast`, a ZStack of the card's shape
/// filled black at each layer's opacity, `.blur(radius:)`, `.offset(y:)`, padded by the reach), drawn by RenderBox the
/// way `ImageRenderer` has it drawn, so the bytes are today's on every Mac and macOS that SwiftUI's are.
///
/// The display list is SwiftUI's (seen 19 Nov 2026, through RenderBox's own description of the list SwiftUI
/// hands it): the canvas in pixels as the content rect, the device scale as one matrix, then per layer a layer holding the shape
/// (a continuous or circular rounded rect at the card's frame, moved by the layer's offset on whole pixels), a blur filter
/// of the layer's radius, drawn at full alpha in normal blending. RenderBox then picks the filter scale itself (0.875
/// for the 6 pt lift at 1x, 0.4375 at 2x). It's rendered by `RBDevice renderImageInRect:options:renderer:` with
/// ImageRenderer's options (scale, not opaque, colour mode 0, headroom 1, background GPU mode 1).
///
/// Everything private is reached through the Objective-C runtime (no headers, no link);
/// `alpha` returns nil when any class or method is missing (callers then use the twin's own maths).
enum TwinRenderBoxShadow {
  struct Layer: Hashable {
    var alpha: Double
    var blur: CGFloat
    var y: CGFloat
  }

  /// The picture's alpha (premultiplied black: its only channel), rows from the top, `width` × `height` pixels: the
  /// shape `card` (points, top-left origin) in a `canvas` big, at `scale`.
  static func alpha(canvas: CGSize, card: CGRect, cornerRadius: CGFloat, continuous: Bool, layers: [Layer],
                    scale: CGFloat) -> (alpha: [UInt8], width: Int, height: Int)? {
    let request = Request(canvas: canvas, card: card, cornerRadius: cornerRadius, continuous: continuous, layers: layers, scale: scale)
    lock.lock()
    let made = cache[request]
    lock.unlock()
    if let made { return made }
    guard let picture = render(request) else { return nil }
    lock.lock()
    cache[request] = picture
    lock.unlock()
    return picture
  }

  /// One picture's inputs (the cache's key).
  struct Request: Hashable {
    var canvas: CGSize
    var card: CGRect
    var cornerRadius: CGFloat
    var continuous: Bool
    var layers: [Layer]
    var scale: CGFloat

    private var numbers: [CGFloat] { [canvas.width, canvas.height, card.minX, card.minY, card.width, card.height, cornerRadius, scale] }
    static func == (a: Request, b: Request) -> Bool { a.numbers == b.numbers && a.continuous == b.continuous && a.layers == b.layers }
    func hash(into hasher: inout Hasher) {
      hasher.combine(numbers)
      hasher.combine(continuous)
      hasher.combine(layers)
    }
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var cache: [Request: (alpha: [UInt8], width: Int, height: Int)] = [:]

  /// Draws `requests` off the main thread, once per process (the first picture costs 110-320 ms: RenderBox and
  /// its GPU device starting; the next 1-2 ms), so the window's first card shadows find them made. Called at launch.
  static func warmUp(_ requests: [Request]) {
    guard TwinRenderPath.chosen == .renderbox, !warmed else { return }
    warmed = true
    DispatchQueue.global(qos: .userInitiated).async {
      for request in requests {
        _ = alpha(canvas: request.canvas, card: request.card, cornerRadius: request.cornerRadius, continuous: request.continuous,
                  layers: request.layers, scale: request.scale)
      }
    }
  }

  nonisolated(unsafe) private static var warmed = false

  private static func render(_ request: Request) -> (alpha: [UInt8], width: Int, height: Int)? {
    let canvas = request.canvas, card = request.card, cornerRadius = request.cornerRadius, continuous = request.continuous
    let layers = request.layers, scale = request.scale
    #if !arch(arm64)
    return nil
    #else
    guard TwinRenderPath.chosen == .renderbox, let classes, let device, scale > 0, canvas.width > 0, canvas.height > 0 else { return nil }
    let list = classes.list.init()
    unsafeBitCast(list.method(for: Sel.setProfile), to: SetUInt.self)(list, Sel.setProfile, 1)
    unsafeBitCast(list.method(for: Sel.setDefaultColorSpace), to: SetInt.self)(list, Sel.setDefaultColorSpace, 1)
    // The content rect in pixels, the scale as the list's one matrix; the render rect in points (SwiftUI's at 1x and 2x).
    let pixels = CGSize(width: canvas.width * scale, height: canvas.height * scale)
    unsafeBitCast(list.method(for: Sel.setContentRect), to: SetRect.self)(list, Sel.setContentRect, CGRect(origin: .zero, size: pixels))
    unsafeBitCast(list.method(for: Sel.concat), to: Concat.self)(list, Sel.concat, CGAffineTransform(scaleX: scale, y: scale))
    let shape = classes.shape.init()
    unsafeBitCast(shape.method(for: Sel.setRoundedRect), to: SetRoundedRect.self)(
      shape, Sel.setRoundedRect, CGRect(origin: .zero, size: card.size), CGSize(width: cornerRadius, height: cornerRadius), continuous ? 1 : 0)
    unsafeBitCast(shape.method(for: Sel.setRenderingMode), to: SetUInt.self)(shape, Sel.setRenderingMode, 0)
    for layer in layers {
      let fill = classes.fill.init()
      // `setColor:` takes a struct of four floats, which arm64 passes in four float registers, as four float arguments.
      unsafeBitCast(fill.method(for: Sel.setColor), to: SetColor.self)(fill, Sel.setColor, 0, 0, 0, Float(layer.alpha))
      // `.offset` lands on whole pixels (a 0.5 pt contact offset at 1x is drawn 1 pt down).
      let dy = (layer.y * scale).rounded() / scale
      unsafeBitCast(list.method(for: Sel.save), to: Plain.self)(list, Sel.save)
      unsafeBitCast(list.method(for: Sel.translate), to: Translate.self)(list, Sel.translate, Double(card.minX), Double(card.minY + dy))
      unsafeBitCast(list.method(for: Sel.beginLayer), to: Plain.self)(list, Sel.beginLayer)
      unsafeBitCast(list.method(for: Sel.addBlur), to: AddBlur.self)(list, Sel.addBlur, Double(layer.blur))
      unsafeBitCast(list.method(for: Sel.drawShape), to: DrawShape.self)(list, Sel.drawShape, shape, fill, 1, 0)
      unsafeBitCast(list.method(for: Sel.drawLayer), to: DrawLayer.self)(list, Sel.drawLayer, 1, 0)
      unsafeBitCast(list.method(for: Sel.restore), to: Plain.self)(list, Sel.restore)
    }
    guard let contents = list.perform(Sel.moveContents)?.takeUnretainedValue() else { return nil }
    if describes { lastDescription = (contents as? NSObject)?.debugDescription ?? "" }
    let renderer: @convention(block) (AnyObject) -> Void = { target in
      // The renderer's list starts at the device scale; the contents already carry it (their matrices are in pixels).
      unsafeBitCast(target.method(for: Sel.setCTM), to: Concat.self)(target, Sel.setCTM, .identity)
      unsafeBitCast(target.method(for: Sel.drawDisplayList), to: DrawList.self)(target, Sel.drawDisplayList, contents)
    }
    let options: NSDictionary = ["scale": NSNumber(value: Double(scale)), "opaque": NSNumber(value: false), "colorMode": NSNumber(value: 0),
                                 "targetHeadroom": NSNumber(value: 1), "backgroundGPUMode": NSNumber(value: 1)]
    let render = unsafeBitCast(device.method(for: Sel.renderImage), to: RenderImage.self)
    guard let image = render(device, Sel.renderImage, CGRect(origin: .zero, size: canvas), options, renderer as AnyObject)?.takeUnretainedValue()
    else { return nil }
    let width = image.width, height = image.height
    var rgba = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = rgba.withUnsafeMutableBytes { bytes -> Bool in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      context.setBlendMode(.copy)
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }
    return (stride(from: 3, to: rgba.count, by: 4).map { rgba[$0] }, width, height)
    #endif
  }

  /// Diagnostics (the pixel suite's guard and a test harness): keep the last display list's description.
  nonisolated(unsafe) static var describes = false
  nonisolated(unsafe) static var lastDescription = ""

  // MARK: RenderBox, through the runtime

  private typealias Plain = @convention(c) (AnyObject, Selector) -> Void
  private typealias SetUInt = @convention(c) (AnyObject, Selector, UInt32) -> Void
  private typealias SetInt = @convention(c) (AnyObject, Selector, Int32) -> Void
  private typealias SetRect = @convention(c) (AnyObject, Selector, CGRect) -> Void
  private typealias Concat = @convention(c) (AnyObject, Selector, CGAffineTransform) -> Void
  private typealias Translate = @convention(c) (AnyObject, Selector, Double, Double) -> Void
  private typealias SetRoundedRect = @convention(c) (AnyObject, Selector, CGRect, CGSize, Int32) -> Void
  private typealias SetColor = @convention(c) (AnyObject, Selector, Float, Float, Float, Float) -> Void
  private typealias AddBlur = @convention(c) (AnyObject, Selector, Double) -> Void
  private typealias DrawShape = @convention(c) (AnyObject, Selector, AnyObject, AnyObject, Float, Int32) -> Void
  private typealias DrawLayer = @convention(c) (AnyObject, Selector, Float, Int32) -> Void
  private typealias DrawList = @convention(c) (AnyObject, Selector, AnyObject) -> Void
  private typealias RenderImage = @convention(c) (AnyObject, Selector, CGRect, NSDictionary, AnyObject) -> Unmanaged<CGImage>?

  private enum Sel {
    static let setProfile = NSSelectorFromString("setProfile:")
    static let setDefaultColorSpace = NSSelectorFromString("setDefaultColorSpace:")
    static let setContentRect = NSSelectorFromString("setContentRect:")
    static let concat = NSSelectorFromString("concat:")
    static let setCTM = NSSelectorFromString("setCTM:")
    static let save = NSSelectorFromString("save")
    static let restore = NSSelectorFromString("restore")
    static let translate = NSSelectorFromString("translateByX:Y:")
    static let beginLayer = NSSelectorFromString("beginLayer")
    static let addBlur = NSSelectorFromString("addBlurFilterWithRadius:")
    static let drawShape = NSSelectorFromString("drawShape:fill:alpha:blendMode:")
    static let drawLayer = NSSelectorFromString("drawLayerWithAlpha:blendMode:")
    static let moveContents = NSSelectorFromString("moveContents")
    static let drawDisplayList = NSSelectorFromString("drawDisplayList:")
    static let setRoundedRect = NSSelectorFromString("setRoundedRect:cornerSize:cornerStyle:")
    static let setRenderingMode = NSSelectorFromString("setRenderingMode:")
    static let setColor = NSSelectorFromString("setColor:")
    static let sharedDefaultDevice = NSSelectorFromString("sharedDefaultDevice")
    static let renderImage = NSSelectorFromString("renderImageInRect:options:renderer:")
  }

  /// RenderBox's classes, each checked for every method used; nil when any is missing.
  private static let classes: (list: NSObject.Type, shape: NSObject.Type, fill: NSObject.Type, device: NSObject.Type)? = {
    _ = dlopen("/System/Library/PrivateFrameworks/RenderBox.framework/RenderBox", RTLD_NOW)
    guard let list = NSClassFromString("RBDisplayList") as? NSObject.Type, let shape = NSClassFromString("RBShape") as? NSObject.Type,
          let fill = NSClassFromString("RBFill") as? NSObject.Type, let device = NSClassFromString("RBDevice") as? NSObject.Type,
          [Sel.setProfile, Sel.setDefaultColorSpace, Sel.setContentRect, Sel.concat, Sel.setCTM, Sel.save, Sel.restore, Sel.translate, Sel.beginLayer,
           Sel.addBlur, Sel.drawShape, Sel.drawLayer, Sel.moveContents, Sel.drawDisplayList].allSatisfy({ list.instancesRespond(to: $0) }),
          shape.instancesRespond(to: Sel.setRoundedRect), shape.instancesRespond(to: Sel.setRenderingMode), fill.instancesRespond(to: Sel.setColor),
          device.responds(to: Sel.sharedDefaultDevice), device.instancesRespond(to: Sel.renderImage) else { return nil }
    return (list, shape, fill, device)
  }()

  /// RenderBox's shared device on the system GPU (ImageRenderer makes its own on the same GPU: the same shaders, the same
  /// bytes).
  nonisolated(unsafe) private static let device: NSObject? = {
    guard let classes else { return nil }
    return (classes.device as AnyObject).perform(Sel.sharedDefaultDevice)?.takeUnretainedValue() as? NSObject
  }()
}
