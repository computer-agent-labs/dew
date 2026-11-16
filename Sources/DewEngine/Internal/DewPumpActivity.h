// Activity the message pump's bound follows (DewMessagePump.mm, DewPumpBound.h). For 2 s after, the pump keeps its 33 ms
// busy bound. Marked by:
// - input: -[DewEngineApplication sendEvent:], and the app's own sendEvent: before paths that return without calling super
//   (+[DewEngineApplication notePumpActivityForEvent:]);
// - a shell motion starting or ending (+[DewBrowser setGhostMovesHeld:forWindow:]);
// - a browser created (-[DewBrowser createWithURL:], Client::OnBeforePopup), a navigation started (load, back, forward,
//   reload; Client::OnBeforeBrowse for a main frame) and a load starting or stopping (Client::OnLoadingStateChange);
// - the app: a dew command and a link from another app (DewPumpNoteActivity in DewEngineApplication.h).
// The function is declared publicly in DewEngineApplication.h too, for the app.
#pragma once

#ifdef __cplusplus
extern "C" {
#endif
/// One clock read and a relaxed store; any thread.
void DewPumpNoteActivity(void);
#ifdef __cplusplus
}
#endif
