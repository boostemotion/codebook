# iOS 支持状态（Phase 1：SideStore 未签名构建）

## 当前结论

截至 `1.6.16`，仓库已经包含标准 Flutter iOS 宿主工程（`ios/`），目标是
**免费 Apple ID + SideStore 侧载**，不需要 App Store 发布，也不需要付费
Apple Developer Program 账号。

这仍是 Phase 1：代码和 CI 已就位，但**尚未在真实 iPhone 上验证**（开发主机为
Windows，无法编译或安装 iOS 应用）。在完成本文“验收条件”之前，不要描述为
“已支持 iOS”或可长期日常使用的安装包。

## 已实现

### 宿主工程

- `ios/Runner`、Xcode workspace/project、scheme 与启动屏由当前 Flutter
  模板生成（`flutter create --platforms=ios`），Bundle ID 沿用 Android 的
  `com.example.cipherbook`。
- 版本号由 `pubspec.yaml` 通过 `$(FLUTTER_BUILD_NAME)` / `$(FLUTTER_BUILD_NUMBER)`
  注入，与 Android/Windows 一致。
- App 图标是 Cipherbook 规范图标的 iOS 全幅裁切版（蓝色 `#2563EB` 底、白锁、
  蓝钥匙孔，与 Android/Windows 同源，1024 图标不透明、无预圆角）；
  `Contents.json` 中每个尺寸都由 `tool/create_ios_icons.ps1` 从同一几何生成。

### 原生桥接（`ios/Runner/AppDelegate.swift`）

与 Android/Windows 共用同一组 MethodChannel 契约：

- `dev.codex.cipherbook/device_identity` / `getName`：返回
  `UIDevice.current.name`，为空时回退 `iPhone`（Dart 侧还有同样的回退）。
- `dev.codex.cipherbook/device_key_store`：用 iOS Keychain 保存快速解锁缓存，
  条目带 `biometryCurrentSet` 访问控制（且为“设备解锁时可用、仅本设备”）：
  - 生物识别集合变化后旧缓存失效；
  - 不提供设备密码回退，与 Android“只接受强生物识别”一致；
  - `readWrappedDek` 先用 `LocalAuthentication` 做 Face ID / Touch ID 认证，
    取消、失败或无缓存时返回 `null`，与 Android/Windows 行为一致；
  - 缓存内容是与 Android/Windows 相同的“主密码派生的 KEK”（wrapped DEK），
    不是主密码本身；
  - 无生物识别/无原生实现时，Dart 侧回退为“不支持快速解锁”，主密码解锁不受影响。
- `dev.codex.cipherbook/lan_network`：iOS 上为 no-op。Dart 侧本来就只在 Android
  调用该通道（Android 的 MulticastLock）；iOS 的局域网发现使用 UDP 广播 +
  HTTP，不需要等价锁，也不引入多播 entitlement。

不需要额外原生插件（没有引入 `local_auth` 等依赖），Keychain 使用默认
keychain-access-group，因此 SideStore 重签名无需额外 entitlement。

### Info.plist 权限声明（只加代码实际需要的）

- `NSFaceIDUsageDescription`：快速解锁使用面容/触控识别时必需。
- `NSLocalNetworkUsageDescription`：局域网同步的 UDP 广播发现和本机 HTTP
  服务会触发 iOS 的本地网络权限提示。
- **没有**加入 `NSBonjourServices`：代码使用自有 UDP 广播协议（端口
  `45821`），不使用 Bonjour/mDNS。
- **没有**加入 ATS 例外（`NSAllowsLocalNetworking` 等）：Dart 的
  HttpClient 直连 socket，不经过系统 ATS；是否需要额外配置须在真机验证后决定。

### Liquid Glass（仅 iOS）

- `lib/presentation/app/cipherbook_prism_app.dart` 仅在
  `defaultTargetPlatform == TargetPlatform.iOS` 时开启 `liquidGlass`；
  Android/Windows 保持关闭，桌面行为不变。
- `packages/prism_shell` 的 `FrontendShellApp` 在系统“减弱动效”
  （`MediaQuery.disableAnimations`）或设置 `reduceMotion` 时自动关闭玻璃效果。
  iOS 的“减弱透明度”目前没有 Flutter 层可用的开关，未做特殊处理。

### Face ID 快速解锁与 LiveContainer

快速解锁的可达路径（仅 iOS 显示面容识别入口，Android/Windows 保持原标签与行为）：

1. **第一次解锁必须用主密码**：新建密码库、冷启动首次进入、以及关闭
   “冷启动直接快速解锁”时，都先输主密码；Face ID 不会在本地密码库/密钥存在前尝试。
2. 首次主密码解锁（包括经 VPS 配对加入）成功后、以及日后在“工具”页的
   「面容识别快速解锁」卡片中，都可以开启。工具页对话框还可关闭快速解锁、
   开关“冷启动直接快速解锁”（开启后冷启动可直接用面容识别，无需先输主密码）。
3. 锁定后/冷启动（已开启且满足上述配置时）解锁页会显示「使用面容识别快速解锁」；
   每次解锁只有一个系统确认框，且仅在用户点按该按钮时触发。启动时 bootstrap 只检查
   一个不带访问控制的“存在标记”条目来判断是否已开启，不触碰受生物识别保护的条目，
   因此打开/切回应用不会弹面容识别，自动锁定策略不变。读取时用单个
   `SecItemCopyMatching` 求值 ACL（不再先单独调用系统认证再读 Keychain，避免一次操作弹两次）。
   旧版本已开启过但没有存在标记的安装，升级后在工具页会显示未开启，重新开启一次即可（无密钥数据丢失）。
4. 设备没有录入面容或系统不支持时，工具页会给出说明，开启入口不可用，
   主密码解锁照常工作。

密钥安全性不变：Keychain 条目仍为 `biometryCurrentSet` + 仅设备解锁时可用，
没有静默的设备密码回退；失败只返回可操作的中文提示，不记录被包裹的密钥字节。

**LiveContainer 未验证**：本仓库没有在 LiveContainer 中运行或验证 Face ID 的记录，
以下都需要在真实设备上确认：LocalAuthentication 弹窗在容器内是否正常出现、
Keychain 在重签名/容器迁移后是否保留（默认 keychain group 下，旧缓存可能读不到，
表现为“尚未开启”，在工具页重新开启即可恢复，不要假设缓存必然保留）、
以及重签名后 7 天签名刷新是否使缓存失效。免费签名仍为 **7 天过期**，
须在 SideStore 中刷新；刷新/重装后如快速解锁变为未开启，按上面第 1–2 步重新开启。

### CI：未签名 IPA（GitHub Actions）

`.github/workflows/build-ios-sidestore.yml`（手动触发、`main` 分支相关路径变更或
`ios-v*` 标签推送时）：

1. 在 macOS Runner 上 `flutter pub get`、静态分析和测试；
2. `flutter build ios --release --no-codesign` 生成未签名 `.app`；
3. 打包为 `Cipherbook-<version>-ios-unsigned.ipa` 并作为 artifact 上传（保留 7 天）。

打 `ios-vX.Y.Z` 标签时，工作流先校验标签版本号必须与 `pubspec.yaml` 一致，
随后把同一 IPA 发布到 GitHub Release（`--latest=false`，永不设为 Latest；
带后缀如 `ios-vX.Y.Z-phase1` 的标签发布为 prerelease，应用内稳定更新检查不会推送它）。
纯 `vX.Y.Z` 多平台标签才按契约同时包含 Android/Windows/iOS 产物，详见
[`release.md`](release.md) 的标签与产物契约。

工作流不使用任何证书、provisioning profile 或 secret；当前构建已在 macOS runner 上通过，
未签名 IPA 会随 workflow artifact 归档。

## SideStore 安装（免费 Apple ID）

1. 也可以直接在 GitHub Release 下载已构建的
   `Cipherbook-<version>-ios-unsigned.ipa`（由 `ios-v<version>` 或
   `ios-v<version>-phase1` 预发布标签发布，带后缀者为 prerelease）；
   或从 GitHub Actions 的 `cipherbook-ios-unsigned` artifact 下载并解压 `.ipa`。
2. 把 `.ipa` 传到 iPhone，在 SideStore 中选择该文件进行安装；SideStore 会用
   你的免费 Apple ID 现场签名（无需付费开发者账号、无需 App Store）。
3. **免费签名 7 天过期**：到期后 app 无法打开，必须在 SideStore 中刷新/重装
   签名（SideStore 可在后台自动刷新，但前提是满足其刷新条件）。
4. 首次启动如果手机没有本地密码库，点“从已有 VPS 同步”，输入 VPS 地址、配对码
   和已有密码库主密码；应用会在本机建立密钥容器并立即配对合并远程密码库。随后按
   系统提示允许本地网络（局域网同步时）和面容/触控识别（快速解锁时）。
5. 也可在 Mac 上本地构建：装好 Xcode + Flutter 后在仓库根目录执行
   `flutter build ios --release --no-codesign`，把
   `build/ios/iphoneos/Runner.app` 打成 `Payload/*.app` 的 zip 即为未签名 IPA，
   再交给 SideStore 安装。

_bundle ID 提示_：若 `com.example.cipherbook` 与已有侧载冲突，在 Xcode 中把
Runner 的 Bundle Identifier 改成你自己的唯一值（例如 `com.example.cipherbook.<你的后缀>`），
SideStore 重签名时也会处理应用标识。

## 已知限制（Phase 1 未解决，需真机验证或后续迭代）

- **导出流程**：`file_selector` 的 iOS 实现不支持当前使用的
  `getSaveLocation`（桌面保存对话框），`.pwv` 与 Bitwarden JSON/CSV 导出在
  iOS 上会失败；导入（`openFile`）可用。后续方案：在 `lib/services/` 增加
  系统分享面板（临时文件 + `UIActivityViewController`）导出，需单独设计与测试。
- **未真机验证**：macOS 编译、Keychain + Face ID、本地网络权限弹窗、UDP 广播
  在 iOS 上是否被系统放行、HTTP 局域网传输、前后台切换和自动锁定遮罩都未验证。
- **布局**：Prism 移动端分支已包含 iOS（`TargetPlatform.iOS`），但安全区、键盘
  和窄屏只在 iOS 模拟器/真机上验证后才算数；不要假设桌面交互在 iPhone 上成立。
- **隐私遮罩**：iOS 没有 Android `FLAG_SECURE` 的等价公开开关，后台/任务切换器
  遮罩仍需单独实现与验证。
- **图标**：已替换为规范 Cipherbook 图标（见上），实际显示效果待真机/SideStore 安装后目视验证。
- 仓库里不要提交 `build/`、`dist/`、证书、provisioning profile 或签名密钥。

## 验收条件（全部完成后才可称为“支持 iOS”）

1. CI 的未签名构建成功产出 IPA，且至少一台真实 iPhone 经 SideStore 安装成功；
2. 创建密码库、重启解锁、自动锁定、迁移后快速解锁（Face ID/Touch ID）通过，
   生物识别变化后旧缓存失效；
3. `.pwv` 与 Bitwarden JSON/CSV 导入及导出通过（含取消流程）；
4. Android、Windows 与 iOS 之间局域网同步双向通过；
5. 锁屏、切后台、取消权限、网络中断时行为明确且不泄露数据；
6. 本文档记录实际安装渠道、7 天签名刷新要求和已知限制。
