// What a download was asked to do (cancel, pause, resume) before the engine can send it to Chrome: the download starts
// at OnBeforeDownload, where Dew already shows it (its row, Finder's bar on the file), but CEF hands over the callback
// that cancels, pauses and resumes it only with the first OnDownloadUpdated after that. An ask in between is kept and
// sent with that callback, so a cancel isn't lost and the download doesn't run on. Header-only, so the engine's unit
// tests run it without the framework (Tests/DewEngineTests/DownloadAsksTests.mm).
#pragma once

namespace dew {

enum class DownloadAsk { kNone, kCancel, kPause, kResume };

class DownloadAsks {
 public:
  /// Asked with no callback yet: kept. A cancel stays whatever comes after it; of pause and resume, the last one counts.
  void Ask(DownloadAsk ask) {
    if (ask == DownloadAsk::kCancel) {
      cancel_ = true;
    } else if (ask != DownloadAsk::kNone) {
      hold_ = ask;
    }
  }

  /// Something is kept.
  bool Pending() const { return cancel_ || hold_ != DownloadAsk::kNone; }

  /// The callback came: what to send with it, once (a cancel over a pause or resume). Nothing for a download that has
  /// already ended (completed, canceled or failed before its first update): there's nothing left to stop.
  DownloadAsk Take(bool in_progress) {
    const DownloadAsk ask = !in_progress ? DownloadAsk::kNone : cancel_ ? DownloadAsk::kCancel : hold_;
    cancel_ = false;
    hold_ = DownloadAsk::kNone;
    return ask;
  }

 private:
  bool cancel_ = false;
  DownloadAsk hold_ = DownloadAsk::kNone;
};

}  // namespace dew
