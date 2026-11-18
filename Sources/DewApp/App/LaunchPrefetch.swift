import AppKit
import DewCore
import Foundation

/// A launch's work that needs no main-actor state, started on another thread while the engine starts (CefInitialize
/// holds the main thread ~75 ms) instead of after it: the database's open (with its migrations), the library's rows read
/// from it (`SessionStore.readLibraryRows`), the bundled fonts' registration and the default browser's lookup in
/// LaunchServices. It saves the main thread about 30 ms before the window.
///
/// Started once the engine's framework is loaded (`EngineWiring.makeEngine`'s `afterFrameworkLoad`), never before. The
/// framework's load makes PartitionAlloc's malloc zone the process's default (its static initializer). SQLite allocates
/// through the default zone and asks that zone for a block's size: a block allocated before the switch and grown after it
/// stays in the system's zone, and PartitionAlloc's zone answers 0 for its size. SQLite's statement compiler then grows
/// its op array forever (`growOp3`, 99% CPU) and the launch waits for this work in `takeLibrary` for good (17 Nov,
/// 1 launch in 21 of a fresh-profile quit stress). `defaultZoneAtStart` records the zone the work started under: the
/// launch stress checks it is the zone the app ends with.
///
/// Nothing changes order. Each result is taken where the main thread did that work before (the database and the rows
/// in `AppServices.init`, the default browser in `OnboardingSystem.refreshDefaultBrowser`, the fonts in
/// `applicationDidFinishLaunching`), and the main thread waits there for the other thread if it isn't done. The library's
/// objects, the window and everything shown are still made on the main thread, in their old order.
///
/// No data race: the other thread makes values only (an `AppDatabase`, which is `Sendable`; the rows; a URL and two
/// strings) into `Results`, and touches no main-actor state. The main thread reads `Results` only after
/// `DispatchWorkItem.wait()` has returned, which orders the work's writes before those reads (and lends the work the
/// waiting thread's priority). `pending` and the taken flags are main-actor state. The fonts go through
/// `DewFont.registerBundledFonts`, a `static let` the runtime makes once, whichever thread asks first: the main thread's
/// call waits for the other's. Nothing else writes the database before `AppServices` opens it at a launch, so the rows
/// read early are the rows it would read.
///
/// A step that fails here isn't kept: the main thread does it again in its old place and meets the error there (the
/// database alert), as before. Another data folder than the one read early (none at a launch today) is read in place too.
///
/// Off by default since 17 Nov 2026, after a stress run hung with this thread spinning inside the database's
/// migration while the main thread waited in `takeLibrary`: the malloc zone switch above, when the work started before
/// the framework's load. That start is fixed; whether the early start is on by default again is decided apart.
/// `DEW_LAUNCH_PREFETCH=1`: the early start, opt-in. `DEW_LAUNCH_SERIAL=1` still means serial (it wins).
enum LaunchPrefetch {
  /// The opt-in: `1` starts the work early on another thread.
  static let prefetchVariable = "DEW_LAUNCH_PREFETCH"
  /// The old kill switch, still honoured (it wins over the opt-in).
  static let serialVariable = "DEW_LAUNCH_SERIAL"
  static var isSerial: Bool {
    let environment = ProcessInfo.processInfo.environment
    return environment[serialVariable] == "1" || environment[prefetchVariable] != "1"
  }

  /// Written by the work item only, read only after it has finished.
  private final class Results: @unchecked Sendable {
    var database: AppDatabase?
    var rows: LibraryRows?
    var defaultBrowser: DefaultBrowserApp?
  }

  private struct Pending {
    let databaseURL: URL
    let work: DispatchWorkItem
    let results: Results
  }

  @MainActor private static var pending: Pending?
  /// The work was waited for (a `DispatchWorkItem` can be waited for once only).
  @MainActor private static var finished = false
  @MainActor private static var libraryTaken = false
  @MainActor private static var browserTaken = false
  /// The process's default malloc zone's name when the work started (nil: not started at this launch).
  @MainActor private(set) static var defaultZoneAtStart: String?

  /// The work's start for `EngineWiring.makeEngine`'s `afterFrameworkLoad` (nil: an engine-harness launch, which has no
  /// library).
  @MainActor static func starter(for options: LaunchOptions) -> (@MainActor () -> Void)? {
    if options.engineHarness { return nil }
    let dataDirectory = options.dataDirectory
    return { start(dataDirectory: dataDirectory) }
  }

  /// Starts the work on a background queue (once; only with `DEW_LAUNCH_PREFETCH=1`). Only after the engine's framework is
  /// loaded (see above).
  @MainActor static func start(dataDirectory: URL) {
    guard !isSerial, pending == nil else { return }
    defaultZoneAtStart = defaultZoneName()
    let databaseURL = AppServices.databaseURL(in: dataDirectory)
    let results = Results()
    // `@Sendable`: not isolated to the main actor (whose runtime check would stop the app on this queue).
    let work = DispatchWorkItem(qos: .userInitiated) { @Sendable in
      if let database = try? AppDatabase.open(at: databaseURL) {
        results.database = database
        results.rows = try? SessionStore.readLibraryRows(from: database)
      }
      results.defaultBrowser = DefaultBrowserApp.current()
      _ = DewFont.registerBundledFonts()
    }
    pending = Pending(databaseURL: databaseURL, work: work, results: results)
    DispatchQueue.global(qos: .userInitiated).async(execute: work)
  }

  /// The database opened early and the library's rows read from it, if they were for `databaseURL`; once. Nil: nothing
  /// started, already taken, another file, or the open failed (the caller opens and reads in place). `rows` nil: the read
  /// failed (the caller reads in place).
  @MainActor static func takeLibrary(for databaseURL: URL) -> (database: AppDatabase, rows: LibraryRows?)? {
    guard let pending, !libraryTaken else { return nil }
    libraryTaken = true
    waitForWork(pending)
    let results = pending.results
    defer {
      results.database = nil
      results.rows = nil
      releaseIfTaken()
    }
    guard pending.databaseURL.standardizedFileURL == databaseURL.standardizedFileURL else {
      results.database?.close()
      return nil
    }
    guard let database = results.database else { return nil }
    return (database, results.rows)
  }

  /// The default browser looked up early; once (nil: nothing started or already taken).
  @MainActor static func takeDefaultBrowser() -> DefaultBrowserApp? {
    guard let pending, !browserTaken else { return nil }
    browserTaken = true
    waitForWork(pending)
    defer { releaseIfTaken() }
    return pending.results.defaultBrowser
  }

  /// Waits for the work the first time either result is taken; it has finished for the second.
  @MainActor private static func waitForWork(_ pending: Pending) {
    guard !finished else { return }
    pending.work.wait()
    finished = true
  }

  /// The process's default malloc zone's name: the first registered zone, which `malloc` and `malloc_default_zone()` use.
  nonisolated static func defaultZoneName() -> String? {
    var addresses: UnsafeMutablePointer<vm_address_t>?
    var count: UInt32 = 0
    guard malloc_get_all_zones(mach_task_self_, nil, &addresses, &count) == KERN_SUCCESS, count > 0, let addresses,
          let zone = UnsafeMutablePointer<malloc_zone_t>(bitPattern: UInt(addresses[0])),
          let name = malloc_get_zone_name(zone) else { return nil }
    return String(cString: name)
  }

  /// Both taken: nothing is kept.
  @MainActor private static func releaseIfTaken() {
    if libraryTaken, browserTaken { pending = nil }
  }
}
