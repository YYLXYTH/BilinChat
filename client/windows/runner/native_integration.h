#ifndef RUNNER_NATIVE_INTEGRATION_H_
#define RUNNER_NATIVE_INTEGRATION_H_

#include <windows.h>

namespace flutter {
class BinaryMessenger;
}

// Initializes native tray icon, popup notification manager and the
// "bilinchat/platform" MethodChannel. Safe to call once per process.
void NativeIntegrationInit(HWND main_hwnd, flutter::BinaryMessenger* messenger);

// Handles native-specific messages on the Flutter top-level window.
// Returns true when the message has been fully handled (and sets *result).
bool NativeIntegrationHandleMessage(HWND hwnd, UINT message, WPARAM wparam,
                                    LPARAM lparam, LRESULT* result);

// Configures whether the app should stay hidden at startup (--autostart /
// --minimized). Must be called before the first frame is shown.
void NativeSetStartHidden(bool hidden);
bool NativeGetStartHidden();

// Restores and focuses the main window of an already-running instance
// (single-instance guard). Safe to call when no instance exists.
void NativeActivateExistingMainWindow();

#endif  // RUNNER_NATIVE_INTEGRATION_H_
