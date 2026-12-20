import Foundation

/// Where a WebKit page an agent drives runs (the app's `WebKitBrowserHandle.drive`). WebKit runs a page as shown only in
/// a window the person could see: a background tab's page, a covered or minimized window's, one on another desktop or in
/// a hidden Dew has its timers and animation frames stopped, so an agent's clicks, keys and pictures would act on a page
/// that doesn't run. Such a page is lent to a window nobody sees for the drive, and comes back after it.
public enum WebKitDrivePlace: Equatable, Sendable {
  /// It shows where it is: nothing to do.
  case inPlace
  /// Lent for the drive. `stillPicture`: it leaves a window that can show again (covered, minimized, on another desktop,
  /// a hidden Dew), so it still shows in its place there until it's back (live, or as its last picture).
  case lent(stillPicture: Bool)
  /// It stays where it is, at once: lending it wouldn't make it run (`Held` says why).
  case stays(Held)

  public enum Held: Equatable, Sendable {
    /// WebKit's own full screen or Picture in Picture window holds it.
    case webKitsOwnWindow
    /// Its docked Web Inspector holds it (and sizes the page's view).
    case inspector
    /// It's out of its place in Dew for something else (on its way between panes).
    case elsewhere
    /// Dew keeps its windows on a desktop of their own (a background test run, a dev copy's `--dev-space`), where the
    /// window a page is lent to stays too, and nobody is looking.
    case ownDesktop
    /// The screen is locked, or every display is asleep: no window shows, wherever it is.
    case screenOff

    /// Why a page that isn't showing can't take input or draw now, in a refusal's words.
    public var reason: String {
      switch self {
      case .webKitsOwnWindow: "the page isn't showing, and its full screen or Picture in Picture window holds it"
      case .inspector: "the page isn't showing, and its docked Web Inspector holds it"
      case .elsewhere: "the page isn't showing, and it's out of its place in Dew for now"
      case .ownDesktop: "the page isn't showing, and Dew keeps its windows on a desktop of their own here, where nobody looks"
      case .screenOff: "the page isn't showing, and the screen is locked or asleep, so no page runs as shown until it's back"
      }
    }
  }

  public init(showsInPlace: Bool, inWindow: Bool, inItsView: Bool, inWebKitsOwnWindow: Bool, inspectorShown: Bool,
              ownDesktop: Bool = false, screenOff: Bool = false) {
    if showsInPlace {
      self = .inPlace
    } else if inWebKitsOwnWindow {
      self = .stays(.webKitsOwnWindow)
    } else if inspectorShown {
      self = .stays(.inspector)
    } else if !inItsView {
      self = .stays(.elsewhere)
    } else if ownDesktop {
      self = .stays(.ownDesktop)
    } else if screenOff {
      self = .stays(.screenOff)
    } else {
      self = .lent(stillPicture: inWindow)
    }
  }
}
