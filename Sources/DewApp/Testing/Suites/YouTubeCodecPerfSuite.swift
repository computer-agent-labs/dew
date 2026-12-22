#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// "Hardware video on YouTube" (`YouTubeVideoCodec`), off and on, one launch each (explicit only, numbers only):
/// `scripts/run-e2e.sh "perf-youtube-codec/off" --no-capture --profile <snapshot>`, then `…/on`; `…/default` leaves the
/// preference as the profile has it (on unless turned off). The same public video at
/// 1080p in the first window: the codec YouTube picked, renderer / GPU / whole-app CPU and footprint over 30 s after a
/// 20 s warm-up, and the frames dropped meanwhile. Each also checks what the setting does to the page: on (on a Mac
/// without AV1 hardware decoding) YouTube is told AV1 isn't supported; off, it gets the browser's own answer. When
/// YouTube's bot check refuses the video, the page is loaded again after a while (it often lets a later visit play),
/// then the test is skipped with YouTube's reason.
final class YouTubeCodecPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("perf-youtube-codec", explicitOnly: true) { s in
      s.summary = "A 1080p YouTube video with the hardware-video experiment off, on, and as the profile has it: codec, CPU, memory, dropped frames."
      for on in [false, true, nil] as [Bool?] {
        s.test(on.map { $0 ? "on" : "off" } ?? "default", timeout: 240, requires: [.shellDriver, .foreground, .realEngine]) { ctx in
          try await Self.measure(ctx, on: on)
        }
      }
    }]
  }

  /// `on`: nil leaves the preference as it is.
  @MainActor static func measure(_ ctx: E2EContext, on wanted: Bool?) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let saved = app.preferences.preferHardwareVideoOnYouTube
    ctx.onCleanup { app.setBoolPreference(.preferHardwareVideoOnYouTube, saved) }
    if let wanted { app.setBoolPreference(.preferHardwareVideoOnYouTube, wanted) }
    let on = app.preferences.preferHardwareVideoOnYouTube
    ctx.metric("yt.preference_on", on ? 1 : 0, unit: "bool")
    ctx.metric("yt.av1_hardware", YouTubeVideoCodec.hardwareDecodesAV1 ? 1 : 0, unit: "bool")
    let workspace = try ctx.unwrap(app.currentWorkspace, "workspace")
    let id = await d.e2eCreateTab(url: URL(string: ClosedWindowWalkthroughSuites.youTubeVideo)!, workspaceID: workspace.id.uuidString,
                                  parentID: nil, select: true)
    let page = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: id)!), "video page")
    ctx.onCleanup { if !page.liveState.pendingDeletion { app.actions.removeTab(page, userInitiated: false, canUndo: false, freesPinned: false) } }
    try await ctx.waitUntil("the video page's browser", timeout: 10) { app.runtime.browser(for: page) != nil }
    let browser = try ctx.unwrap(app.runtime.browser(for: page), "browser")
    // YouTube's verdict on playing the video here, from the watch page itself: "OK", or why it won't (its bot check,
    // "Sign in to confirm you're not a bot", answers LOGIN_REQUIRED). It often refuses a profile's first visit, and
    // plays the same video on a later visit once the refused page has been open a while (an immediate reload is
    // refused again).
    @MainActor func playability() async throws -> (status: String, reason: String) {
      let ready = "!window.__dewE2EStale && !!document.querySelector('#movie_player') && !!document.querySelector('video')"
      try await ctx.waitForJS(browser, ready, timeout: 30)
      let q = try? await ctx.js(browser, """
        (() => { const s = (window.ytInitialPlayerResponse || {}).playabilityStatus || {};
          return { status: String(s.status || ''), reason: String(s.reason || '') } })()
        """)
      return (q?["status"].string ?? "", q?["reason"].string ?? "")
    }
    var verdict = try await playability()
    // What the setting is for: on (on a Mac without AV1 hardware decoding) YouTube's page is told AV1 isn't supported;
    // off, or where the Mac decodes AV1 itself, the page gets the browser's own answer, which is yes. The script is in
    // every YouTube page from its start, whatever YouTube decides about the video, so this holds on a refused page too.
    let applies = YouTubeVideoCodec.applies(preferenceOn: on)
    let av1Answer = try await ctx.js(browser, "MediaSource.isTypeSupported('video/webm; codecs=\"av01.0.08M.08\"')")
    ctx.metric("yt.mse_av1_supported", av1Answer.bool == true ? 1 : 0, unit: "bool")
    let scripted = try await ctx.js(browser, "!!window.__dewNoAV1").bool == true
    ctx.expect(scripted == applies, applies ? "YouTube's page has the no-AV1 script" : "YouTube's page has no no-AV1 script")
    ctx.expect(av1Answer.bool == !applies, applies ? "YouTube's page is told AV1 isn't supported" : "YouTube's page is told AV1 is supported",
               av1Answer.description)
    // Only the bot check is waited out and skipped; any other refusal (the video taken down or restricted) fails, since
    // the test then needs another video.
    let botCheck = "LOGIN_REQUIRED"
    for _ in 0..<2 where verdict.status == botCheck {
      ctx.log("YouTube won't play it yet (\(verdict.status): \(verdict.reason)); loading the page again in 20 s")
      await ctx.sleep(20)
      _ = try? await ctx.js(browser, "window.__dewE2EStale = true")
      browser.reload(ignoringCache: false)
      verdict = try await playability()
    }
    if verdict.status == botCheck { try ctx.skip("YouTube refuses to play the video here (\(verdict.status): \(verdict.reason))") }
    try ctx.require(verdict.status.isEmpty || verdict.status == "OK", "YouTube lets the video play", "\(verdict.status): \(verdict.reason)")
    // 1080p, playing, muted (the measurement isn't about sound).
    _ = try await ctx.js(browser, """
      (() => { const p = document.querySelector('#movie_player'); const v = document.querySelector('video');
        try { p.setPlaybackQualityRange && p.setPlaybackQualityRange('hd1080', 'hd1080'); } catch (e) {}
        v.muted = true; v.play && v.play().catch(() => {}); return true })()
      """, userGesture: true)
    let playing = await ctx.poll(timeout: 30, interval: 0.5) {
      (try? await ctx.js(browser, "(() => { const v = document.querySelector('video'); return !!v && !v.paused && v.currentTime > 1 })()"))?.bool == true
    }
    // The player's own state when it doesn't (an error it shows, the media element's error and readiness).
    @MainActor func playerState() async -> String {
      (try? await ctx.js(browser, """
        (() => { const p = document.querySelector('#movie_player'); const v = document.querySelector('video'); const e = document.querySelector('.ytp-error');
          let s = {}; try { s = p && p.getStatsForNerds ? p.getStatsForNerds() : {}; } catch (x) {}
          return 'state ' + (p && p.getPlayerState ? p.getPlayerState() : '?') + ', ad ' + !!document.querySelector('.ad-showing')
            + ', error "' + (e && e.getClientRects().length ? e.innerText.trim().replace(/\\s+/g, ' ').slice(0, 160) : '') + '"'
            + ', media error ' + (v && v.error ? v.error.code : 0) + ', ready ' + (v ? v.readyState : -1) + ', network ' + (v ? v.networkState : -1)
            + ', paused ' + (v && v.paused) + ', time ' + (v ? v.currentTime : -1) + ', codecs "' + String(s.codecs || '') + '"' })()
        """))?.string ?? "no answer"
    }
    let notPlaying = playing ? nil : await playerState()
    try ctx.require(playing, "the video plays", notPlaying)
    await ctx.sleep(20)
    @MainActor func stats() async -> JSONValue? {
      try? await ctx.js(browser, """
        (() => { const p = document.querySelector('#movie_player'); const v = document.querySelector('video');
          const s = p && p.getStatsForNerds ? p.getStatsForNerds() : {}; const q = v.getVideoPlaybackQuality();
          return { codecs: String(s.codecs || ''), resolution: String(s.resolution || ''), dropped: q.droppedVideoFrames, total: q.totalVideoFrames,
                   width: v.videoWidth, height: v.videoHeight } })()
        """)
    }
    let before = await stats()
    let start = E2EProcess.snapshot()
    await ctx.sleep(30)
    let end = E2EProcess.snapshot()
    let after = await stats()
    let codecs = after?["codecs"].string ?? ""
    let video = codecs.split(separator: "/").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    ctx.metric("yt.codec_av1", video.hasPrefix("av01") ? 1 : 0, unit: "bool")
    ctx.metric("yt.codec_vp9", video.hasPrefix("vp09") || video.hasPrefix("vp9") ? 1 : 0, unit: "bool")
    ctx.metric("yt.codec_h264", video.hasPrefix("avc1") ? 1 : 0, unit: "bool")
    ctx.metric("yt.video_height", Double(after?["height"].double ?? -1), unit: "px")
    let dropped = (after?["dropped"].double ?? 0) - (before?["dropped"].double ?? 0)
    let frames = (after?["total"].double ?? 0) - (before?["total"].double ?? 0)
    ctx.metric("yt.frames_30s", frames, unit: "count")
    ctx.metric("yt.dropped_30s", dropped, unit: "count")
    // CPU % of one core over the 30 s, by process class (processes in both samples).
    let seconds = end.time - start.time
    var cpu: [String: Double] = [:]
    for p in end.processes {
      guard let q = start.processes.first(where: { $0.pid == p.pid }) else { continue }
      let cls = p.pid == getpid() ? "main" : p.type == "gpu-process" ? "gpu" : p.type == "renderer" ? "renderer" : "other"
      cpu[cls, default: 0] += Double(p.cpuNs &- q.cpuNs) / 1e9 / seconds * 100
    }
    for (cls, value) in cpu { ctx.metric("yt.cpu.\(cls)_percent", value, unit: "%") }
    ctx.metric("yt.cpu.total_percent", cpu.values.reduce(0, +), unit: "%")
    ctx.recordFootprintByClass(end, prefix: "yt")
    ctx.log("codec \(video.prefix(4)), \(Int(after?["height"].double ?? -1))p, dropped \(Int(dropped)) of \(Int(frames))")
    if applies { ctx.expect(!video.hasPrefix("av01"), "YouTube picked another codec than AV1", String(video.prefix(4))) }
  }
}
