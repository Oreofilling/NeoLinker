#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <deque>
#include <memory>
#include <mutex>
#include <string>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  struct PairingReply {
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
    bool is_error = false;
    flutter::EncodableValue value;
    std::string error_code;
    std::string error_message;
    flutter::EncodableValue error_details;
  };

  struct PairingDispatchState {
    std::mutex mutex;
    HWND hwnd = nullptr;
    bool alive = false;
    std::deque<PairingReply> pending_replies;
  };

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void DrainPairingReplies();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Native system pairing channel before GATT setup. universal_ble reduces Windows 10
  // CustomPairing results to bool; this Windows API path preserves detailed failure
  // statuses for Dart.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      pairing_channel_;

  // Shared UI-thread dispatch state cleared in OnDestroy so detached WinRT
  // pairing coroutines marshal replies onto the Win32 UI thread and never touch
  // a torn-down Flutter engine.
  std::shared_ptr<PairingDispatchState> pairing_dispatch_ =
      std::make_shared<PairingDispatchState>();
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
