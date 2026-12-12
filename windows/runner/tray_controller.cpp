#include "tray_controller.h"

#include <flutter/standard_method_codec.h>

#include "resource.h"

namespace {
constexpr UINT kTrayMessage = WM_APP + 136;
constexpr UINT kIconId = 1;
constexpr UINT kShow = 41001;
constexpr UINT kToggle = 41002;
constexpr UINT kMark = 41003;
constexpr UINT kQuit = 41004;
constexpr UINT_PTR kExitTimer = 41005;
}  // namespace

TrayController::TrayController(HWND window, flutter::BinaryMessenger* messenger)
    : window_(window),
      channel_(messenger, "netdiag/tray",
               &flutter::StandardMethodCodec::GetInstance()) {
  icon_.cbSize = sizeof(icon_);
  icon_.hWnd = window_;
  icon_.uID = kIconId;
  icon_.uCallbackMessage = kTrayMessage;
  icon_.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  channel_.SetMethodCallHandler(
      [this](const auto& call, Result result) {
        HandleCall(call, std::move(result));
      });
}

TrayController::~TrayController() {
  channel_.SetMethodCallHandler(nullptr);
  if (installed_) Shell_NotifyIconW(NIM_DELETE, &icon_);
}

void TrayController::SetTooltip() {
  wcscpy_s(icon_.szTip, paused_ ? L"NetDiag · 已暂停" : L"NetDiag · 监控中");
}

bool TrayController::Install() {
  SetTooltip();
  icon_.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP;
  installed_ = Shell_NotifyIconW(NIM_ADD, &icon_) != FALSE;
  if (installed_) {
    icon_.uVersion = NOTIFYICON_VERSION_4;
    version4_ = Shell_NotifyIconW(NIM_SETVERSION, &icon_) != FALSE;
  }
  return installed_;
}

void TrayController::HandleCall(const flutter::MethodCall<Value>& call,
                                Result result) {
  const auto& method = call.method_name();
  if (method == "init") {
    initialized_ = true;
    result->Success(Value(installed_ || Install()));
  } else if (method == "paused" || method == "closeToTray") {
    const auto* flag = std::get_if<bool>(call.arguments());
    if (!flag) {
      result->Error("invalid", "Boolean argument required");
      return;
    }
    if (method == "paused") {
      paused_ = *flag;
      SetTooltip();
      if (installed_) {
        icon_.uFlags = NIF_TIP | NIF_SHOWTIP;
        Shell_NotifyIconW(NIM_MODIFY, &icon_);
      }
    } else {
      close_to_tray_ = *flag;
    }
    result->Success();
  } else if (method == "exit") {
    // Defer engine teardown until after the channel response is delivered.
    exiting_ = true;
    result->Success();
    PostMessageW(window_, WM_CLOSE, 0, 0);
  } else {
    result->NotImplemented();
  }
}

void TrayController::ShowMenu() {
  HMENU menu = CreatePopupMenu();
  if (!menu) return;
  AppendMenuW(menu, MF_STRING, kShow, L"打开 NetDiag");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kMark, L"刚才卡了一下");
  AppendMenuW(menu, MF_STRING, kToggle, paused_ ? L"恢复监控" : L"暂停监控");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kQuit, L"退出");
  SetMenuDefaultItem(menu, kShow, FALSE);
  POINT point{};
  GetCursorPos(&point);
  SetForegroundWindow(window_);
  TrackPopupMenu(menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN, point.x, point.y,
                 0, window_, nullptr);
  PostMessageW(window_, WM_NULL, 0, 0);
  DestroyMenu(menu);
}

void TrayController::ShowMainWindow() {
  hidden_ = false;
  ShowWindow(window_, IsIconic(window_) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(window_);
  channel_.InvokeMethod("hidden", std::make_unique<Value>(false));
}

void TrayController::RequestExit() {
  if (quitting_) return;
  quitting_ = true;
  // Give Dart time to stop the scheduler and close SQLite. A failed Dart
  // isolate must not leave an invisible process stuck in the tray.
  SetTimer(window_, kExitTimer, 10000, nullptr);
  channel_.InvokeMethod("quit", nullptr);
}

bool TrayController::HandleMessage(UINT message, WPARAM wp, LPARAM lp) {
  if (message == WM_CLOSE && initialized_) {
    if (exiting_) {
      DestroyWindow(window_);
    } else if (installed_ && close_to_tray_ && !quitting_) {
      hidden_ = true;
      ShowWindow(window_, SW_HIDE);
      channel_.InvokeMethod("hidden", std::make_unique<Value>(true));
    } else {
      RequestExit();
    }
    return true;
  }
  if (message == WM_TIMER && wp == kExitTimer && quitting_) {
    DestroyWindow(window_);
    return true;
  }
  if (message == taskbar_created_ && taskbar_created_ && initialized_) {
    // Explorer may have restarted. Restore access if icon recreation fails.
    if (!Install() && hidden_) ShowMainWindow();
    return true;
  }
  if (!installed_ || quitting_) return false;
  if (message == kTrayMessage) {
    const auto event = LOWORD(lp);
    if (event == NIN_SELECT || event == NIN_KEYSELECT ||
        (!version4_ && event == WM_LBUTTONUP)) {
      ShowMainWindow();
    } else if (event == WM_CONTEXTMENU || (!version4_ && event == WM_RBUTTONUP)) {
      ShowMenu();
    }
    return true;
  }
  if (message == WM_COMMAND && HIWORD(wp) == 0 && lp == 0) {
    switch (LOWORD(wp)) {
      case kShow:
        ShowMainWindow();
        return true;
      case kToggle:
        channel_.InvokeMethod("toggle", nullptr);
        return true;
      case kMark:
        channel_.InvokeMethod("mark", nullptr);
        return true;
      case kQuit:
        RequestExit();
        return true;
    }
  }
  return false;
}
