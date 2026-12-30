// MinGW build shim for flutter_secure_storage_windows.
//
// The upstream plugin's C++ source (flutter_secure_storage_windows 3.1.2)
// depends on ATL (<atlstr.h>) which is only available with MSVC. The Dart side
// of that plugin already stores values itself (DPAPI + JSON file via win32 FFI)
// and only talks to the C++ plugin for legacy backward-compatibility lookups
// (`read`, `containsKey`, `readAll`, `delete`, `deleteAll`).
//
// For the MinGW build (see client/tool/build_windows_mingw.ps1) this shim
// registers a handler on the same channel that reports "no legacy entries",
// which is exactly what a fresh installation observes.
//
// In a regular MSVC build this file compiles to nothing, so the real plugin is
// used.
#ifdef BILINCHAT_MINGW_BUILD

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <string>

namespace {

void HandleSecureStorageCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = method_call.method_name();
  if (method == "containsKey") {
    result->Success(flutter::EncodableValue(false));
  } else if (method == "readAll") {
    result->Success(flutter::EncodableValue(flutter::EncodableMap()));
  } else {
    // read -> null, write/delete/deleteAll -> null
    result->Success(flutter::EncodableValue());
  }
}

}  // namespace

extern "C" void FlutterSecureStorageWindowsPluginRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  auto* plugin_registrar =
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar);
  if (!plugin_registrar) {
    return;
  }
  // Intentionally leaked: the channel must outlive this call so the Dart side
  // keeps a working handler for the whole process lifetime.
  auto* channel = new flutter::MethodChannel<flutter::EncodableValue>(
      plugin_registrar->messenger(),
      "plugins.it_nomads.com/flutter_secure_storage",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [](const auto& call, auto result) {
        HandleSecureStorageCall(call, std::move(result));
      });
}

#endif  // BILINCHAT_MINGW_BUILD
