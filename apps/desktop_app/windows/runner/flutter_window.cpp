#include "flutter_window.h"

#include <cctype>
#include <charconv>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <optional>
#include <string>
#include <system_error>

#include <flutter/standard_method_codec.h>
#include <winrt/Windows.Devices.Bluetooth.h>
#include <winrt/Windows.Devices.Enumeration.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/base.h>

#include "flutter/generated_plugin_registrant.h"

namespace {

using flutter::EncodableValue;
using PairingMethodResult = flutter::MethodResult<EncodableValue>;
using winrt::Windows::Devices::Bluetooth::BluetoothLEDevice;
using winrt::Windows::Devices::Enumeration::DevicePairingKinds;
using winrt::Windows::Devices::Enumeration::DevicePairingProtectionLevel;
using winrt::Windows::Devices::Enumeration::DevicePairingResultStatus;

constexpr char kPairingChannel[] = "neolinker/windows_pairing";
constexpr UINT kPairReplyMessage = WM_APP + 1;

struct ScopedBluetoothDeviceClose {
  BluetoothLEDevice& device;
  ~ScopedBluetoothDeviceClose() {
    if (!device) return;
    try {
      device.Close();
    } catch (...) {
    }
    device = nullptr;
  }
};

void PostPairingReply(
    const std::shared_ptr<FlutterWindow::PairingDispatchState>& dispatch,
    FlutterWindow::PairingReply reply) {
  HWND hwnd = nullptr;
  {
    std::lock_guard<std::mutex> lock(dispatch->mutex);
    if (!dispatch->alive || dispatch->hwnd == nullptr) {
      return;
    }
    dispatch->pending_replies.push_back(std::move(reply));
    hwnd = dispatch->hwnd;
  }
  ::PostMessage(hwnd, kPairReplyMessage, 0, 0);
}

constexpr std::uintmax_t kMaxDiagnosticLogBytes = 512 * 1024;

std::filesystem::path DiagnosticLogPath() {
  wchar_t temporary_directory[MAX_PATH + 1] = {};
  const DWORD length =
      GetTempPathW(static_cast<DWORD>(MAX_PATH + 1), temporary_directory);
  if (length == 0 || length >= MAX_PATH + 1) {
    return std::filesystem::path(L"neolinker_desktop.log");
  }
  return std::filesystem::path(std::wstring(temporary_directory, length)) /
         L"neolinker_desktop.log";
}

void AppendDiagnosticLog(const std::string& line) {
  const auto path = DiagnosticLogPath();
  std::error_code ec;
  const auto size = std::filesystem::file_size(path, ec);
  const auto mode = (!ec && size >= kMaxDiagnosticLogBytes)
                        ? (std::ios::out | std::ios::trunc)
                        : (std::ios::out | std::ios::app);
  std::ofstream stream(path, mode);
  stream << line << '\n';
}

std::optional<uint64_t> ParseBluetoothAddress(const std::string& device_id) {
  std::string hex;
  hex.reserve(12);
  for (const unsigned char character : device_id) {
    if (std::isxdigit(character)) {
      hex.push_back(static_cast<char>(character));
    }
  }
  if (hex.size() != 12) {
    return std::nullopt;
  }

  uint64_t address = 0;
  const char* end = hex.data() + hex.size();
  const auto parsed = std::from_chars(hex.data(), end, address, 16);
  if (parsed.ec != std::errc{} || parsed.ptr != end) {
    return std::nullopt;
  }
  return address;
}

// DevicePairingResultStatus numeric values are stable across supported SDKs. Translate
// them to readable names even when building against an older SDK.
std::string PairingStatusName(DevicePairingResultStatus status) {
  switch (static_cast<int32_t>(status)) {
    case 0:
      return "Paired";
    case 1:
      return "NotReadyToPair";
    case 2:
      return "NotPaired";
    case 3:
      return "AlreadyPaired";
    case 4:
      return "ConnectionRejected";
    case 5:
      return "TooManyConnections";
    case 6:
      return "HardwareFailure";
    case 7:
      return "AuthenticationTimeout";
    case 8:
      return "AuthenticationNotAllowed";
    case 9:
      return "AuthenticationFailure";
    case 10:
      return "NoSupportedProfiles";
    case 11:
      return "ProtectionLevelCouldNotBeMet";
    case 12:
      return "AccessDenied";
    case 13:
      return "InvalidCeremonyData";
    case 14:
      return "PairingCanceled";
    case 15:
      return "OperationAlreadyInProgress";
    case 16:
      return "RequiredHandlerNotRegistered";
    case 17:
      return "RejectedByHandler";
    case 18:
      return "RemoteDeviceHasAssociation";
    case 19:
      return "Failed";
    default:
      return "Unknown(" + std::to_string(static_cast<int32_t>(status)) + ")";
  }
}

winrt::fire_and_forget PairBluetoothDevice(
    std::string device_id,
    std::unique_ptr<PairingMethodResult> method_result,
    std::shared_ptr<FlutterWindow::PairingDispatchState> dispatch) {
  auto is_alive = [&]() {
    std::lock_guard<std::mutex> lock(dispatch->mutex);
    return dispatch->alive;
  };

  FlutterWindow::PairingReply reply;
  reply.result = std::move(method_result);

  auto set_success = [&](EncodableValue value) {
    reply.is_error = false;
    reply.value = std::move(value);
  };
  auto set_error = [&](const std::string& code, const std::string& message,
                       EncodableValue details = EncodableValue()) {
    reply.is_error = true;
    reply.error_code = code;
    reply.error_message = message;
    reply.error_details = std::move(details);
  };

  bool should_post = false;
  try {
    const auto address = ParseBluetoothAddress(device_id);
    if (!address.has_value()) {
      set_error("invalid-address",
                "Expected a 48-bit Bluetooth address: " + device_id);
      should_post = true;
    } else {
      BluetoothLEDevice device =
          co_await BluetoothLEDevice::FromBluetoothAddressAsync(*address);
      // Close the WinRT device handle before posting the reply so Dart's
      // immediate GATT open does not contend with this pairing object.
      ScopedBluetoothDeviceClose close_guard{device};
      if (!is_alive()) {
        co_return;
      }
      if (!device) {
        set_error("device-not-found",
                  "Windows could not resolve the Bluetooth device");
        should_post = true;
      } else {
        const auto pairing = device.DeviceInformation().Pairing();
        if (pairing.IsPaired()) {
          set_success(EncodableValue("AlreadyPaired"));
          should_post = true;
        } else if (!pairing.CanPair()) {
          set_error("not-pairable",
                    "Windows reports that the device cannot be paired");
          should_post = true;
        } else {
          // Generic PairAsync on Windows 10 may request
          // EncryptionAndAuthentication, which Just Works devices with no I/O
          // cannot satisfy. Request the CT-Prov pairing kind and Encryption
          // protection explicitly, and accept ConfirmOnly events.
          const auto custom_pairing = pairing.Custom();
          const auto pairing_requested_revoker =
              custom_pairing.PairingRequested(
                  winrt::auto_revoke,
                  [](const auto&, const auto& event_args) {
                    event_args.Accept();
                  });
          const auto result = co_await custom_pairing.PairAsync(
              DevicePairingKinds::ConfirmOnly,
              DevicePairingProtectionLevel::Encryption);
          if (!is_alive()) {
            co_return;
          }
          const auto status = result.Status();
          const auto status_name = PairingStatusName(status);
          if (status == DevicePairingResultStatus::Paired ||
              status == DevicePairingResultStatus::AlreadyPaired) {
            set_success(EncodableValue("CustomPairAsync/" + status_name));
          } else {
            set_error(
                "pair-failed",
                "Windows CustomPairAsync(ConfirmOnly, Encryption) status: " +
                    status_name,
                EncodableValue(static_cast<int32_t>(status)));
          }
          should_post = true;
        }
      }
    }
  } catch (const winrt::hresult_error& error) {
    set_error("pair-exception", winrt::to_string(error.message()),
              EncodableValue(static_cast<int64_t>(error.code().value)));
    should_post = true;
  } catch (const std::exception& error) {
    set_error("pair-exception", error.what());
    should_post = true;
  }

  if (should_post) {
    PostPairingReply(dispatch, std::move(reply));
  }
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  // Reset the transcript at startup so remote diagnostics show the latest full run.
  std::ofstream(DiagnosticLogPath(), std::ios::trunc).close();

  pairing_channel_ =
      std::make_unique<flutter::MethodChannel<EncodableValue>>(
          flutter_controller_->engine()->messenger(), kPairingChannel,
          &flutter::StandardMethodCodec::GetInstance());
  {
    std::lock_guard<std::mutex> lock(pairing_dispatch_->mutex);
    pairing_dispatch_->hwnd = GetHandle();
    pairing_dispatch_->alive = true;
    pairing_dispatch_->pending_replies.clear();
  }
  auto dispatch = pairing_dispatch_;
  pairing_channel_->SetMethodCallHandler(
      [dispatch](const flutter::MethodCall<EncodableValue>& call,
                 std::unique_ptr<PairingMethodResult> result) {
        if (call.method_name() == "log") {
          const auto* line = std::get_if<std::string>(call.arguments());
          if (line == nullptr) {
            result->Error("invalid-arguments", "log expects a string");
            return;
          }
          AppendDiagnosticLog(*line);
          result->Success();
          return;
        }
        if (call.method_name() != "pair") {
          result->NotImplemented();
          return;
        }
        const auto* device_id =
            std::get_if<std::string>(call.arguments());
        if (device_id == nullptr) {
          result->Error("invalid-arguments", "pair expects a device ID string");
          return;
        }
        PairBluetoothDevice(*device_id, std::move(result), dispatch);
      });

  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::DrainPairingReplies() {
  std::deque<PairingReply> replies;
  {
    std::lock_guard<std::mutex> lock(pairing_dispatch_->mutex);
    if (!pairing_dispatch_->alive) {
      pairing_dispatch_->pending_replies.clear();
      return;
    }
    replies.swap(pairing_dispatch_->pending_replies);
  }
  for (auto& reply : replies) {
    if (!reply.result) continue;
    if (!reply.is_error) {
      reply.result->Success(reply.value);
    } else if (reply.error_details.IsNull()) {
      reply.result->Error(reply.error_code, reply.error_message);
    } else {
      reply.result->Error(reply.error_code, reply.error_message,
                          reply.error_details);
    }
  }
}

void FlutterWindow::OnDestroy() {
  {
    std::lock_guard<std::mutex> lock(pairing_dispatch_->mutex);
    pairing_dispatch_->alive = false;
    pairing_dispatch_->hwnd = nullptr;
    pairing_dispatch_->pending_replies.clear();
  }
  pairing_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == kPairReplyMessage) {
    DrainPairingReplies();
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
