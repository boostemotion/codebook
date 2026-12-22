#include "app_update_plugin.h"

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <memory>
#include <string>

namespace {

std::wstring Utf16FromUtf8(const std::string& value) {
  if (value.empty()) {
    return {};
  }
  const int length = MultiByteToWideChar(CP_UTF8, 0, value.data(),
                                         static_cast<int>(value.size()),
                                         nullptr, 0);
  if (length <= 0) {
    return {};
  }
  std::wstring result(static_cast<size_t>(length), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, value.data(),
                      static_cast<int>(value.size()), result.data(), length);
  return result;
}

bool EndsWithExe(const std::wstring& path) {
  if (path.size() < 4) {
    return false;
  }
  std::wstring tail = path.substr(path.size() - 4);
  for (auto& character : tail) {
    character = static_cast<wchar_t>(towlower(character));
  }
  return tail == L".exe";
}

void HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (method_call.method_name() != "launchInstaller") {
    result->NotImplemented();
    return;
  }
  const auto* path_value =
      std::get_if<std::string>(method_call.arguments());
  if (path_value == nullptr || path_value->empty()) {
    result->Error("invalid_file", "Expected an installer path.");
    return;
  }
  const std::wstring path = Utf16FromUtf8(*path_value);
  if (path.empty() || !EndsWithExe(path) ||
      GetFileAttributesW(path.c_str()) == INVALID_FILE_ATTRIBUTES) {
    result->Error("invalid_file", "Installer file does not exist.");
    return;
  }
  // ShellExecute runs the verified setup executable and lets the OS/UAC
  // prompt decide (including any Authenticode publisher check Windows
  // performs); nothing is elevated or bypassed by this plugin.
  HINSTANCE executed = ShellExecuteW(nullptr, L"open", path.c_str(), nullptr,
                                     nullptr, SW_SHOWNORMAL);
  if (reinterpret_cast<intptr_t>(executed) <= 32) {
    result->Error("no_installer", "Windows could not launch the installer.");
    return;
  }
  result->Success();
}

class AppUpdatePluginImpl : public flutter::Plugin {
 public:
  explicit AppUpdatePluginImpl(
      flutter::PluginRegistrarWindows* registrar)
      : channel_(
            std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
                registrar->messenger(),
                "dev.codex.cipherbook/app_update",
                &flutter::StandardMethodCodec::GetInstance())) {
    channel_->SetMethodCallHandler(HandleMethodCall);
  }

 private:
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

}  // namespace

void AppUpdatePlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar) {
  registrar->AddPlugin(std::make_unique<AppUpdatePluginImpl>(registrar));
}
