// Activity the message pump's bound follows (DewMessagePump.mm, DewPumpBound.h): input passing through
// -[DewEngineApplication sendEvent:], a shell motion starting or ending (+[DewBrowser setGhostMovesHeld:forWindow:]) and a page
// starting or stopping a load (Client::OnLoadingStateChange). For 2 s after, the pump keeps its 33 ms busy bound.
#pragma once

#ifdef __cplusplus
extern "C" {
#endif
/// One clock read and a relaxed store; any thread.
void DewPumpNoteActivity(void);
#ifdef __cplusplus
}
#endif
