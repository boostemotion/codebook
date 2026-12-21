import Flutter
import LocalAuthentication
import Security
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var cipherbookChannels: CipherbookChannelHandlers?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    cipherbookChannels = CipherbookChannelHandlers(
      messenger: engineBridge.applicationRegistrar.messenger()
    )
  }
}

/// Native implementations of the method channels shared with Android/Windows.
///
/// Contract (see lib/services/device_key_store.dart,
/// device_identity_service.dart and lan_network_service.dart):
/// - device_identity/getName -> String (Dart side falls back when empty).
/// - device_key_store: isSupported/hasWrappedDekCache -> Bool,
///   storeWrappedDek(Uint8List), readWrappedDek -> Uint8List?,
///   clear -> void. Like Android/Windows, read failures and cancellations
///   complete with nil instead of an error so the Dart fallback ("no quick
///   unlock cache") stays intact; only store failures surface an error.
/// - lan_network: acquire/releaseMulticastLock are no-ops on iOS. Dart only
///   calls them on Android, and iOS has no MulticastLock equivalent for the
///   UDP-broadcast discovery the app uses (that only needs the local-network
///   permission declared in Info.plist).
private final class CipherbookChannelHandlers {
  private static let keyStoreService = "dev.codex.cipherbook.device_key_store"
  private static let keyStoreAccount = "wrapped_dek"
  private static let quickUnlockReason = "使用面容或触控识别快速解锁 Cipherbook"

  private var channels: [FlutterMethodChannel] = []
  private var pendingReadResult: FlutterResult?
  private var readGeneration = 0

  init(messenger: FlutterBinaryMessenger) {
    let identity = FlutterMethodChannel(
      name: "dev.codex.cipherbook/device_identity",
      binaryMessenger: messenger
    )
    identity.setMethodCallHandler { call, result in
      if call.method == "getName" {
        result(Self.deviceName())
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    let keyStore = FlutterMethodChannel(
      name: "dev.codex.cipherbook/device_key_store",
      binaryMessenger: messenger
    )
    keyStore.setMethodCallHandler { [weak self] call, result in
      self?.handleKeyStore(call: call, result: result)
    }

    let lanNetwork = FlutterMethodChannel(
      name: "dev.codex.cipherbook/lan_network",
      binaryMessenger: messenger
    )
    lanNetwork.setMethodCallHandler { call, result in
      switch call.method {
      case "acquireMulticastLock", "releaseMulticastLock":
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    channels = [identity, keyStore, lanNetwork]
  }

  private static func deviceName() -> String {
    let name = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? "iPhone" : name
  }

  private var keyStoreQuery: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.keyStoreService,
      kSecAttrAccount as String: Self.keyStoreAccount,
    ]
  }

  private func handleKeyStore(call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isSupported":
      result(Self.biometricAuthenticationAvailable())
    case "hasWrappedDekCache":
      result(hasWrappedDekCache())
    case "storeWrappedDek":
      storeWrappedDek(call: call, result: result)
    case "readWrappedDek":
      readWrappedDek(result: result)
    case "clear":
      clearPendingRead()
      SecItemDelete(keyStoreQuery as CFDictionary)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func biometricAuthenticationAvailable() -> Bool {
    let context = LAContext()
    var error: NSError?
    let canEvaluate = context.canEvaluatePolicy(
      .deviceOwnerAuthenticationWithBiometrics,
      error: &error
    )
    return canEvaluate && context.biometryType != .none
  }

  private func hasWrappedDekCache() -> Bool {
    var query = keyStoreQuery
    query[kSecReturnAttributes as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
  }

  private func storeWrappedDek(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let typedData = call.arguments as? FlutterStandardTypedData,
      !typedData.data.isEmpty
    else {
      result(
        FlutterError(
          code: "invalid_argument",
          message: "Expected non-empty Uint8List.",
          details: nil
        )
      )
      return
    }
    // Like Android, a biometric-gated item: updating an existing item cannot
    // change its access control, so delete first, then add the new value.
    // biometryCurrentSet (and no userPresence) means the cache stops working
    // when the enrolled biometric set changes and a passcode alone cannot
    // unlock it, matching Android's strong-biometric-only rule.
    guard
      let accessControl = SecAccessControlCreateWithFlags(
        nil,
        kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        .biometryCurrentSet,
        nil
      )
    else {
      result(
        FlutterError(
          code: "store_failed",
          message:
            "Failed to create biometric access control. The device may have no passcode or enrolled biometrics.",
          details: nil
        )
      )
      return
    }
    SecItemDelete(keyStoreQuery as CFDictionary)
    var query = keyStoreQuery
    query[kSecAttrAccessControl as String] = accessControl
    query[kSecValueData as String] = typedData.data
    let status = SecItemAdd(query as CFDictionary, nil)
    if status == errSecSuccess {
      result(nil)
    } else {
      // Surface the Keychain status for diagnosis (e.g. under re-signed /
      // LiveContainer installs) without exposing any stored bytes.
      NSLog("Cipherbook quick unlock store failed: Keychain status %d", status)
      result(
        FlutterError(
          code: "store_failed",
          message: "Failed to store quick unlock key in Keychain.",
          details: status
        )
      )
    }
  }

  private func readWrappedDek(result: @escaping FlutterResult) {
    guard pendingReadResult == nil else {
      result(nil)
      return
    }
    let context = LAContext()
    context.localizedFallbackTitle = ""
    var error: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
      result(nil)
      return
    }
    readGeneration += 1
    let generation = readGeneration
    pendingReadResult = result
    context.evaluatePolicy(
      .deviceOwnerAuthenticationWithBiometrics,
      localizedReason: Self.quickUnlockReason
    ) { [weak self] success, error in
      if !success, let nsError = error as? NSError {
        NSLog(
          "Cipherbook quick unlock authentication failed: error %d",
          nsError.code
        )
      }
      DispatchQueue.main.async {
        guard let self, self.pendingReadResult != nil, self.readGeneration == generation else {
          return
        }
        let pending = self.pendingReadResult
        self.pendingReadResult = nil
        guard success else {
          pending?(nil)
          return
        }
        var query = self.keyStoreQuery
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        query[kSecUseAuthenticationContext as String] = context
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess {
          pending?(item as? Data)
        } else {
          NSLog("Cipherbook quick unlock read failed: Keychain status %d", status)
          pending?(nil)
        }
      }
    }
  }

  private func clearPendingRead() {
    readGeneration += 1
    let pending = pendingReadResult
    pendingReadResult = nil
    pending?(nil)
  }
}
