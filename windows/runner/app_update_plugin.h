#ifndef RUNNER_APP_UPDATE_PLUGIN_H_
#define RUNNER_APP_UPDATE_PLUGIN_H_

#include <flutter/plugin_registrar_windows.h>

class AppUpdatePlugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);
};

#endif  // RUNNER_APP_UPDATE_PLUGIN_H_
