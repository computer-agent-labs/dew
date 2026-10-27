import Foundation
import VideoToolbox

/// Preferences › Advanced › Experimental "Hardware video on YouTube" (2026-10-27; proposal C, on by
/// default for now; it can be turned off there if YouTube changes). YouTube streams AV1 to browsers that say they play
/// it, and Macs before M3 decode AV1 in software (about 70 % of a core per 1080p video in its renderer, measured on an
/// M2). With the preference on, YouTube's pages (and their embedded players) are told AV1 isn't supported, so YouTube
/// picks another codec (VP9 or H.264) that the Mac decodes in hardware. Every other answer is the browser's own. Only
/// on a Mac without AV1 hardware decoding; it applies to YouTube pages loaded after it's turned on.
public enum YouTubeVideoCodec {
  /// The Mac decodes AV1 in hardware (M3 and later): the preference does nothing there.
  public static let hardwareDecodesAV1: Bool = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)

  /// The script applies: the preference is on and the Mac has no AV1 hardware decoding.
  public static func applies(preferenceOn: Bool, hardwareDecodesAV1: Bool = hardwareDecodesAV1) -> Bool {
    preferenceOn && !hardwareDecodesAV1
  }

  public static let matches = [
    "https://www.youtube.com/*", "https://m.youtube.com/*", "https://music.youtube.com/*", "https://youtube.com/*",
    "https://www.youtube-nocookie.com/*",
  ]

  /// Main world, before YouTube's scripts, in every frame (embedded players): AV1 types are unsupported in
  /// `MediaSource.isTypeSupported` (and `ManagedMediaSource`'s), `HTMLMediaElement.canPlayType` and
  /// `navigator.mediaCapabilities.decodingInfo`; other types get the browser's answer.
  public static let source = #"""
  (() => {
    if (window.__dewNoAV1) return;
    Object.defineProperty(window, '__dewNoAV1', { value: true });
    const isAV1 = (type) => typeof type === 'string' && /(^|[^a-z0-9])av0?1([.,"' ;]|$)/i.test(type);
    const wrapIsTypeSupported = (MS) => {
      if (!MS || typeof MS.isTypeSupported !== 'function') return;
      const original = MS.isTypeSupported;
      Object.defineProperty(MS, 'isTypeSupported', { configurable: true, writable: true,
        value: function isTypeSupported(type) { return isAV1(type) ? false : original.call(this, type); } });
    };
    wrapIsTypeSupported(window.MediaSource);
    wrapIsTypeSupported(window.ManagedMediaSource);
    const element = window.HTMLMediaElement && HTMLMediaElement.prototype;
    if (element && typeof element.canPlayType === 'function') {
      const canPlayType = element.canPlayType;
      Object.defineProperty(element, 'canPlayType', { configurable: true, writable: true,
        value: function canPlayType_(type) { return isAV1(type) ? '' : canPlayType.call(this, type); } });
    }
    const capabilities = navigator.mediaCapabilities;
    if (capabilities && typeof capabilities.decodingInfo === 'function') {
      const decodingInfo = capabilities.decodingInfo;
      Object.defineProperty(capabilities, 'decodingInfo', { configurable: true, writable: true,
        value: function decodingInfo_(config) {
          const type = config && config.video && config.video.contentType;
          if (isAV1(type)) return Promise.resolve({ supported: false, smooth: false, powerEfficient: false });
          return decodingInfo.call(this, config);
        } });
    }
  })();
  """#

  public static let userScript = UserScript(name: "dew-youtube-codec", source: source, injectionTime: .documentStart,
                                            allFrames: true, matches: matches)
}
