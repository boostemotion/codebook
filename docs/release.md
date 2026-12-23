# 发布流程

## 版本规则

`pubspec.yaml` 的 `version: 主版本.次版本.补丁版本` 是 Android、Windows、iOS
共享的唯一应用语义版本来源，三个平台必须一致。Android 的整数版本代码由语义版本自动计算，
不显示在文件名、安装信息或用户界面中。VPS（`vps-vX.Y.Z`）与浏览器扩展
（`browser-extension/package.json`）是各自独立的版本线，不随应用版本变化；
扩展构建时会把 `package.json` 的版本盖入产物 `manifest.json`，防止漂移。

- 修复问题：递增补丁版本；
- 新增兼容功能：递增次版本；
- 不兼容变更：递增主版本，并补充迁移说明；
- 每次重新打包都必须递增补丁版本；Android 隐藏的整数 `versionCode` 自动派生。

当前版本为 `1.6.18`。每次生成新的二进制包至少递增补丁版本，例如 `1.6.17`、`1.6.18`；
仅修改文档且不重新发布二进制时不必递增版本。

## 平台状态

- Windows 和 Android 是当前支持平台；iOS 为 Phase 1（未签名 SideStore 构建，未在真机验证）；
- Android Release 仍是 debug 签名，Windows 安装包仍未做正式代码签名；
- iOS 的未签名 IPA 是 SideStore/LiveContainer 重签名材料，不是 App Store 产物，
  以 `ios-v*` 标签单独发布到 GitHub Release（见 [`ios.md`](ios.md)），免费签名 7 天过期，须在 SideStore 刷新；
- VPS 的 `vps-v*` Tag 已有 GitHub Actions 发布流程；Windows 与 Android 安装包仍由已验证的
  本地工具链构建。

## Release 标签与产物契约

| 标签 | 含义 | 发布的产物 |
| --- | --- | --- |
| `vX.Y.Z` | 多平台正式版 | 必须同时附带 Android（`.apk`）、Windows（`.exe` 安装包）与 iOS（未签名 `.ipa`）产物；三者缺一不可 |
| `android-vX.Y.Z` | 仅 Android | `.apk` |
| `windows-vX.Y.Z` | 仅 Windows | `.exe` 安装包 |
| `ios-vX.Y.Z` | 仅 iOS | 未签名 `.ipa`（SideStore 重签名） |
| `ios-vX.Y.Z-phase1`、`vX.Y.Z-beta.N` 等带后缀标签 | 预览/阶段版 | 仅供测试，永不作为稳定更新推送 |
| `vps-vX.Y.Z` | VPS 服务端（独立版本线） | Linux amd64/arm64、`SHA256SUMS`、更新脚本 |

应用内更新检查（GitHub Releases JSON API）跳过草稿与 GitHub prerelease，
只接受纯 `vX.Y.Z`（全平台）与当前平台自己的前缀标签，且对应 Release 必须
带有当前平台的产物（Android `.apk` / Windows `.exe` / iOS `.ipa`）才视为可更新；
高版本但缺少本平台产物的 Release 不会覆盖较低的符合条件版本。
`vps-v*`、`ext-v*`、带后缀标签会被忽略。平台专用标签从不设为仓库 “Latest”。

更新检查的端点行为：JSON API 为主来源（未登录请求按 IP 限流，共享出口 IP
耗尽额度时返回 403）；识别到限流（`x-ratelimit-remaining: 0` 或响应正文提示限流）时，
自动回退到公开 Atom 订阅源 `releases.atom` 按同样的标签规则筛选（订阅源无产物列表，
回退结果不带匹配产物名）。回退也失败时只提示“接口暂时限流，请稍后再试”，
不展示裸状态码。API 返回 404 视为无 Release（空状态）。确实没有符合条件的
稳定版本时，工具页显示“暂无适用于本平台的稳定应用 Release”。

应用内下载安装（仅 Android/Windows，iOS 无自更新）：工具页可下载本平台产物，
下载地址只接受 GitHub 官方产物域名；下载前必须先取得可验证的 SHA-256，
来源为 GitHub 产物 `digest` 或 Release 中的 `SHA256SUMS` 清单，下载后逐字节校验，
不匹配或无校验来源一律拒绝（不静默安装：Android 交系统安装程序并由其校验同签名，
Windows 启动安装程序后由系统/UAC 决定；安装包目前未做代码签名，Windows 可能提示
未知发布者）。因此每个正式 Release 必须为 Android/Windows 产物附带
`SHA256SUMS`（格式 `<sha256>  <文件名>`），或确认上传产物带有 GitHub `digest`。

## 发布前检查

1. 确认 `README.md`、`CHANGELOG.md`、`docs/` 与实际功能一致。
2. 确认 `pubspec.yaml` 的语义版本已更新。
3. 确认没有提交密钥、真实密码库、Bitwarden 明文导出、`build/`、`dist/` 或 `release/`。
4. 执行静态分析和完整测试。
5. 构建 Android 与 Windows Release（如发 `vX.Y.Z` 多平台版，还须含 iOS 未签名 IPA）。
6. 生成安装包，记录大小和 SHA-256。
7. 在至少一台 Android 设备和一台 Windows 机器上验证启动、解锁、保存和升级。
8. 检查 Git 差异，再提交并推送。
9. 如果修改了平台表、iOS 状态或签名方式，同步检查 [`ios.md`](ios.md) 和 [`../SECURITY.md`](../SECURITY.md)。
10. 如果修改了 Prism 前端，检查 [`frontend.md`](frontend.md)、
    [`../THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) 和上游 `LICENSE` / `NOTICE`。

### 自动检查

```powershell
$env:PUB_CACHE = 'D:\DevTools\pub-cache'
flutter analyze --no-pub lib test
flutter test --no-pub
```

## Android Release

```powershell
$env:ANDROID_HOME = 'D:\DevTools\android-sdk'
$env:JAVA_HOME = 'D:\DevTools\jdk-17'
$env:PUB_CACHE = 'D:\DevTools\pub-cache'
$env:Path = "$env:JAVA_HOME\bin;$env:ANDROID_HOME\platform-tools;$env:Path"
flutter build apk --release --no-pub
```

构建成功后复制为版本化名称：

```powershell
Copy-Item `
  -LiteralPath 'build\app\outputs\flutter-apk\app-release.apk' `
  -Destination 'dist\Cipherbook-1.6.18-android.apk' `
  -Force
```

覆盖安装验证：

```powershell
$adb = 'D:\DevTools\android-sdk\platform-tools\adb.exe'
& $adb install -r 'dist\Cipherbook-1.6.18-android.apk'
& $adb shell dumpsys package com.example.cipherbook |
  Select-String -Pattern 'versionName=|versionCode='
```

## Windows Release

```powershell
cmd.exe /d /s /c ""D:\DevTools\VisualStudio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul && set "PUB_CACHE=D:\DevTools\pub-cache" && flutter build windows --release --no-pub"
```

生成 IExpress 安装包：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File packaging\windows\build_installer.ps1
```

打包脚本会验证 EXE 的 `FileVersion` 与 `pubspec.yaml` 一致。当前产物：

```text
dist\Cipherbook-1.6.18-windows-setup.exe
```

安装器行为：

- 首次安装由用户选择目录；
- 后续升级读取注册表、开始菜单和桌面快捷方式定位原安装目录；
- 检测 `cipherbook.exe` 是否正在运行；
- 等待 IExpress 输出大小稳定后才返回成功。

## 产物校验

```powershell
Get-Item `
  'dist\Cipherbook-1.6.18-android.apk', `
  'dist\Cipherbook-1.6.18-windows-setup.exe' |
  Select-Object FullName, Length, LastWriteTime

Get-FileHash -Algorithm SHA256 `
  'dist\Cipherbook-1.6.18-android.apk', `
  'dist\Cipherbook-1.6.18-windows-setup.exe'
```

## Git 提交与推送

```powershell
git status --short
git diff --check
git diff
git add -A
git commit -m "Release 1.6.18"
git push -u origin frontend-v2
```

`dist/` 和 `build/` 已被 `.gitignore` 排除。需要公开下载时，应把版本化安装包附到对应 GitHub Release，
不要强制加入 Git 历史。

## VPS Release

VPS 服务端使用独立标签，避免覆盖应用安装包 Release：

```powershell
git tag vps-v0.2.0
git push origin vps-v0.2.0
```

Tag 必须匹配 `vps-v主版本.次版本.补丁版本`。GitHub Actions 会运行 Go 测试、`go vet` 和更新脚本
回滚测试，然后发布：

- `cipherbookd-linux-amd64`
- `cipherbookd-linux-arm64`
- `SHA256SUMS`
- `update-cipherbookd.sh`

VPS Release 不设置为仓库的 “Latest” 应用版本。部署机安装一次 `update-cipherbookd.sh` 后，后续
使用 `sudo cipherbookd-update` 从该 Release 页面检测、下载并在失败时回滚。详细步骤见
[`../vps/docs/deployment.md`](../vps/docs/deployment.md)。

## 正式发布前的阻断项

当前构建仍属于本地测试发布：

- Android `applicationId` 是 `com.example.cipherbook`；
- Android Release 使用 debug 签名；
- Windows 安装包没有正式代码签名；
- iOS 只有未签名 SideStore 构建（7 天免费签名），没有商店签名与正式分发渠道；宿主工程、CI 与真机验收状态见 [`ios.md`](ios.md)；
- 根项目尚未声明统一的整体许可证，且内置 Prism 前端组件为 GPL-3.0；
- 没有 Windows / Android 的公开自动构建与安装包发布流水线；
- Flutter 已提示未来需要升级 Gradle、AGP 和 Kotlin 版本。

在解决签名、唯一应用 ID、依赖升级、整体许可证方案和发布自动化之前，不应把当前 APK
描述为可公开发布的正式商店版本。
