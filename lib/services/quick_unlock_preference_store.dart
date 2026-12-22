import 'dart:io';

import 'package:path_provider/path_provider.dart';

abstract class QuickUnlockPreferenceStore {
  Future<bool> allowQuickUnlockOnFirstLaunch();

  Future<void> setAllowQuickUnlockOnFirstLaunch(bool value);

  /// Android-only opt-in to weak-class biometrics (e.g. face) for quick
  /// unlock. Defaults to false everywhere; strong biometrics never
  /// require it.
  Future<bool> allowWeakBiometricQuickUnlock();

  Future<void> setAllowWeakBiometricQuickUnlock(bool value);
}

class FileQuickUnlockPreferenceStore implements QuickUnlockPreferenceStore {
  const FileQuickUnlockPreferenceStore();

  static const String _fileName = 'quick-unlock-preferences.txt';
  static const String _weakFileName = 'quick-unlock-weak-preferences.txt';

  @override
  Future<bool> allowQuickUnlockOnFirstLaunch() async {
    try {
      final file = await _file();
      if (!await file.exists()) {
        return false;
      }
      return (await file.readAsString()).trim().toLowerCase() == 'true';
    } on Object {
      return false;
    }
  }

  @override
  Future<void> setAllowQuickUnlockOnFirstLaunch(bool value) async {
    final file = await _file();
    await file.parent.create(recursive: true);
    await file.writeAsString(value ? 'true' : 'false', flush: true);
  }

  @override
  Future<bool> allowWeakBiometricQuickUnlock() async {
    try {
      final file = await _weakFile();
      if (!await file.exists()) {
        return false;
      }
      return (await file.readAsString()).trim().toLowerCase() == 'true';
    } on Object {
      return false;
    }
  }

  @override
  Future<void> setAllowWeakBiometricQuickUnlock(bool value) async {
    final file = await _weakFile();
    await file.parent.create(recursive: true);
    await file.writeAsString(value ? 'true' : 'false', flush: true);
  }

  Future<File> _file() async {
    final directory = await getApplicationSupportDirectory();
    return File('${directory.path}${Platform.pathSeparator}$_fileName');
  }

  Future<File> _weakFile() async {
    final directory = await getApplicationSupportDirectory();
    return File('${directory.path}${Platform.pathSeparator}$_weakFileName');
  }
}

class MemoryQuickUnlockPreferenceStore implements QuickUnlockPreferenceStore {
  MemoryQuickUnlockPreferenceStore({
    bool allowOnFirstLaunch = false,
    bool allowWeakBiometric = false,
  }) : _allowOnFirstLaunch = allowOnFirstLaunch,
       _allowWeakBiometric = allowWeakBiometric;

  bool _allowOnFirstLaunch;
  bool _allowWeakBiometric;

  @override
  Future<bool> allowQuickUnlockOnFirstLaunch() async => _allowOnFirstLaunch;

  @override
  Future<void> setAllowQuickUnlockOnFirstLaunch(bool value) async {
    _allowOnFirstLaunch = value;
  }

  @override
  Future<bool> allowWeakBiometricQuickUnlock() async => _allowWeakBiometric;

  @override
  Future<void> setAllowWeakBiometricQuickUnlock(bool value) async {
    _allowWeakBiometric = value;
  }
}
