#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <dwmapi.h>
#include <windows.h>

#include <cstdlib>
#include <cstdio>
#include <exception>
#include <string>
#include <utility>
#include <vector>

#include "flutter_window.h"
#include "native_integration.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  bool popup_mode = false;
  bool start_hidden = false;
  for (const auto& arg : command_line_arguments) {
    if (arg == "--notify-popup") {
      popup_mode = true;
      start_hidden = true;
    }
    if (arg == "--autostart" || arg == "--minimized") {
      start_hidden = true;
    }
  }

  // Single-instance guard: a second launch activates the running instance and
  // exits immediately without creating a duplicate tray icon. The separate
  // notification-popup process (--notify-popup) is exempt.
  HANDLE mutex_handle = nullptr;
  if (!popup_mode) {
    mutex_handle =
        ::CreateMutexW(nullptr, TRUE, L"Local\\ToneChatNativeClientMutex");
    if (::GetLastError() == ERROR_ALREADY_EXISTS) {
      HWND existing =
          ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"ToneChat");
      if (!existing) {
        existing = ::FindWindowW(nullptr, L"edgechat_client");
      }
      if (existing) {
        ::ShowWindow(existing, ::IsIconic(existing) ? SW_RESTORE : SW_SHOW);
        ::SetForegroundWindow(existing);
      }
      if (mutex_handle) {
        ::CloseHandle(mutex_handle);
      }
      return 0;
    }
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Diagnose native C++ exceptions at the exact throw point (SEH code).
  if (FILE* boot = fopen("cpp_throws.log", "a")) {
    fprintf(boot, "hook installing\n");
    fclose(boot);
  }
  ::AddVectoredExceptionHandler(1, [](EXCEPTION_POINTERS* ep) -> LONG {
    if (!ep || !ep->ExceptionRecord) return EXCEPTION_CONTINUE_SEARCH;
    static DWORD seen[24] = {0};
    static int seen_count = 0;
    const DWORD code = ep->ExceptionRecord->ExceptionCode;
    if (code == 0x40010006u || code == 0x406D1388u) {
      return EXCEPTION_CONTINUE_SEARCH;
    }
    for (int i = 0; i < seen_count; ++i) {
      if (seen[i] == code) return EXCEPTION_CONTINUE_SEARCH;
    }
    if (seen_count < 24) seen[seen_count++] = code;
    void* frames[48];
    USHORT count = CaptureStackBackTrace(0, 48, frames, nullptr);
    FILE* f = fopen("cpp_throws.log", "a");
    if (f) {
      const char* base = (const char*)GetModuleHandleW(nullptr);
      fprintf(f, "EXC code=%08x base=%p :", code, base);
      for (USHORT i = 0; i < count; ++i) {
        const char* p = (const char*)frames[i];
        ptrdiff_t off = p - base;
        if (off > 0 && off < 64 * 1024 * 1024) {
          fprintf(f, " %llx", (unsigned long long)off);
        }
      }
      fprintf(f, "\n");
      fclose(f);
    }
    return EXCEPTION_CONTINUE_SEARCH;
  });

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  NativeSetStartHidden(start_hidden);

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size = popup_mode ? Win32Window::Size(360, 112)
                                       : Win32Window::Size(1280, 720);
  const wchar_t* window_title = popup_mode ? L"ToneChatNotify" : L"ToneChat";
  if (!window.Create(window_title, origin, size)) {
    if (mutex_handle) {
      ::ReleaseMutex(mutex_handle);
      ::CloseHandle(mutex_handle);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);
  if (popup_mode) {
    // Flutter-rendered notification card: a real separate window that is not
    // shown in the taskbar, floating topmost at the bottom-right of the work
    // area. No custom GDI painting.
    HWND hwnd = window.GetHandle();
    ::SetWindowLongPtrW(hwnd, GWL_STYLE, WS_POPUP | WS_VISIBLE);
    ::SetWindowLongPtrW(hwnd, GWL_EXSTYLE,
                        WS_EX_TOOLWINDOW | WS_EX_TOPMOST);
    // Windows 11: rounded corners for the frameless notification window.
    const DWORD corner_pref = 2;  // DWMWCP_ROUND
    ::DwmSetWindowAttribute(hwnd, 33 /* DWMWA_WINDOW_CORNER_PREFERENCE */,
                            &corner_pref, sizeof(corner_pref));
    UINT dpi = 96;
    HDC screen_dc = ::GetDC(nullptr);
    if (screen_dc) {
      dpi = static_cast<UINT>(::GetDeviceCaps(screen_dc, LOGPIXELSX));
      ::ReleaseDC(nullptr, screen_dc);
    }
    if (!dpi) dpi = 96;
    int w = ::MulDiv(360, dpi, 96);
    int h = ::MulDiv(112, dpi, 96);
    RECT work = {0, 0, 0, 0};
    ::SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
    int x = work.right - w - ::MulDiv(16, dpi, 96);
    int y = work.bottom - h - ::MulDiv(16, dpi, 96);
    ::SetWindowPos(hwnd, HWND_TOPMOST, x, y, w, h,
                   SWP_NOACTIVATE | SWP_SHOWWINDOW | SWP_FRAMECHANGED);
    ::ShowWindow(hwnd, SW_SHOWNOACTIVATE);
    ::UpdateWindow(hwnd);
  } else if (start_hidden) {
    ::ShowWindow(window.GetHandle(), SW_HIDE);
  }

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  if (mutex_handle) {
    ::ReleaseMutex(mutex_handle);
    ::CloseHandle(mutex_handle);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
