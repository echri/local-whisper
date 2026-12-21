#include <windows.h>
#include "rtc_base/platform_thread_types.h"

// Only thread IDs are needed by WebRTC logging in the desktop test runner.
webrtc::PlatformThreadId webrtc::CurrentThreadId() { return GetCurrentThreadId(); }
