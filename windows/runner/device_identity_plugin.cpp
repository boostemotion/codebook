#include "device_identity_plugin.h"

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <memory>
#include <string>

#include "utils.h"

namespace {

std::string ReadComputerName() {
  wchar_t buffer[MAX_COMPUTERNAME_LENGTH + 1] = {};
  DWORD length = MAX_COMPUTERNAME_LENGTH + 1;
  if (!GetComputerNameW(buffer, &length)) {
    return {};
  }
  return Utf8FromUtf16(buffer);
}

void HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (method_call.method_name() != "getName") {
    result->NotImplemented();
    return;
  }
  const auto name = ReadComputerName();
  if (name.empty()) {
    result->Error("unavailable", "Windows computer name is unavailable.");
    return;
  }
  result->Success(flutter::EncodableValue(name));
}

class DeviceIdentityPluginImpl : public flutter::Plugin {
 public:
  explicit DeviceIdentityPluginImpl(
      flutter::PluginRegistrarWindows* registrar)
      : channel_(
            std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
                registrar->messenger(),
                "dev.codex.cipherbook/device_identity",
                &flutter::StandardMethodCodec::GetInstance())) {
    channel_->SetMethodCallHandler(HandleMethodCall);
  }

 private:
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

}  // namespace

void DeviceIdentityPlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar) {
  registrar->AddPlugin(std::make_unique<DeviceIdentityPluginImpl>(registrar));
}
