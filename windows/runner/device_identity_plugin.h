#ifndef RUNNER_DEVICE_IDENTITY_PLUGIN_H_
#define RUNNER_DEVICE_IDENTITY_PLUGIN_H_

#include <flutter/plugin_registrar_windows.h>

class DeviceIdentityPlugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);
};

#endif  // RUNNER_DEVICE_IDENTITY_PLUGIN_H_
