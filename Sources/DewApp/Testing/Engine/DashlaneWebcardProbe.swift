#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Finds Dashlane's in-page menu ("webcard") in a page and measures whether it paints (self-test `dashlane`, E2E
/// `dashlane`).
///
/// The webcard is a `chrome-extension://…/content/webui/index.html` iframe inside a popover in a CLOSED shadow root
/// of a 0×0 fixed host element (`data-dashlanecreated`), so neither page script (`querySelectorAll`) nor
/// `Page.getFrameTree` (the frame is out of process) sees it; `DOM.getDocument` with `pierce` does.
@MainActor
enum DashlaneWebcardProbe {
  struct Frame: CustomStringConvertible {
    var type: String      // `type=` of the webui URL (autofill-dropdown, …)
    var rect: CGRect      // CSS px in the main frame's viewport
    var description: String {
      "\(type) \(Int(rect.width))x\(Int(rect.height))@\(Int(rect.minX)),\(Int(rect.minY))"
    }
  }

  /// Webcard iframes currently in the page (any size).
  static func frames(_ handle: any BrowserHandle) async -> [Frame] {
    let (json, _) = await DewEngineBootstrap.devTools(handle, method: "DOM.getDocument", params: "{\"depth\":-1,\"pierce\":true}")
    guard let json, let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
          let root = obj["root"] as? [String: Any] else { return [] }
    var found: [(backendID: Int, src: String)] = []
    func walk(_ n: [String: Any]) {
      if (n["nodeName"] as? String) == "IFRAME", let attrs = n["attributes"] as? [String] {
        var a: [String: String] = [:]
        for i in stride(from: 0, to: attrs.count - 1, by: 2) { a[attrs[i]] = attrs[i + 1] }
        if let src = a["src"], src.hasPrefix("chrome-extension://"), src.contains("/content/webui/index.html"),
           let id = n["backendNodeId"] as? Int {
          found.append((id, src))
        }
      }
      for key in ["children", "shadowRoots"] { (n[key] as? [[String: Any]])?.forEach(walk) }
      if let doc = n["contentDocument"] as? [String: Any] { walk(doc) }
    }
    walk(root)
    var frames: [Frame] = []
    for f in found {
      let type = URLComponents(string: f.src)?.queryItems?.first { $0.name == "type" }?.value ?? "?"
      let (box, _) = await DewEngineBootstrap.devTools(handle, method: "DOM.getBoxModel", params: "{\"backendNodeId\":\(f.backendID)}")
      var rect = CGRect.zero
      if let box, let o = try? JSONSerialization.jsonObject(with: Data(box.utf8)) as? [String: Any],
         let model = o["model"] as? [String: Any], let q = model["border"] as? [Double], q.count == 8 {
        let xs = [q[0], q[2], q[4], q[6]], ys = [q[1], q[3], q[5], q[7]]
        rect = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
      }
      frames.append(Frame(type: type, rect: rect))
    }
    return frames
  }

  /// The first webcard frame placed in the viewport with its own size, polled for up to `timeout` seconds. Dashlane first
  /// adds the frame off-viewport (-1000,-1000) at the iframe default 300×150 and moves / sizes it when the webcard UI
  /// reports its geometry.
  static func waitForSizedFrame(_ handle: any BrowserHandle, timeout: TimeInterval) async -> (sized: Frame?, all: [Frame]) {
    let deadline = Date().addingTimeInterval(timeout)
    var all: [Frame] = []
    repeat {
      all = await frames(handle)
      if let f = all.first(where: { $0.rect.width >= 40 && $0.rect.height >= 40 && $0.rect.maxX > 0 && $0.rect.maxY > 0 }) {
        return (f, all)
      }
      try? await Task.sleep(nanoseconds: 250_000_000)
    } while Date() < deadline
    return (nil, all)
  }

  /// Dashlane's teal ("Log in now" button, account rows): light theme ~rgb(12,125,140), dark ~rgb(41,96,112).
  nonisolated static func isDashlaneTeal(r: Int, g: Int, b: Int) -> Bool {
    r < 70 && g >= 80 && g <= 150 && b - r >= 50 && g - r >= 40 && abs(g - b) <= 35
  }

  /// Teal pixels (every 2nd pixel in both directions) of `image` inside `rect` (image pixels, top-left origin;
  /// nil = the whole image).
  static func tealPixels(_ image: CGImage?, in rect: CGRect? = nil) -> Int {
    guard let image else { return 0 }
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    let r = (rect ?? bounds).integral.intersection(bounds)
    guard r.width >= 1, r.height >= 1, let crop = image.cropping(to: r) else { return 0 }
    let w = crop.width, h = crop.height
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
    ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
    var n = 0
    for y in stride(from: 0, to: h, by: 2) {
      for x in stride(from: 0, to: w, by: 2) {
        let o = (y * w + x) * 4
        if isDashlaneTeal(r: Int(buf[o]), g: Int(buf[o + 1]), b: Int(buf[o + 2])) { n += 1 }
      }
    }
    return n
  }

  /// `rect` (CSS px in the page's viewport) as image pixels of a capture of the page view's window (top-left origin).
  static func imageRect(_ rect: CGRect, handle: any BrowserHandle, image: CGImage) -> CGRect? {
    let v = handle.view
    guard let window = v.window, window.frame.width > 0 else { return nil }
    let zoom = pow(1.2, handle.state.zoomLevel)
    func windowPoint(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
      v.convert(NSPoint(x: x * zoom, y: v.isFlipped ? y * zoom : v.bounds.height - y * zoom), to: nil)
    }
    let a = windowPoint(rect.minX, rect.minY), b = windowPoint(rect.maxX, rect.maxY)
    let scale = CGFloat(image.width) / window.frame.width
    let h = window.frame.height
    return CGRect(x: min(a.x, b.x) * scale, y: (h - max(a.y, b.y)) * scale, width: abs(b.x - a.x) * scale, height: abs(b.y - a.y) * scale)
  }
}
