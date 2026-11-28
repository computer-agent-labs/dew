#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// "Hardware video on YouTube" (`YouTubeVideoCodec`), off and on, one launch each (explicit only, numbers only):
/// `scripts/run-e2e.sh "perf-youtube-codec/off" --no-capture --profile <snapshot>`, then `…/on`; `…/default` leaves the
/// preference as the profile has it (on unless turned off). The same public video at
/// 1080p in the first window: the codec YouTube picked, renderer / GPU / whole-app CPU and footprint over 30 s after a
/// 20 s warm-up, and the frames dropped meanwhile.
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
    ctx.onCleanup { if !page.liveState.pendingDeletion { app.actions.removeTab(page, userInitiated: false, canUndo: false, showLockWarning: false) } }
    try await ctx.waitUntil("the video page's browser", timeout: 10) { app.runtime.browser(for: page) != nil }
    let browser = try ctx.unwrap(app.runtime.browser(for: page), "browser")
    try await ctx.waitForJS(browser, "!!document.querySelector('#movie_player') && !!document.querySelector('video')", timeout: 30)
    let av1Answer = try await ctx.js(browser, "MediaSource.isTypeSupported('video/webm; codecs=\"av01.0.08M.08\"')")
    ctx.metric("yt.mse_av1_supported", av1Answer.bool == true ? 1 : 0, unit: "bool")
    // 1080p, playing, muted (the measurement isn't about sound).
    _ = try await ctx.js(browser, """
      (() => { const p = document.querySelector('#movie_player'); const v = document.querySelector('video');
        try { p.setPlaybackQualityRange && p.setPlaybackQualityRange('hd1080', 'hd1080'); } catch (e) {}
        v.muted = true; v.play && v.play().catch(() => {}); return true })()
      """, userGesture: true)
    let playing = await ctx.poll(timeout: 30, interval: 0.5) {
      (try? await ctx.js(browser, "(() => { const v = document.querySelector('video'); return !!v && !v.paused && v.currentTime > 1 })()"))?.bool == true
    }
    try ctx.require(playing, "the video plays")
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
    if on && !YouTubeVideoCodec.hardwareDecodesAV1 {
      ctx.expect(av1Answer.bool == false, "YouTube's page is told AV1 isn't supported")
      ctx.expect(!video.hasPrefix("av01"), "YouTube picked another codec than AV1", String(video.prefix(4)))
    }
  }
}
