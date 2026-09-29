import AppKit
import DewCore
import DewEngine

/// Bug: Dashlane's in-page menu ("webcard") under login fields never showed in Dew.
/// Real shell, a Dew-created tab, a real posted click into the username field; checks the webcard frame, its size
/// and that it paints. Needs Dashlane loaded (unpacked from the Web Store CRX):
///   scripts/run-e2e.sh dashlane --extra "--load-extension=/tmp/dashlane/x"
/// More pages (network): `--e2e-dashlane-urls=https://account.ycombinator.com/,…` in `--extra`.
final class DashlaneSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("dashlane", explicitOnly: true) { s in
      s.summary = "Dashlane's webcard under a login field after a real click, in a Dew tab of the real shell."
      let req: Set<E2ERequirement> = [.shellDriver, .foreground, .fixtures, .realEngine]

      s.test("webcard: a real click into a login field shows Dashlane's menu, sized and painting", timeout: 240, requires: req) { ctx in
        await ctx.engine.extensions.refresh()
        guard let dashlane = ctx.engine.extensions.installed.first(where: { $0.name.hasPrefix("Dashlane") }) else {
          try ctx.skip("Dashlane not loaded (--extra \"--load-extension=<unpacked Dashlane>\")")
        }
        ctx.log("extension: \(dashlane.name) \(dashlane.version) enabled=\(dashlane.isEnabled)")
        var urls = [try ctx.fixture("/passwords/login.html")]
        let extra = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--e2e-dashlane-urls=") }
        urls += (extra?.split(separator: "=", maxSplits: 1).last ?? "").split(separator: ",").compactMap { URL(string: String($0)) }
        let (d, w) = try await ctx.shell()
        await ctx.sleep(3)   // Dashlane's service worker starts after the extension loads
        let t = try await ctx.workspace(d, "Dashlane", tree: urls.indices.map { ("p\($0)", []) }, urls: urls)
        for (i, url) in urls.enumerated() {
          let label = url.host == "127.0.0.1" ? "fixture" : (url.host ?? "page")
          let id = t["p\(i)"]
          try await ctx.clickRow(d, w, id)
          let br = try await ctx.readyBrowser(d, w, id, fixtureReady: label == "fixture", timeout: 30)
          // Dashlane's content script classifies the fields (document_end + analysis).
          let classified = await ctx.poll(timeout: 15, interval: 0.25) {
            ((try? await ctx.js(br, "document.querySelectorAll('[data-kwimpalastatus]').length").int) ?? 0) > 0
          }
          let field = try await ctx.js(br, """
            (() => { const sel = 'input[type=email],input[autocomplete~=username],input[autocomplete~=email],input[name*=email i],input[name*=user i],input[id*=email i],input[type=text]';
              const el = [...document.querySelectorAll(sel)].find(e => e.offsetWidth > 0 && e.offsetHeight > 0);
              if (!el) return null; const r = el.getBoundingClientRect(); return {x: r.left + r.width / 2, y: r.top + r.height / 2}; })()
            """)
          guard let fx = field["x"].double, let fy = field["y"].double else {
            ctx.expect(false, "\(label): a login field on the page", field.brief())
            continue
          }
          let zoom = pow(1.2, br.state.zoomLevel)
          let v = br.view
          let p = v.convert(NSPoint(x: fx * zoom, y: v.isFlipped ? fy * zoom : v.bounds.height - fy * zoom), to: nil)
          ctx.log("\(label): classified=\(classified) click at page (\(Int(fx)),\(Int(fy))) hit \(ctx.hitViewName(w, p))")
          await E2EInput.click(at: p, in: w)
          let (sized, all) = await DashlaneWebcardProbe.waitForSizedFrame(br, timeout: 8)
          await ctx.sleep(0.6)   // the webcard fades in
          let image = ctx.capture(w, "dashlane-\(label)")
          let region = sized.flatMap { f in image.flatMap { DashlaneWebcardProbe.imageRect(f.rect, handle: br, image: $0) } }
          let teal = region.map { DashlaneWebcardProbe.tealPixels(image, in: $0) } ?? 0
          let page = try await ctx.js(br, "({focus: document.hasFocus(), vis: document.visibilityState, active: document.activeElement && (document.activeElement.tagName + '#' + document.activeElement.id)})")
          let detail = "frames=\(all) teal=\(teal) page=\(page.brief()) key=\(w.isKeyWindow) active=\(NSApp.isActive)"
          ctx.log("\(label): \(detail)")
          ctx.expect(classified, "\(label): Dashlane's content script classified the login fields")
          ctx.expect(sized != nil, "\(label): the webcard frame is in the page with a size", detail)
          if image != nil { ctx.expect(teal > 150, "\(label): the webcard paints (Dashlane teal inside its frame)", detail) }
        }
      }
    }]
  }
}
