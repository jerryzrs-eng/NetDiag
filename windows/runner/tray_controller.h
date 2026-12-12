#ifndef RUNNER_TRAY_CONTROLLER_H_
#define RUNNER_TRAY_CONTROLLER_H_

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>
#include <shellapi.h>

class TrayController {
 public:
  TrayController(HWND window, flutter::BinaryMessenger* messenger);
  ~TrayController();
  bool HandleMessage(UINT message, WPARAM wp, LPARAM lp);
  bool hidden() const { return hidden_; }

 private:
  using Value = flutter::EncodableValue;
  using Result = std::unique_ptr<flutter::MethodResult<Value>>;
  void HandleCall(const flutter::MethodCall<Value>& call, Result result);
  bool Install();
  void ShowMenu();
  void ShowMainWindow();
  void RequestExit();
  void SetTooltip();

  HWND window_;
  flutter::MethodChannel<Value> channel_;
  NOTIFYICONDATAW icon_{};
  const UINT taskbar_created_ = RegisterWindowMessageW(L"TaskbarCreated");
  bool initialized_ = false;
  bool installed_ = false;
  bool version4_ = false;
  bool close_to_tray_ = true;
  bool hidden_ = false;
  bool paused_ = false;
  bool quitting_ = false;
  bool exiting_ = false;
};
#endif  // RUNNER_TRAY_CONTROLLER_H_
