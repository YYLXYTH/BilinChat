#include "native_integration.h"

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <mmsystem.h>
#include <shellapi.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cwchar>
#include <memory>
#include <string>
#include <vector>

#include "resource.h"

#pragma comment(lib, "winmm.lib")
#pragma comment(lib, "shell32.lib")

namespace {

constexpr wchar_t kPopupClassName[] = L"BilinChatPopupWindowClass";
constexpr wchar_t kTrayTipDefault[] = L"BilinChat";
constexpr wchar_t kRunRegSubKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kRunRegValueName[] = L"BilinChat";

const UINT kMsgTrayIcon = WM_APP + 0x421;
const UINT kTrayIconId = 1;
const UINT_PTR kPopupTimerClose = 1;
const UINT_PTR kPopupTimerFade = 2;

const UINT kMenuToggleWindow = 1001;
const UINT kMenuToggleMute = 1002;
const UINT kMenuSettings = 1003;
const UINT kMenuQuit = 1004;

HWND g_main_hwnd = nullptr;
bool g_close_to_tray = true;
bool g_quitting = false;
bool g_tray_muted = false;
bool g_tray_added = false;
UINT g_taskbar_created_msg = 0;
bool g_start_hidden = false;
bool g_popup_process = false;
int g_last_badge_count = -1;
int64_t g_last_balloon_room_id = 0;
std::string g_last_balloon_kind = "public";
HICON g_base_icon = nullptr;
HICON g_badge_icon = nullptr;

NOTIFYICONDATAW g_nid = {};

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> g_channel;

HFONT g_font_title = nullptr;
HFONT g_font_body = nullptr;
HFONT g_font_avatar = nullptr;
HFONT g_font_small = nullptr;
bool g_fonts_ready = false;

std::wstring Utf8ToWide(const std::string& s) {
  if (s.empty()) {
    return std::wstring();
  }
  const int needed =
      MultiByteToWideChar(CP_UTF8, 0, s.c_str(), static_cast<int>(s.size()),
                          nullptr, 0);
  if (needed <= 0) {
    return std::wstring();
  }
  std::wstring out(static_cast<size_t>(needed), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.c_str(), static_cast<int>(s.size()),
                      &out[0], needed);
  return out;
}

void SafeCopyW(wchar_t* dst, size_t capacity, const std::wstring& src) {
  if (capacity == 0 || dst == nullptr) {
    return;
  }
  const size_t count = std::min(src.size(), capacity - 1);
  wmemcpy(dst, src.data(), count);
  dst[count] = L'\0';
}

const flutter::EncodableMap* AsMap(const flutter::EncodableValue* value) {
  if (value == nullptr) {
    return nullptr;
  }
  return std::get_if<flutter::EncodableMap>(value);
}

std::string GetStringArg(const flutter::EncodableMap* map,
                         const std::string& key, const std::string& def = "") {
  if (map == nullptr) {
    return def;
  }
  auto it = map->find(flutter::EncodableValue(key));
  if (it == map->end()) {
    return def;
  }
  if (auto p = std::get_if<std::string>(&it->second)) {
    return *p;
  }
  return def;
}

int64_t GetIntArg(const flutter::EncodableMap* map, const std::string& key,
                  int64_t def = 0) {
  if (map == nullptr) {
    return def;
  }
  auto it = map->find(flutter::EncodableValue(key));
  if (it == map->end()) {
    return def;
  }
  if (auto p = std::get_if<int32_t>(&it->second)) {
    return static_cast<int64_t>(*p);
  }
  if (auto p = std::get_if<int64_t>(&it->second)) {
    return *p;
  }
  if (auto p = std::get_if<double>(&it->second)) {
    return static_cast<int64_t>(*p);
  }
  return def;
}

bool GetBoolArg(const flutter::EncodableMap* map, const std::string& key,
                bool def = false) {
  if (map == nullptr) {
    return def;
  }
  auto it = map->find(flutter::EncodableValue(key));
  if (it == map->end()) {
    return def;
  }
  if (auto p = std::get_if<bool>(&it->second)) {
    return *p;
  }
  return def;
}

void InvokeDart(const std::string& method,
                const flutter::EncodableValue& arguments) {
  if (g_channel) {
    g_channel->InvokeMethod(
        method, std::make_unique<flutter::EncodableValue>(arguments));
  }
}

std::wstring GetExeDirectory() {
  wchar_t path[MAX_PATH] = {};
  const DWORD len = GetModuleFileNameW(nullptr, path, MAX_PATH);
  if (len == 0 || len >= MAX_PATH) {
    return std::wstring();
  }
  std::wstring full(path, len);
  const size_t pos = full.find_last_of(L"\\/");
  return pos == std::wstring::npos ? std::wstring() : full.substr(0, pos);
}

void PlayNotificationSound() {
  const std::wstring dir = GetExeDirectory();
  if (!dir.empty()) {
    const std::wstring wav =
        dir + L"\\data\\flutter_assets\\assets\\notification.wav";
    if (GetFileAttributesW(wav.c_str()) != INVALID_FILE_ATTRIBUTES) {
      if (PlaySoundW(wav.c_str(), nullptr,
                     SND_FILENAME | SND_ASYNC | SND_NODEFAULT)) {
        return;
      }
    }
  }
  PlaySoundW(L"SystemAsterisk", nullptr, SND_ALIAS | SND_ASYNC | SND_NODEFAULT);
}

int SystemDpi() {
  HDC dc = GetDC(nullptr);
  if (!dc) {
    return 96;
  }
  const int dpi = GetDeviceCaps(dc, LOGPIXELSX);
  ReleaseDC(nullptr, dc);
  return dpi > 0 ? dpi : 96;
}

int ScalePx(int value) {
  return MulDiv(value, SystemDpi(), 96);
}

void ShowAndActivateWindow(HWND hwnd) {
  if (!hwnd || !IsWindow(hwnd)) {
    return;
  }
  if (IsIconic(hwnd)) {
    ShowWindow(hwnd, SW_RESTORE);
  }
  ShowWindow(hwnd, SW_SHOW);
  // A process that was hidden in the tray is usually not allowed to steal the
  // foreground directly (foreground lock). Attach to the foreground thread
  // for the duration of SetForegroundWindow and fall back to the topmost
  // toggle trick so restoring from the tray always brings the window forward.
  HWND foreground = GetForegroundWindow();
  DWORD foreground_thread =
      foreground ? GetWindowThreadProcessId(foreground, nullptr) : 0;
  DWORD self_thread = GetCurrentThreadId();
  bool attached = false;
  if (foreground_thread != 0 && foreground_thread != self_thread) {
    attached = AttachThreadInput(self_thread, foreground_thread, TRUE) != FALSE;
  }
  BringWindowToTop(hwnd);
  if (!SetForegroundWindow(hwnd)) {
    SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
    SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
    SetForegroundWindow(hwnd);
  }
  if (attached) {
    AttachThreadInput(self_thread, foreground_thread, FALSE);
  }
  SetActiveWindow(hwnd);
}

void ShowAndActivateMainWindow() { ShowAndActivateWindow(g_main_hwnd); }

void ToggleMainWindowVisibility() {
  if (!g_main_hwnd) {
    return;
  }
  if (IsWindowVisible(g_main_hwnd) && !IsIconic(g_main_hwnd)) {
    ShowWindow(g_main_hwnd, SW_HIDE);
    InvokeDart("windowHidden", flutter::EncodableValue(flutter::EncodableMap{}));
  } else {
    ShowAndActivateMainWindow();
  }
}

// ---------------------------------------------------------------------------
// Tray icon
// ---------------------------------------------------------------------------

HICON CreateBadgeIcon(int unread_count) {
  const int size = std::max(32, GetSystemMetrics(SM_CXICON));
  HDC screen_dc = GetDC(nullptr);
  if (!screen_dc) {
    return nullptr;
  }
  HDC mem_dc = CreateCompatibleDC(screen_dc);

  BITMAPINFO bmi = {};
  bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bmi.bmiHeader.biWidth = size;
  bmi.bmiHeader.biHeight = -size;
  bmi.bmiHeader.biPlanes = 1;
  bmi.bmiHeader.biBitCount = 32;
  bmi.bmiHeader.biCompression = BI_RGB;
  void* pixels = nullptr;
  HBITMAP bmp = CreateDIBSection(mem_dc, &bmi, DIB_RGB_COLORS, &pixels, nullptr, 0);
  HBITMAP old_bmp =
      bmp ? static_cast<HBITMAP>(SelectObject(mem_dc, bmp)) : nullptr;

  uint32_t* px = static_cast<uint32_t*>(pixels);
  const size_t total_px = static_cast<size_t>(size) * static_cast<size_t>(size);
  if (px) {
    // #3366f0 -> BGRA little-endian.
    const uint32_t blue = 0xFFF06633u;
    for (size_t i = 0; i < total_px; ++i) {
      px[i] = blue;
    }
  }

  HFONT font = CreateFontW(-static_cast<int>(size * 0.58), 0, 0, 0, FW_BOLD, FALSE,
                           FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                           CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                           DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
  HFONT old_font =
      font ? static_cast<HFONT>(SelectObject(mem_dc, font)) : nullptr;
  SetBkMode(mem_dc, TRANSPARENT);
  SetTextColor(mem_dc, RGB(255, 255, 255));
  RECT text_rc = {0, 0, static_cast<LONG>(size * 0.62), size};
  DrawTextW(mem_dc, L"E", -1, &text_rc,
            DT_CENTER | DT_VCENTER | DT_SINGLELINE);
  if (old_font) {
    SelectObject(mem_dc, old_font);
  }
  if (font) {
    DeleteObject(font);
  }

  // Red unread badge circle at bottom-right.
  HBRUSH badge_brush = CreateSolidBrush(RGB(0xef, 0x44, 0x44));
  HPEN badge_pen = CreatePen(PS_SOLID, std::max(1, size / 24), RGB(255, 255, 255));
  HBRUSH old_brush =
      static_cast<HBRUSH>(SelectObject(mem_dc, badge_brush));
  HPEN old_pen = static_cast<HPEN>(SelectObject(mem_dc, badge_pen));
  const int pad = size / 16;
  Ellipse(mem_dc, size / 2 - pad / 2, size / 2 - pad / 2,
          size - pad / 2, size - pad / 2);
  SelectObject(mem_dc, old_brush);
  SelectObject(mem_dc, old_pen);
  DeleteObject(badge_brush);
  DeleteObject(badge_pen);

  // Force alpha opaque for every pixel so CreateIconIndirect never treats it
  // as fully transparent.
  if (px) {
    for (size_t i = 0; i < total_px; ++i) {
      px[i] |= 0xFF000000u;
    }
  }

  const size_t mask_bytes =
      static_cast<size_t>(((size + 15) / 16) * 2) * static_cast<size_t>(size);
  std::vector<uint8_t> mask_bits(mask_bytes, 0);
  HBITMAP mask_bmp =
      CreateBitmap(size, size, 1, 1, mask_bits.empty() ? nullptr : mask_bits.data());

  ICONINFO icon_info = {};
  icon_info.fIcon = TRUE;
  icon_info.hbmColor = bmp;
  icon_info.hbmMask = mask_bmp;
  HICON result_icon = CreateIconIndirect(&icon_info);

  if (mask_bmp) {
    DeleteObject(mask_bmp);
  }
  if (old_bmp && bmp) {
    SelectObject(mem_dc, old_bmp);
  }
  if (bmp) {
    DeleteObject(bmp);
  }
  DeleteDC(mem_dc);
  ReleaseDC(nullptr, screen_dc);
  (void)unread_count;
  return result_icon;
}

void EnsureTrayIcon(const std::wstring& tooltip) {
  if (!g_main_hwnd) {
    return;
  }
  if (!g_nid.hWnd) {
    g_nid.cbSize = sizeof(NOTIFYICONDATAW);
    g_nid.hWnd = g_main_hwnd;
    g_nid.uID = kTrayIconId;
    g_nid.uCallbackMessage = kMsgTrayIcon;
  }
  g_nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  if (!g_nid.hIcon) {
    if (!g_base_icon) {
      g_base_icon =
          static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr),
                                        MAKEINTRESOURCEW(IDI_APP_ICON),
                                        IMAGE_ICON, 0, 0, LR_DEFAULTSIZE));
    }
    g_nid.hIcon = g_base_icon;
  }
  SafeCopyW(g_nid.szTip, sizeof(g_nid.szTip) / sizeof(g_nid.szTip[0]),
            tooltip.empty() ? std::wstring(kTrayTipDefault) : tooltip);

  if (!g_tray_added) {
    if (Shell_NotifyIconW(NIM_ADD, &g_nid)) {
      g_tray_added = true;
    }
  } else {
    Shell_NotifyIconW(NIM_MODIFY, &g_nid);
  }
}

void UpdateTrayBadge(int unread_count, const std::wstring& tooltip,
                     const std::wstring& window_title) {
  if (unread_count > 0) {
    if (g_badge_icon) {
      DestroyIcon(g_badge_icon);
      g_badge_icon = nullptr;
    }
    g_badge_icon = CreateBadgeIcon(unread_count);
    if (g_badge_icon) {
      g_nid.hIcon = g_badge_icon;
    }
  } else if (g_base_icon) {
    g_nid.hIcon = g_base_icon;
  }
  g_nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  SafeCopyW(g_nid.szTip, sizeof(g_nid.szTip) / sizeof(g_nid.szTip[0]),
            tooltip.empty() ? std::wstring(kTrayTipDefault) : tooltip);
  if (g_tray_added) {
    Shell_NotifyIconW(NIM_MODIFY, &g_nid);
  } else {
    EnsureTrayIcon(tooltip);
  }
  g_last_badge_count = unread_count;

  if (g_main_hwnd && !window_title.empty()) {
    SetWindowTextW(g_main_hwnd, window_title.c_str());
  }
}

void RemoveTrayIcon() {
  if (g_tray_added) {
    Shell_NotifyIconW(NIM_DELETE, &g_nid);
    g_tray_added = false;
  }
}

void ShowBalloonNotification(const std::wstring& title,
                             const std::wstring& body) {
  EnsureTrayIcon(L"BilinChat");
  NOTIFYICONDATAW info = g_nid;
  info.cbSize = sizeof(NOTIFYICONDATAW);
  info.uFlags = NIF_INFO | NIF_TIP | NIF_ICON | NIF_MESSAGE;
  SafeCopyW(info.szInfoTitle, sizeof(info.szInfoTitle) / sizeof(wchar_t), title);
  SafeCopyW(info.szInfo, sizeof(info.szInfo) / sizeof(wchar_t), body);
  info.dwInfoFlags = NIIF_INFO | NIIF_NOSOUND;
  info.uTimeout = 5000;
  Shell_NotifyIconW(NIM_MODIFY, &info);
}

// ---------------------------------------------------------------------------
// QQ-style popup notifications
// ---------------------------------------------------------------------------

struct PopupCard {
  HWND hwnd = nullptr;
  int64_t room_id = 0;
  std::string kind = "public";
  std::wstring title;
  std::wstring body;
  int count = 1;
  int fade_step = 0;
  bool tracking_mouse = false;
};

std::vector<PopupCard*> g_cards;

// QQ-style notification fonts use the same Segoe UI stack as the Flutter UI.
void EnsurePopupFonts() {
  if (g_fonts_ready) {
    return;
  }
  g_fonts_ready = true;
  const int dpi = SystemDpi();
  // QQ-style notification fonts: bold white title, normal light-gray body,
  // bold avatar initial, normal small app label.
  g_font_title =
      CreateFontW(-MulDiv(12, dpi, 72), 0, 0, 0, FW_BOLD, FALSE, FALSE, FALSE,
                  DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                  CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_SWISS,
                  L"Segoe UI");
  g_font_body =
      CreateFontW(-MulDiv(10, dpi, 72), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
                  DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                  CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_SWISS,
                  L"Segoe UI");
  g_font_avatar =
      CreateFontW(-MulDiv(18, dpi, 72), 0, 0, 0, FW_BOLD, FALSE, FALSE, FALSE,
                  DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                  CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_SWISS,
                  L"Segoe UI");
  g_font_small =
      CreateFontW(-MulDiv(9, dpi, 72), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
                  DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                  CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_SWISS,
                  L"Segoe UI");
}

RECT GetPopupCloseRect(int width) {
  RECT r = {width - ScalePx(38), ScalePx(2), width - ScalePx(2), ScalePx(34)};
  return r;
}

void LayoutPopups() {
  if (g_cards.empty()) {
    return;
  }
  POINT cursor_pt = {0, 0};
  GetCursorPos(&cursor_pt);
  HMONITOR monitor =
      MonitorFromPoint(cursor_pt, MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi = {};
  mi.cbSize = sizeof(MONITORINFO);
  if (!GetMonitorInfoW(monitor, &mi)) {
    return;
  }
  const int card_w = ScalePx(360);
  const int card_h = ScalePx(104);
  const int margin = ScalePx(14);
  const int gap = ScalePx(10);

  int y = static_cast<int>(mi.rcWork.bottom) - margin - card_h;
  for (auto it = g_cards.rbegin(); it != g_cards.rend(); ++it) {
    PopupCard* card = *it;
    if (!card || !card->hwnd || !IsWindow(card->hwnd)) {
      continue;
    }
    SetWindowPos(card->hwnd, HWND_TOPMOST,
                 static_cast<int>(mi.rcWork.right) - margin - card_w, y, card_w,
                 card_h, SWP_NOACTIVATE | SWP_SHOWWINDOW);
    y -= (card_h + gap);
  }
}

void PaintPopup(HWND hwnd, PopupCard* card) {
  PAINTSTRUCT ps;
  HDC hdc = BeginPaint(hwnd, &ps);
  if (!hdc) {
    return;
  }
  RECT rc_client = {0};
  GetClientRect(hwnd, &rc_client);
  const int w = rc_client.right - rc_client.left;
  const int h = rc_client.bottom - rc_client.top;

  HDC mem_dc = CreateCompatibleDC(hdc);
  HBITMAP bmp = CreateCompatibleBitmap(hdc, w, h);
  HBITMAP old_bmp = static_cast<HBITMAP>(SelectObject(mem_dc, bmp));

  // QQ desktop notification style: solid flat dark card (#2B2B2B), no accent
  // bar / gradient / blur.
  HBRUSH bg_brush = CreateSolidBrush(RGB(0x2b, 0x2b, 0x2b));
  FillRect(mem_dc, &rc_client, bg_brush);
  DeleteObject(bg_brush);
  SetBkMode(mem_dc, TRANSPARENT);

  // Top bar: real app icon + "BilinChat" label (like the QQ header row).
  const int bar_icon = ScalePx(16);
  const int bar_x = ScalePx(16);
  const int bar_y = ScalePx(11);
  HICON popup_icon = g_base_icon;
  if (!popup_icon) {
    popup_icon = static_cast<HICON>(LoadImageW(
        GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON),
        IMAGE_ICON, bar_icon, bar_icon, LR_DEFAULTCOLOR));
  }
  if (popup_icon) {
    DrawIconEx(mem_dc, bar_x, bar_y, popup_icon, bar_icon, bar_icon, 0,
               nullptr, DI_NORMAL);
  } else {
    HBRUSH app_brush = CreateSolidBrush(RGB(0x33, 0x66, 0xf0));
    HBRUSH fb_old_brush = static_cast<HBRUSH>(SelectObject(mem_dc, app_brush));
    HPEN app_pen = CreatePen(PS_SOLID, 1, RGB(0x33, 0x66, 0xf0));
    HPEN fb_old_pen = static_cast<HPEN>(SelectObject(mem_dc, app_pen));
    RoundRect(mem_dc, bar_x, bar_y, bar_x + bar_icon, bar_y + bar_icon,
              ScalePx(4), ScalePx(4));
    SelectObject(mem_dc, fb_old_brush);
    SelectObject(mem_dc, fb_old_pen);
    DeleteObject(app_pen);
    DeleteObject(app_brush);
  }
  HBRUSH old_brush = nullptr;
  HPEN old_pen = nullptr;

  if (g_font_small) {
    SelectObject(mem_dc, g_font_small);
  }
  SetTextColor(mem_dc, RGB(0xb9, 0xbd, 0xc6));
  RECT app_rc = {bar_x + bar_icon + ScalePx(6), ScalePx(6),
                 bar_x + bar_icon + ScalePx(120), ScalePx(32)};
  DrawTextW(mem_dc, L"BilinChat", -1, &app_rc,
            DT_LEFT | DT_VCENTER | DT_SINGLELINE);

  // Close "×" at top-right.
  if (g_font_title) {
    SelectObject(mem_dc, g_font_title);
  }
  SetTextColor(mem_dc, RGB(0xc8, 0xcc, 0xd4));
  RECT close_rc = GetPopupCloseRect(w);
  DrawTextW(mem_dc, L"\u00d7", -1, &close_rc,
            DT_CENTER | DT_VCENTER | DT_SINGLELINE);

  // Round avatar with deterministic solid color derived from title.
  const int avatar_left = ScalePx(16);
  const int avatar_top = ScalePx(38);
  const int avatar_size = ScalePx(48);
  static const COLORREF kAvatarPalette[6] = {
      RGB(0x33, 0x66, 0xf0), RGB(0x0f, 0x8a, 0x76), RGB(0x67, 0x43, 0xd4),
      RGB(0xad, 0x68, 0x08), RGB(0xcc, 0x3a, 0x59), RGB(0x22, 0x86, 0x4a)};
  const std::wstring title_text = card ? card->title : L"";
  size_t hash = 0;
  for (wchar_t ch : title_text) {
    hash = hash * 31 + static_cast<size_t>(ch);
  }
  const COLORREF avatar_color = kAvatarPalette[hash % 6];
  HBRUSH avatar_brush = CreateSolidBrush(avatar_color);
  HPEN avatar_pen = CreatePen(PS_SOLID, 1, avatar_color);
  old_brush = static_cast<HBRUSH>(SelectObject(mem_dc, avatar_brush));
  old_pen = static_cast<HPEN>(SelectObject(mem_dc, avatar_pen));
  Ellipse(mem_dc, avatar_left, avatar_top, avatar_left + avatar_size,
          avatar_top + avatar_size);
  SelectObject(mem_dc, old_brush);
  SelectObject(mem_dc, old_pen);
  DeleteObject(avatar_pen);
  DeleteObject(avatar_brush);

  if (g_font_avatar) {
    SelectObject(mem_dc, g_font_avatar);
  }
  SetTextColor(mem_dc, RGB(255, 255, 255));
  std::wstring letter = L"E";
  if (!title_text.empty()) {
    letter = title_text.substr(0, 1);
  }
  RECT avatar_rc = {avatar_left, avatar_top, avatar_left + avatar_size,
                    avatar_top + avatar_size};
  DrawTextW(mem_dc, letter.c_str(), -1, &avatar_rc,
            DT_CENTER | DT_VCENTER | DT_SINGLELINE);

  // Title (bold white) + single-line body with ellipsis (light gray).
  const int text_left = ScalePx(76);
  const int text_right = w - ScalePx(14);
  if (g_font_title) {
    SelectObject(mem_dc, g_font_title);
  }
  SetTextColor(mem_dc, RGB(0xff, 0xff, 0xff));
  RECT title_rc = {text_left, ScalePx(32), text_right, ScalePx(58)};
  std::wstring title_show = title_text;
  if (card && card->count > 1) {
    title_show += L" (" + std::to_wstring(card->count) + L")";
  }
  DrawTextW(mem_dc, title_show.c_str(), -1, &title_rc,
            DT_LEFT | DT_SINGLELINE | DT_END_ELLIPSIS | DT_VCENTER);

  if (g_font_body) {
    SelectObject(mem_dc, g_font_body);
  }
  SetTextColor(mem_dc, RGB(0xd0, 0xd3, 0xd9));
  RECT body_rc = {text_left, ScalePx(60), text_right, ScalePx(86)};
  std::wstring body_text = card ? card->body : L"";
  DrawTextW(mem_dc, body_text.c_str(), -1, &body_rc,
            DT_LEFT | DT_SINGLELINE | DT_END_ELLIPSIS | DT_VCENTER);

  // Merged count hint at bottom-right when the same room updates the card.
  if (card && card->count > 1) {
    if (g_font_small) {
      SelectObject(mem_dc, g_font_small);
    }
    SetTextColor(mem_dc, RGB(0x8a, 0x8f, 0x98));
    RECT count_rc = {w - ScalePx(54), ScalePx(78), w - ScalePx(14),
                     ScalePx(98)};
    std::wstring count_text = L"x" + std::to_wstring(card->count);
    DrawTextW(mem_dc, count_text.c_str(), -1, &count_rc,
              DT_RIGHT | DT_SINGLELINE | DT_VCENTER);
  }

  BitBlt(hdc, 0, 0, w, h, mem_dc, 0, 0, SRCCOPY);
  SelectObject(mem_dc, old_bmp);
  DeleteObject(bmp);
  DeleteDC(mem_dc);
  EndPaint(hwnd, &ps);
}

LRESULT CALLBACK PopupWndProc(HWND hwnd, UINT message, WPARAM wparam,
                              LPARAM lparam) {
  switch (message) {
    case WM_NCCREATE: {
      auto cs = reinterpret_cast<CREATESTRUCTW*>(lparam);
      SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
      break;
    }
    case WM_ERASEBKGND:
      return 1;
    case WM_PAINT: {
      auto card = reinterpret_cast<PopupCard*>(
          GetWindowLongPtrW(hwnd, GWLP_USERDATA));
      PaintPopup(hwnd, card);
      return 0;
    }
    case WM_MOUSEMOVE: {
      auto card = reinterpret_cast<PopupCard*>(
          GetWindowLongPtrW(hwnd, GWLP_USERDATA));
      if (card && !card->tracking_mouse) {
        TRACKMOUSEEVENT tme = {};
        tme.cbSize = sizeof(TRACKMOUSEEVENT);
        tme.dwFlags = TME_LEAVE;
        tme.hwndTrack = hwnd;
        if (TrackMouseEvent(&tme)) {
          card->tracking_mouse = true;
          KillTimer(hwnd, kPopupTimerClose);
        }
      }
      return 0;
    }
    case WM_MOUSELEAVE: {
      auto card = reinterpret_cast<PopupCard*>(
          GetWindowLongPtrW(hwnd, GWLP_USERDATA));
      if (card) {
        card->tracking_mouse = false;
      }
      SetTimer(hwnd, kPopupTimerClose, 4500, nullptr);
      return 0;
    }
    case WM_TIMER:
      if (wparam == kPopupTimerClose) {
        DestroyWindow(hwnd);
        return 0;
      }
      if (wparam == kPopupTimerFade) {
        auto card = reinterpret_cast<PopupCard*>(
            GetWindowLongPtrW(hwnd, GWLP_USERDATA));
        if (card) {
          card->fade_step = std::min(12, card->fade_step + 1);
          const int step = card->fade_step;
          const int alpha = (255 * step * step) / (12 * 12);
          SetLayeredWindowAttributes(
              hwnd, 0, static_cast<BYTE>(std::min(255, alpha)), LWA_ALPHA);
          if (step >= 12) {
            KillTimer(hwnd, kPopupTimerFade);
          }
        } else {
          KillTimer(hwnd, kPopupTimerFade);
        }
        return 0;
      }
      break;
    case WM_LBUTTONDOWN: {
      RECT rc_client = {0};
      GetClientRect(hwnd, &rc_client);
      const int width = rc_client.right - rc_client.left;
      const int x = GET_X_LPARAM(lparam);
      const int y = GET_Y_LPARAM(lparam);
      const RECT close_rc = GetPopupCloseRect(width);
      if (x >= close_rc.left && x <= close_rc.right && y >= close_rc.top &&
          y <= close_rc.bottom) {
        DestroyWindow(hwnd);
        return 0;
      }

      auto card = reinterpret_cast<PopupCard*>(
          GetWindowLongPtrW(hwnd, GWLP_USERDATA));
      if (card) {
        const int64_t room_id = card->room_id;
        const std::string kind = card->kind;
        DestroyWindow(hwnd);
        ShowAndActivateMainWindow();
        flutter::EncodableMap args;
        args[flutter::EncodableValue("roomId")] =
            flutter::EncodableValue(static_cast<int32_t>(room_id));
        args[flutter::EncodableValue("kind")] =
            flutter::EncodableValue(kind);
        InvokeDart("popupTap", flutter::EncodableValue(args));
      } else {
        ShowAndActivateMainWindow();
      }
      return 0;
    }
    case WM_NCDESTROY: {
      KillTimer(hwnd, kPopupTimerClose);
      KillTimer(hwnd, kPopupTimerFade);
      auto card = reinterpret_cast<PopupCard*>(
          GetWindowLongPtrW(hwnd, GWLP_USERDATA));
      SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
      auto it = std::find(g_cards.begin(), g_cards.end(), card);
      if (it != g_cards.end()) {
        g_cards.erase(it);
      }
      delete card;
      if (!g_quitting) {
        LayoutPopups();
      }
      return 0;
    }
    default:
      break;
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}

void EnsurePopupWindowClass() {
  WNDCLASSEXW wc = {};
  wc.cbSize = sizeof(WNDCLASSEXW);
  wc.style = CS_HREDRAW | CS_VREDRAW;
  wc.lpfnWndProc = &PopupWndProc;
  wc.hInstance = GetModuleHandleW(nullptr);
  wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
  wc.hbrBackground = nullptr;
  wc.lpszClassName = kPopupClassName;
  if (!RegisterClassExW(&wc)) {
    // ERROR_CLASS_ALREADY_EXISTS is fine.
  }
}

std::string Base64EncodeBytes(const std::string& input) {
  static const char kTable[] =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
  out.reserve(((input.size() + 2) / 3) * 4);
  size_t i = 0;
  while (i + 2 < input.size()) {
    const unsigned int n = (static_cast<unsigned char>(input[i]) << 16) |
                           (static_cast<unsigned char>(input[i + 1]) << 8) |
                           static_cast<unsigned char>(input[i + 2]);
    out.push_back(kTable[(n >> 18) & 63]);
    out.push_back(kTable[(n >> 12) & 63]);
    out.push_back(kTable[(n >> 6) & 63]);
    out.push_back(kTable[n & 63]);
    i += 3;
  }
  if (i < input.size()) {
    unsigned int n = static_cast<unsigned char>(input[i]) << 16;
    if (i + 1 < input.size()) {
      n |= static_cast<unsigned char>(input[i + 1]) << 8;
    }
    out.push_back(kTable[(n >> 18) & 63]);
    out.push_back(kTable[(n >> 12) & 63]);
    out.push_back(i + 1 < input.size() ? kTable[(n >> 6) & 63] : '=');
    out.push_back('=');
  }
  return out;
}

std::string WideToUtf8(const std::wstring& text) {
  if (text.empty()) return std::string();
  const int size = ::WideCharToMultiByte(CP_UTF8, 0, text.data(),
                                         static_cast<int>(text.size()), nullptr,
                                         0, nullptr, nullptr);
  if (size <= 0) return std::string();
  std::string out(static_cast<size_t>(size), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                        out.data(), size, nullptr, nullptr);
  return out;
}

// The client notification is a real, separate Flutter-rendered window that is
// hidden from the taskbar (WS_EX_TOOLWINDOW) instead of a GDI-painted card.
// Each popup runs in its own lightweight process of the same executable.
void SpawnPopupWindow(int64_t room_id, const std::string& kind,
                      const std::wstring& title, const std::wstring& body) {
  wchar_t exe[MAX_PATH * 2] = {};
  const DWORD len = ::GetModuleFileNameW(nullptr, exe, MAX_PATH * 2);
  if (len == 0 || len >= MAX_PATH * 2) return;
  const std::string title_b64 = Base64EncodeBytes(WideToUtf8(title));
  const std::string body_b64 = Base64EncodeBytes(WideToUtf8(body));
  std::wstring cmd = L"\"";
  cmd += exe;
  cmd += L"\" --notify-popup ";
  cmd += std::to_wstring(room_id);
  cmd += L" ";
  cmd += Utf8ToWide(kind);
  cmd += L" ";
  cmd += Utf8ToWide(title_b64);
  cmd += L" ";
  cmd += Utf8ToWide(body_b64);
  STARTUPINFOW si = {};
  si.cb = sizeof(si);
  PROCESS_INFORMATION pi = {};
  std::vector<wchar_t> mutable_cmd(cmd.begin(), cmd.end());
  mutable_cmd.push_back(L'\0');
  if (::CreateProcessW(nullptr, mutable_cmd.data(), nullptr, nullptr, FALSE,
                       0, nullptr, nullptr, &si, &pi)) {
    ::CloseHandle(pi.hThread);
    ::CloseHandle(pi.hProcess);
  }
}

void WritePendingPopupTarget(int64_t room_id, const std::string& kind) {
  wchar_t temp[MAX_PATH * 2] = {};
  const DWORD len = ::GetTempPathW(MAX_PATH * 2, temp);
  if (!len) return;
  std::wstring path = temp;
  if (!path.empty() && path.back() != L'\\') path += L"\\";
  path += L"bilinchat_popup_target.txt";
  const std::string content = kind + ":" + std::to_string(room_id);
  HANDLE file = ::CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr,
                              CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return;
  DWORD written = 0;
  ::WriteFile(file, content.data(), static_cast<DWORD>(content.size()),
              &written, nullptr);
  ::CloseHandle(file);
}

bool ConsumePendingPopupTarget(int64_t* room_id, std::string* kind) {
  if (!room_id || !kind) return false;
  wchar_t temp[MAX_PATH * 2] = {};
  const DWORD len = ::GetTempPathW(MAX_PATH * 2, temp);
  if (!len) return false;
  std::wstring path = temp;
  if (!path.empty() && path.back() != L'\\') path += L"\\";
  path += L"bilinchat_popup_target.txt";
  HANDLE file = ::CreateFileW(
      path.c_str(), GENERIC_READ,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
      OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return false;
  char buffer[128] = {};
  DWORD read = 0;
  const BOOL ok = ::ReadFile(file, buffer, sizeof(buffer) - 1, &read, nullptr);
  ::CloseHandle(file);
  ::DeleteFileW(path.c_str());
  if (!ok || read == 0) return false;
  std::string content(buffer, read);
  while (!content.empty() &&
         (content.back() == '\n' || content.back() == '\r' ||
          content.back() == ' ')) {
    content.pop_back();
  }
  const size_t sep = content.find(':');
  if (sep == std::string::npos) return false;
  *kind = content.substr(0, sep);
  if (kind->empty()) *kind = "public";
  const std::string id_text = content.substr(sep + 1);
  char* end = nullptr;
  const long long id = std::strtoll(id_text.c_str(), &end, 10);
  if (end == id_text.c_str() || id <= 0) return false;
  *room_id = static_cast<int64_t>(id);
  return true;
}

std::wstring GetCurrentExecutablePath() {
  std::wstring path(MAX_PATH * 2, L'\0');
  for (;;) {
    const DWORD len = ::GetModuleFileNameW(
        nullptr, path.data(), static_cast<DWORD>(path.size()));
    if (len == 0) return std::wstring();
    if (len < path.size()) {
      path.resize(len);
      return path;
    }
    if (path.size() >= 32768) return std::wstring();
    path.resize(path.size() * 2);
  }
}

bool GetProcessExecutablePath(DWORD pid, std::wstring* path) {
  if (!path || pid == 0) return false;
  HANDLE process = ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!process) return false;
  std::wstring buffer(MAX_PATH * 2, L'\0');
  for (;;) {
    DWORD size = static_cast<DWORD>(buffer.size());
    if (::QueryFullProcessImageNameW(process, 0, buffer.data(), &size)) {
      buffer.resize(size);
      ::CloseHandle(process);
      *path = buffer;
      return !path->empty();
    }
    if (::GetLastError() != ERROR_INSUFFICIENT_BUFFER ||
        buffer.size() >= 32768) {
      break;
    }
    buffer.resize(buffer.size() * 2);
  }
  ::CloseHandle(process);
  return false;
}

struct FindMainWindowState {
  DWORD self_pid = 0;
  std::wstring self_exe;
  HWND best = nullptr;
  long long best_area = -1;
};

BOOL CALLBACK FindMainWindowProc(HWND hwnd, LPARAM lparam) {
  auto* state = reinterpret_cast<FindMainWindowState*>(lparam);
  DWORD pid = 0;
  ::GetWindowThreadProcessId(hwnd, &pid);
  if (state->self_pid != 0 && pid == state->self_pid) return TRUE;
  // Only consider windows from the same executable image (another instance of
  // this app), never another Flutter app using the shared runner class.
  std::wstring exe;
  if (state->self_exe.empty() || !GetProcessExecutablePath(pid, &exe)) {
    return TRUE;
  }
  if (::CompareStringOrdinal(exe.c_str(), -1, state->self_exe.c_str(), -1,
                             TRUE) != CSTR_EQUAL) {
    return TRUE;
  }
  wchar_t cls[128] = {};
  ::GetClassNameW(hwnd, cls, 128);
  if (wcscmp(cls, L"FLUTTER_RUNNER_WIN32_WINDOW") != 0) return TRUE;
  // Skip notification-popup processes (they use the same runner class but are
  // tool windows titled "BilinChatNotify").
  if (::GetWindowLongPtrW(hwnd, GWL_EXSTYLE) & WS_EX_TOOLWINDOW) return TRUE;
  wchar_t title[128] = {};
  if (::GetWindowTextW(hwnd, title, 128) > 0 &&
      wcscmp(title, L"BilinChatNotify") == 0) {
    return TRUE;
  }
  RECT rc = {};
  ::GetWindowRect(hwnd, &rc);
  const long long area =
      static_cast<long long>(rc.right - rc.left) * (rc.bottom - rc.top);
  if (area > state->best_area) {
    state->best_area = area;
    state->best = hwnd;
  }
  return TRUE;
}

void ActivateMainWindowFromPopup() {
  FindMainWindowState state;
  state.self_pid = ::GetCurrentProcessId();
  state.self_exe = GetCurrentExecutablePath();
  ::EnumWindows(&FindMainWindowProc, reinterpret_cast<LPARAM>(&state));
  if (!state.best) return;
  ::ShowWindow(state.best, ::IsIconic(state.best) ? SW_RESTORE : SW_SHOW);
  ::SetForegroundWindow(state.best);
}

void ShowQqPopup(int64_t room_id, const std::string& kind,
                 const std::wstring& title, const std::wstring& body) {
  EnsurePopupWindowClass();
  EnsurePopupFonts();

  for (PopupCard* card : g_cards) {
    if (card && card->room_id == room_id && IsWindow(card->hwnd)) {
      card->title = title;
      card->body = body;
      card->kind = kind;
      card->count += 1;
      SetTimer(card->hwnd, kPopupTimerClose, 4500, nullptr);
      InvalidateRect(card->hwnd, nullptr, TRUE);
      LayoutPopups();
      return;
    }
  }

  auto* card = new PopupCard();
  card->room_id = room_id;
  card->kind = kind;
  card->title = title;
  card->body = body;

  DWORD ex_style =
      WS_EX_TOPMOST | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW;
  HWND hwnd = CreateWindowExW(
      ex_style, kPopupClassName, L"BilinChat", WS_POPUP, 0, 0, ScalePx(360),
      ScalePx(104), nullptr, nullptr, GetModuleHandleW(nullptr), card);
  if (!hwnd) {
    delete card;
    return;
  }
  // Flat dark rounded card like QQ desktop notification (solid fill, no blur).
  HRGN card_rgn = CreateRoundRectRgn(0, 0, ScalePx(360) + 1, ScalePx(104) + 1,
                                     ScalePx(12), ScalePx(12));
  if (card_rgn) {
    SetWindowRgn(hwnd, card_rgn, TRUE);
  }
  SetWindowLongW(hwnd, GWL_EXSTYLE,
                 GetWindowLongW(hwnd, GWL_EXSTYLE) | WS_EX_LAYERED);
  SetLayeredWindowAttributes(hwnd, 0, 0, LWA_ALPHA);
  card->hwnd = hwnd;
  g_cards.push_back(card);
  SetTimer(hwnd, kPopupTimerClose, 4500, nullptr);

  while (g_cards.size() > 4) {
    HWND oldest = g_cards.front()->hwnd;
    DestroyWindow(oldest);
    // Guard in case WM_NCDESTROY did not run.
    if (!g_cards.empty() && g_cards.front()->hwnd == oldest) {
      g_cards.erase(g_cards.begin());
    }
  }

  LayoutPopups();
  ShowWindow(hwnd, SW_SHOWNOACTIVATE);
  SetTimer(hwnd, kPopupTimerFade, 15, nullptr);
}

void DestroyAllPopups() {
  const std::vector<PopupCard*> snapshot = g_cards;
  for (PopupCard* card : snapshot) {
    if (card && card->hwnd && IsWindow(card->hwnd)) {
      DestroyWindow(card->hwnd);
    }
  }
  g_cards.clear();
}

// ---------------------------------------------------------------------------
// Registry protocol handler & title bar dark mode
// ---------------------------------------------------------------------------

// Registers the "bilinchat://" URL protocol under HKCU for the current user.
// Failures are best-effort and silently ignored.
void RegisterCustomProtocol() {
  wchar_t exe[MAX_PATH * 2] = {};
  const DWORD len = GetModuleFileNameW(nullptr, exe, MAX_PATH * 2);
  if (len == 0 || len >= MAX_PATH * 2) {
    return;
  }

  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, L"Software\\Classes\\bilinchat", 0,
                      nullptr, 0, KEY_SET_VALUE, nullptr, &key, nullptr) !=
      ERROR_SUCCESS) {
    return;
  }
  const wchar_t* description = L"URL:BilinChat Protocol";
  RegSetValueExW(key, nullptr, 0, REG_SZ,
                 reinterpret_cast<const BYTE*>(description),
                 static_cast<DWORD>((wcslen(description) + 1) * sizeof(wchar_t)));
  RegCloseKey(key);

  HKEY cmd_key = nullptr;
  if (RegCreateKeyExW(
          HKEY_CURRENT_USER,
          L"Software\\Classes\\bilinchat\\shell\\open\\command", 0, nullptr, 0,
          KEY_SET_VALUE, nullptr, &cmd_key, nullptr) != ERROR_SUCCESS) {
    return;
  }
  std::wstring command = L"\"";
  command.append(exe, len);
  command += L"\" \"%1\"";
  RegSetValueExW(cmd_key, nullptr, 0, REG_SZ,
                 reinterpret_cast<const BYTE*>(command.c_str()),
                 static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t)));
  RegCloseKey(cmd_key);
}

bool SystemUsesDarkTheme() {
  HKEY key = nullptr;
  if (RegOpenKeyExW(
          HKEY_CURRENT_USER,
          L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
          0, KEY_READ, &key) != ERROR_SUCCESS) {
    return false;
  }
  DWORD value = 1;
  DWORD size = sizeof(value);
  DWORD type = 0;
  const LONG status = RegQueryValueExW(
      key, L"AppsUseLightTheme", nullptr, &type,
      reinterpret_cast<LPBYTE>(&value), &size);
  RegCloseKey(key);
  if (status != ERROR_SUCCESS || type != REG_DWORD) {
    return false;
  }
  return value == 0;
}

// Applies the system light/dark preference to the native title bar. dwmapi is
// loaded dynamically so no extra link library is required (MSVC and MinGW).
void ApplyTitleBarTheme(HWND hwnd) {
  if (!hwnd) {
    return;
  }
  HMODULE dwmapi = LoadLibraryW(L"dwmapi.dll");
  if (!dwmapi) {
    return;
  }
  using DwmSetWindowAttributeFn = HRESULT(WINAPI*)(HWND, DWORD, LPCVOID, DWORD);
  auto set_attribute = reinterpret_cast<DwmSetWindowAttributeFn>(
      GetProcAddress(dwmapi, "DwmSetWindowAttribute"));
  if (set_attribute) {
    BOOL use_dark = SystemUsesDarkTheme() ? TRUE : FALSE;
    set_attribute(hwnd, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &use_dark,
                  sizeof(use_dark));
  }
  FreeLibrary(dwmapi);
}

// ---------------------------------------------------------------------------
// Registry autostart
// ---------------------------------------------------------------------------

bool ReadAutoStartRegistry() {
  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kRunRegSubKey, 0, KEY_READ, &key) !=
      ERROR_SUCCESS) {
    return false;
  }
  wchar_t buffer[MAX_PATH * 2] = {};
  DWORD size = sizeof(buffer);
  DWORD type = 0;
  const LONG status =
      RegQueryValueExW(key, kRunRegValueName, nullptr, &type,
                       reinterpret_cast<LPBYTE>(buffer), &size);
  RegCloseKey(key);
  if (status != ERROR_SUCCESS || (type != REG_SZ && type != REG_EXPAND_SZ)) {
    return false;
  }
  return buffer[0] != L'\0';
}

bool WriteAutoStartRegistry(bool enabled) {
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, kRunRegSubKey, 0, nullptr, 0,
                      KEY_SET_VALUE, nullptr, &key, nullptr) != ERROR_SUCCESS) {
    return false;
  }
  bool ok = false;
  if (enabled) {
    wchar_t exe[MAX_PATH] = {};
    const DWORD len = GetModuleFileNameW(nullptr, exe, MAX_PATH);
    std::wstring command = L"\"";
    if (len > 0 && len < MAX_PATH) {
      command.append(exe, len);
    }
    command += L"\" --autostart --minimized";
    const DWORD bytes =
        static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t));
    ok = RegSetValueExW(
             key, kRunRegValueName, 0, REG_SZ,
             reinterpret_cast<const BYTE*>(command.c_str()), bytes) ==
         ERROR_SUCCESS;
  } else {
    const LONG status = RegDeleteValueW(key, kRunRegValueName);
    ok = (status == ERROR_SUCCESS || status == ERROR_FILE_NOT_FOUND);
  }
  RegCloseKey(key);
  return ok;
}

// ---------------------------------------------------------------------------
// Tray menu & main-window messages
// ---------------------------------------------------------------------------

void PerformQuit() {
  if (g_quitting) {
    return;
  }
  g_quitting = true;
  RemoveTrayIcon();
  DestroyAllPopups();
  if (g_main_hwnd && IsWindow(g_main_hwnd)) {
    PostMessageW(g_main_hwnd, WM_CLOSE, 0, 0);
  } else {
    PostQuitMessage(0);
  }
}

void ShowTrayContextMenu() {
  HMENU menu = CreatePopupMenu();
  if (!menu) {
    return;
  }
  const bool visible =
      g_main_hwnd && IsWindowVisible(g_main_hwnd) != FALSE;
  const std::wstring toggle_label =
      visible ? L"\u9690\u85cf\u5230\u6258\u76d8"
              : L"\u6253\u5f00\u4e3b\u7a97\u53e3";
  AppendMenuW(menu, MF_STRING, kMenuToggleWindow, toggle_label.c_str());
  AppendMenuW(menu, MF_STRING | (g_tray_muted ? MF_CHECKED : MF_UNCHECKED),
              kMenuToggleMute, L"\u9759\u97f3\u901a\u77e5");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kMenuSettings, L"\u8bbe\u7f6e");
  AppendMenuW(menu, MF_STRING, kMenuQuit, L"\u9000\u51fa");

  POINT pt = {0, 0};
  GetCursorPos(&pt);
  // TrackPopupMenu needs a foreground owner to dismiss correctly; when the
  // main window is hidden use a temporary helper owner instead.
  HWND menu_owner = g_main_hwnd;
  if (!menu_owner || !IsWindowVisible(menu_owner)) {
    menu_owner = CreateWindowExW(WS_EX_TOOLWINDOW, L"STATIC", L"", WS_POPUP,
                                 0, 0, 0, 0, nullptr, nullptr,
                                 GetModuleHandleW(nullptr), nullptr);
  }
  SetForegroundWindow(menu_owner ? menu_owner : g_main_hwnd);
  const int cmd =
      TrackPopupMenu(menu, TPM_RIGHTBUTTON | TPM_RETURNCMD, pt.x, pt.y, 0,
                     menu_owner ? menu_owner : g_main_hwnd, nullptr);
  if (menu_owner && menu_owner != g_main_hwnd) {
    DestroyWindow(menu_owner);
  } else {
    PostMessageW(g_main_hwnd, WM_NULL, 0, 0);
  }
  DestroyMenu(menu);

  switch (cmd) {
    case kMenuToggleWindow:
      ToggleMainWindowVisibility();
      break;
    case kMenuToggleMute: {
      g_tray_muted = !g_tray_muted;
      flutter::EncodableMap args;
      args[flutter::EncodableValue("muted")] =
          flutter::EncodableValue(g_tray_muted);
      InvokeDart("trayToggleMute", flutter::EncodableValue(args));
      break;
    }
    case kMenuSettings:
      ShowAndActivateMainWindow();
      InvokeDart("traySettings", flutter::EncodableValue(flutter::EncodableMap{}));
      break;
    case kMenuQuit:
      PerformQuit();
      break;
    default:
      break;
  }
}

void HandleTrayCallback(WPARAM, LPARAM lparam) {
  const UINT event = static_cast<UINT>(LOWORD(lparam));
  switch (event) {
    case WM_LBUTTONUP:
    case NIN_SELECT:
    case NIN_KEYSELECT:
      ToggleMainWindowVisibility();
      break;
    case WM_RBUTTONUP:
    case WM_CONTEXTMENU:
      ShowTrayContextMenu();
      break;
    case NIN_BALLOONUSERCLICK: {
      ShowAndActivateMainWindow();
      flutter::EncodableMap args;
      args[flutter::EncodableValue("roomId")] =
          flutter::EncodableValue(static_cast<int32_t>(g_last_balloon_room_id));
      args[flutter::EncodableValue("kind")] =
          flutter::EncodableValue(g_last_balloon_kind);
      InvokeDart("notificationTap", flutter::EncodableValue(args));
      break;
    }
    default:
      break;
  }
}

void HandleMethodCallInner(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  const flutter::EncodableMap* args = AsMap(call.arguments());

  if (method == "setupTray") {
    const std::wstring icon_path = Utf8ToWide(GetStringArg(args, "iconPath"));
    if (!icon_path.empty() && icon_path.size() > 4 &&
        icon_path.substr(icon_path.size() - 4) == L".ico") {
      HICON custom = static_cast<HICON>(
          LoadImageW(nullptr, icon_path.c_str(), IMAGE_ICON, 0, 0,
                     LR_LOADFROMFILE | LR_DEFAULTSIZE));
      if (custom) {
        if (g_badge_icon) {
          DestroyIcon(g_badge_icon);
          g_badge_icon = nullptr;
        }
        if (g_base_icon && g_base_icon != custom) {
          DestroyIcon(g_base_icon);
        }
        g_base_icon = custom;
        g_nid.hIcon = custom;
      }
    }
    if (!g_nid.hIcon) {
      g_base_icon =
          static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr),
                                        MAKEINTRESOURCEW(IDI_APP_ICON),
                                        IMAGE_ICON, 0, 0, LR_DEFAULTSIZE));
      g_nid.hIcon = g_base_icon;
    }
    EnsureTrayIcon(L"BilinChat");
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "setTrayMenu") {
    g_tray_muted = GetBoolArg(args, "muted", false);
    result->Success(flutter::EncodableValue());
    return;
  }

  if (method == "updateTrayUnread") {
    const int64_t count = GetIntArg(args, "count", 0);
    const std::wstring tooltip = Utf8ToWide(GetStringArg(args, "tooltip"));
    const std::wstring title = Utf8ToWide(GetStringArg(args, "title"));
    UpdateTrayBadge(static_cast<int>(std::min<int64_t>(count, 999)), tooltip,
                    title);
    result->Success(flutter::EncodableValue());
    return;
  }

  if (method == "showMainWindow") {
    ShowAndActivateMainWindow();
    result->Success(flutter::EncodableValue());
    return;
  }

  if (method == "hideMainWindow") {
    if (g_main_hwnd) {
      ShowWindow(g_main_hwnd, SW_HIDE);
      InvokeDart("windowHidden",
                 flutter::EncodableValue(flutter::EncodableMap{}));
    }
    result->Success(flutter::EncodableValue());
    return;
  }

  if (method == "toggleMainWindow") {
    ToggleMainWindowVisibility();
    result->Success(flutter::EncodableValue());
    return;
  }

  if (method == "openPath") {
    const std::wstring path = Utf8ToWide(GetStringArg(args, "path"));
    if (path.empty()) {
      result->Error("invalid_path", "Path is empty");
      return;
    }
    HINSTANCE rc = ShellExecuteW(nullptr, L"open", path.c_str(), nullptr,
                                 nullptr, SW_SHOWNORMAL);
    if (reinterpret_cast<INT_PTR>(rc) <= 32) {
      result->Error("open_failed", "ShellExecuteW failed");
      return;
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "quitApp") {
    result->Success(flutter::EncodableValue());
    PerformQuit();
    return;
  }

  if (method == "setCloseToTray") {
    g_close_to_tray = GetBoolArg(args, "enabled", true);
    result->Success(flutter::EncodableValue());
    return;
  }

  if (method == "getAutoStart") {
    result->Success(flutter::EncodableValue(ReadAutoStartRegistry()));
    return;
  }

  if (method == "setAutoStart") {
    const bool enabled = GetBoolArg(args, "enabled", false);
    result->Success(flutter::EncodableValue(WriteAutoStartRegistry(enabled)));
    return;
  }

  if (method == "playSound") {
    PlayNotificationSound();
    result->Success(flutter::EncodableValue());
    return;
  }

  if (method == "showNotification") {
    const int64_t room_id = GetIntArg(args, "roomId", 0);
    const std::string kind = GetStringArg(args, "kind", "public");
    const std::wstring title = Utf8ToWide(GetStringArg(args, "title"));
    const std::wstring body = Utf8ToWide(GetStringArg(args, "body"));
    const bool sound = GetBoolArg(args, "sound", true);
    const bool qq_popup = GetBoolArg(args, "qqPopup", true);

    if (sound && !g_tray_muted) {
      PlayNotificationSound();
    }
    if (qq_popup) {
      SpawnPopupWindow(room_id, kind, title, body);
    } else {
      g_last_balloon_room_id = room_id;
      g_last_balloon_kind = kind;
      ShowBalloonNotification(title, body);
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "activateMainWindow") {
    const int64_t room_id = GetIntArg(args, "roomId", 0);
    const std::string kind = GetStringArg(args, "kind", "public");
    if (room_id > 0) {
      WritePendingPopupTarget(room_id, kind);
    }
    ActivateMainWindowFromPopup();
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "consumePopupTarget") {
    int64_t room_id = 0;
    std::string kind;
    if (!ConsumePendingPopupTarget(&room_id, &kind)) {
      result->Success(flutter::EncodableValue());
      return;
    }
    flutter::EncodableMap target;
    target[flutter::EncodableValue("roomId")] =
        flutter::EncodableValue(room_id);
    target[flutter::EncodableValue("kind")] = flutter::EncodableValue(kind);
    result->Success(flutter::EncodableValue(target));
    return;
  }

  result->NotImplemented();
}

// Never let a C++ exception escape across the Flutter C ABI: report it back to
// Dart and append it to native_error.log next to the executable for diagnosis.
void HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  try {
    HandleMethodCallInner(call, std::move(result));
  } catch (const std::exception& e) {
    const std::wstring log_path = GetExeDirectory() + L"\\native_error.log";
    FILE* file = nullptr;
    if (_wfopen_s(&file, log_path.c_str(), L"a") == 0 && file) {
      std::fprintf(file, "method=%s error=%s\n", call.method_name().c_str(),
                   e.what());
      std::fclose(file);
    }
    result->Error("NATIVE_EXCEPTION", e.what());
  } catch (...) {
    result->Error("NATIVE_EXCEPTION", "unknown native error");
  }
}

}  // namespace

void NativeActivateExistingMainWindow() {
  // Used by the single-instance guard: locate the running instance's main
  // window regardless of its (unread-count) title and restore it from tray.
  FindMainWindowState state;
  state.self_pid = 0;
  state.self_exe = GetCurrentExecutablePath();
  ::EnumWindows(&FindMainWindowProc, reinterpret_cast<LPARAM>(&state));
  if (state.best) {
    ShowAndActivateWindow(state.best);
  }
}

void NativeSetStartHidden(bool hidden) { g_start_hidden = hidden; }

bool NativeGetStartHidden() { return g_start_hidden; }

void NativeIntegrationInit(HWND main_hwnd, flutter::BinaryMessenger* messenger) {
  g_main_hwnd = main_hwnd;
  if (messenger && !g_channel) {
    g_channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
        messenger, "bilinchat/platform",
        &flutter::StandardMethodCodec::GetInstance());
    g_channel->SetMethodCallHandler(&HandleMethodCall);
  }
  g_popup_process = wcsstr(::GetCommandLineW(), L"--notify-popup") != nullptr;
  if (g_popup_process) {
    // Notification popup process: no tray icon, no custom notification drawing.
    return;
  }
  g_taskbar_created_msg = ::RegisterWindowMessageW(L"TaskbarCreated");
  RegisterCustomProtocol();
  ApplyTitleBarTheme(main_hwnd);
  if (!g_base_icon) {
    g_base_icon = static_cast<HICON>(
        LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON),
                   IMAGE_ICON, 0, 0, LR_DEFAULTSIZE));
  }
  g_nid.hIcon = g_base_icon;
  EnsureTrayIcon(L"BilinChat");
}

bool NativeIntegrationHandleMessage(HWND hwnd, UINT message, WPARAM wparam,
                                    LPARAM lparam, LRESULT* result) {
  if (message == kMsgTrayIcon) {
    HandleTrayCallback(wparam, lparam);
    if (result) {
      *result = 0;
    }
    return true;
  }
  if (g_taskbar_created_msg != 0 && message == g_taskbar_created_msg) {
    // Explorer restarted: re-register the tray icon so it never disappears.
    if (!g_popup_process) {
      g_tray_added = false;
      g_nid.hWnd = hwnd;
      g_nid.uID = kTrayIconId;
      g_nid.uCallbackMessage = kMsgTrayIcon;
      std::wstring tip = g_nid.szTip[0] ? std::wstring(g_nid.szTip)
                                         : std::wstring(kTrayTipDefault);
      EnsureTrayIcon(tip);
    }
    return false;
  }
  if (message == WM_QUERYENDSESSION) {
    // Windows is logging off / shutting down: allow the close to proceed.
    g_quitting = true;
    return false;
  }
  if (message == WM_ENDSESSION) {
    // If shutdown/logoff was cancelled, keep the app running normally.
    g_quitting = wparam != FALSE;
    if (result) {
      *result = 0;
    }
    return true;
  }
  if (message == WM_CLOSE) {
    if (g_popup_process) {
      return false;
    }
    if (g_quitting) {
      // Quit requested from the tray: destroy the window unconditionally so
      // our tray-hide path (or window_manager's prevent-close) cannot trap it.
      DestroyWindow(hwnd);
      if (result) {
        *result = 0;
      }
      return true;
    }
    if (g_close_to_tray) {
      ShowWindow(hwnd, SW_HIDE);
      InvokeDart("windowCloseToTray",
                 flutter::EncodableValue(flutter::EncodableMap{}));
      if (result) {
        *result = 0;
      }
      return true;
    }
    return false;
  }
  if (message == WM_ACTIVATE) {
    const bool active = LOWORD(wparam) != WA_INACTIVE;
    InvokeDart(active ? "windowFocus" : "windowBlur",
               flutter::EncodableValue(flutter::EncodableMap{}));
    return false;
  }
  if (message == WM_SIZE && wparam == SIZE_MINIMIZED) {
    InvokeDart("windowBlur", flutter::EncodableValue(flutter::EncodableMap{}));
    if (!g_popup_process && !g_quitting) {
      if (g_close_to_tray) {
        // Hide completely so no taskbar entry remains; the window stays
        // iconic and is restored by the tray icon or its menu.
        ShowWindow(hwnd, SW_HIDE);
        InvokeDart("windowCloseToTray",
                   flutter::EncodableValue(flutter::EncodableMap{}));
      }
    }
    return false;
  }
  if (message == WM_SHOWWINDOW) {
    if (!g_popup_process && !g_tray_added && wparam) {
      // Shell may not have been ready when the window was created; retry.
      EnsureTrayIcon(L"BilinChat");
    }
    InvokeDart(wparam ? "windowShown" : "windowHidden",
               flutter::EncodableValue(flutter::EncodableMap{}));
    return false;
  }
  if (message == WM_DESTROY) {
    RemoveTrayIcon();
    DestroyAllPopups();
    return false;
  }
  if (message == WM_NCDESTROY) {
    if (g_badge_icon) {
      DestroyIcon(g_badge_icon);
      g_badge_icon = nullptr;
    }
    if (g_base_icon) {
      DestroyIcon(g_base_icon);
      g_base_icon = nullptr;
    }
    for (HFONT* f : {&g_font_title, &g_font_body, &g_font_avatar, &g_font_small}) {
      if (*f) {
        DeleteObject(*f);
        *f = nullptr;
      }
    }
    g_fonts_ready = false;
    g_nid.hIcon = nullptr;
    return false;
  }
  return false;
}

