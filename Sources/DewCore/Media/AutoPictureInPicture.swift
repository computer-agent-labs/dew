import Foundation

/// Automatic Picture in Picture (Settings › Pages & Links › Pages), as plain values: when a video with sound plays on a
/// page the person leaves, its video floats; when they come back to the page, the window Dew opened closes and the video
/// plays on in the page.
///
/// A page leaves when a window that showed it stops showing it while the window stays open: another page or workspace
/// in its pane, the window minimised (a mini-window too). Closing the page, its window or Dew, a mini-window ending,
/// Dew hidden, the account switching, and the page going into a mini-window, Peek, a split pane or full screen (still
/// shown) never count. The video floats `delay` after the page leaves, if the page is still off screen then and still `qualifies`, and
/// only while no Picture in Picture is open anywhere: one already floating, Dew's or the person's, stays.
/// Coming back closes only a window Dew opened (`opened`), never one the person opened.
public struct AutoPictureInPicture: Equatable, Sendable {
  /// What a page is doing when its float is due.
  public struct Page: Equatable, Sendable {
    public var id: UUID
    /// Its media session plays now (sound a person could hear: never a muted autoplay, never a sound under 5 s).
    public var isPlaying: Bool
    /// The page has a video: what plays is one that may float (`PageMediaSession.hasVideo`), or the page shows one
    /// (`TabLiveState.hasVideo`: a WebKit page's session doesn't offer a video marked `disablePictureInPicture`, which
    /// floats all the same). The page's script finds the one heard, or floats nothing.
    public var hasVideo: Bool
    /// Muted in Dew (the page row's speaker).
    public var isMuted: Bool
    /// A private page, or an agent's: never floats.
    public var isExcluded: Bool
    /// Uses the camera or microphone: a call, not a video.
    public var usesCameraOrMicrophone: Bool
    /// In its own full-screen window, or in Picture in Picture already.
    public var isFullscreen: Bool
    public var isInPictureInPicture: Bool
    /// When its media last started playing: of several due at once, the last started floats.
    public var startedAt: Date?

    public init(id: UUID, isPlaying: Bool, hasVideo: Bool, isMuted: Bool = false, isExcluded: Bool = false,
                usesCameraOrMicrophone: Bool = false, isFullscreen: Bool = false, isInPictureInPicture: Bool = false,
                startedAt: Date? = nil) {
      self.id = id; self.isPlaying = isPlaying; self.hasVideo = hasVideo; self.isMuted = isMuted; self.isExcluded = isExcluded
      self.usesCameraOrMicrophone = usesCameraOrMicrophone; self.isFullscreen = isFullscreen
      self.isInPictureInPicture = isInPictureInPicture; self.startedAt = startedAt
    }

    /// May float. The page's script checks the rest: the video it takes is the one heard, playing, drawn at least
    /// 100 × 100.
    public var qualifies: Bool {
      isPlaying && hasVideo && !isMuted && !isExcluded && !usesCameraOrMicrophone && !isFullscreen && !isInPictureInPicture
    }
  }

  /// What the app does after a change.
  public enum Action: Equatable, Sendable {
    /// Ask the page to float its video (it answers with `answered`).
    case enter(UUID)
    /// Close the Picture in Picture Dew opened for the page: it's on screen again.
    case exit(UUID)
  }

  /// A page left: it floats this long after (a quick hop through pages floats nothing). The player card's own delay.
  public static let delay: TimeInterval = 0.4

  /// Left, and due to float then.
  private var due: [UUID: Date] = [:]
  /// Asked to float, no answer yet.
  private var asking: Set<UUID> = []
  /// Floating because Dew put them there.
  public private(set) var opened: Set<UUID> = []
  /// On screen at the last change.
  private var onScreen: Set<UUID> = []

  public init() {}

  /// The pages on screen now. `left`: those that went off screen in a way that counts (see the type); any other page that
  /// went off screen is forgotten. A page back on screen stops waiting, and closes what Dew opened for it.
  public mutating func update(onScreen now: Set<UUID>, left: Set<UUID>, at date: Date) -> [Action] {
    var actions: [Action] = []
    for id in now.subtracting(onScreen) {
      due[id] = nil
      if opened.remove(id) != nil { actions.append(.exit(id)) }
    }
    for id in onScreen.subtracting(now) where left.contains(id) { due[id] = date.addingTimeInterval(Self.delay) }
    onScreen = now
    return actions
  }

  /// When the next float falls due, if one waits.
  public var nextDue: Date? { due.values.min() }

  /// The floats due by `date`, given what each page does now (nil: the page is gone). At most one: only while nothing
  /// floats (`anyPictureInPicture`), and not when the setting is off (`enabled`; those due are dropped).
  public mutating func takeDue(at date: Date, enabled: Bool, anyPictureInPicture: Bool, page: (UUID) -> Page?) -> [Action] {
    let ready = due.filter { $0.value <= date }.map(\.key)
    guard !ready.isEmpty else { return [] }
    for id in ready { due[id] = nil }
    guard enabled, !anyPictureInPicture, asking.isEmpty else { return [] }
    let pick = ready.compactMap(page).filter { $0.qualifies && !onScreen.contains($0.id) }
      .max { ($0.startedAt ?? .distantPast, $0.id.uuidString) < ($1.startedAt ?? .distantPast, $1.id.uuidString) }
    guard let pick else { return [] }
    asking.insert(pick.id)
    return [.enter(pick.id)]
  }

  /// The page's answer to `.enter`: its video floats, or nothing could. Back on screen meanwhile: it closes at once.
  public mutating func answered(_ id: UUID, entered: Bool) -> [Action] {
    guard asking.remove(id) != nil, entered else { return [] }
    if onScreen.contains(id) { return [.exit(id)] }
    opened.insert(id)
    return []
  }

  /// The page's Picture in Picture closed by other means (its window's ✕, the player card, the page itself), or the
  /// page went away: what opens next for it is no longer Dew's.
  public mutating func ended(_ id: UUID) {
    opened.remove(id)
    asking.remove(id)
  }

  /// Quitting, switching accounts: nothing more floats.
  public mutating func reset() { self = AutoPictureInPicture() }
}
