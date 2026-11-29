# Cipherbook

Cipherbook 是一个本地优先的 Android / Windows 密码库。密码库默认只以加密文件保存在当前设备，
不需要账号、云端服务或自建后端；需要多设备协作时，可在同一局域网内验证共同主密码后双向合并。
可选的自托管 VPS 和 Chromium 浏览器扩展用于跨网络同步与网页自动填充。

当前应用版本：`1.6.7`（以 [`pubspec.yaml`](pubspec.yaml) 为唯一来源）。

> 当前构建用于本地测试和自用验证。Android 仍使用 debug 签名，Windows 安装包尚无正式代码签名；
> iOS 尚未提供官方构建或安装包。正式分发前请先阅读
> [`docs/release.md`](docs/release.md) 中的阻断项。

## 功能概览

- 本地加密密码库：Argon2id + XChaCha20-Poly1305，主密码不会上传。
- 登录项与安全笔记：新增、编辑、搜索、复制、收藏、删除、文件夹和回收站；桌面端支持密码右键菜单，
  也可直接拖动密码到分类。
- TOTP：兼容已有验证器密钥和 `otpauth://totp` URI。
- 加密备份：`.pwv` 导入、导出、导入预览和异常文件恢复。
- 局域网同步：UDP 发现，验证共同主密码后收集并双向合并多台设备的数据。
  接收端完成合并后会显示同步成功提醒。
- VPS 远程同步核心：自托管 Go 服务端、设备配对、加密 revision 和客户端控制器接口已实现；
  主密码修改后的 key envelope 轮换、手动版本检测和 GitHub Release 自动升级脚本也已实现；
  真实设备端到端验收仍待完成。
- 浏览器自动填充：Chrome / Edge 扩展直接连接 VPS，以只读设备读取并解密密码库；
  用户点击登录项后填充用户名、密码和 TOTP，不自动提交。
- Bitwarden 数据桥接：未加密 JSON / CSV 导入导出、重复候选人工核验、来源 ID 回写，
  并可按 Bitwarden 基线只导出缺失条目。
- 快速解锁：Android 强生物识别、Windows Hello；默认冷启动先验证一次主密码，也可逐设备开启
  “冷启动直接快速解锁”。
- 自动锁定、锁定时清理会话密钥，并尝试清理本应用复制到剪贴板的内容。

## 平台支持

| 平台 | 状态 | 说明 |
| --- | --- | --- |
| Windows 10/11 | 支持 | Flutter 桌面应用；Windows Hello + DPAPI 快速解锁 |
| Android 7.0+ / API 24+ | 支持 | Flutter 应用；快速解锁要求设备支持强生物识别 |
| Chrome / Edge 123+ | 开发中 | Manifest V3 扩展；本地构建已完成，尚未发布到扩展商店 |
| iOS / iPadOS | 规划中 | 尚无宿主工程、Keychain / Face ID、文件保存、局域网权限和签名配置 |

iOS 的当前边界和未来接入条件见 [`docs/ios.md`](docs/ios.md)。不要把 Android 或 Windows
产物描述为 iOS 支持，也不要使用未经确认的第三方签名包处理真实密码库。

## 快速开始

从源码运行：

```powershell
git clone https://github.com/boostemotion/codebook.git
cd codebook
flutter pub get
flutter run -d windows
```

Android 设备可通过 `flutter devices` 查看设备 ID，再执行：

```powershell
flutter run -d <device-id>
```

完整的工具链、Release 构建、ADB 安装和测试命令见
[`docs/development.md`](docs/development.md)。安装包命名和发布检查见
[`docs/release.md`](docs/release.md)。

## 文档导航

- [`docs/README.md`](docs/README.md)：文档索引和阅读顺序；
- [`docs/architecture.md`](docs/architecture.md)：分层、加密文件、同步和 Bitwarden 桥接；
- [`docs/security.md`](docs/security.md)：资产、信任边界、快速解锁和部署风险；
- [`docs/browser-extension.md`](docs/browser-extension.md)：浏览器扩展、只读设备、Passkey PRF 和安装入口；
- [`docs/development.md`](docs/development.md)：Windows、Android、测试和常见构建问题；
- [`docs/release.md`](docs/release.md)：版本、构建、产物校验和正式发布阻断项；
- [`docs/ios.md`](docs/ios.md)：iOS 未支持状态、所需工作和未来真机/上架路径；
- [`vps/README.md`](vps/README.md)：开发中的自托管 VPS 同步服务端；
- [`docs/remote-sync-client.md`](docs/remote-sync-client.md)：客户端远程同步密钥、文档和失败边界；
- [`vps/docs/protocol-v1.md`](vps/docs/protocol-v1.md)：VPS 同步 HTTP 协议草案；
- [`CONTRIBUTING.md`](CONTRIBUTING.md)：代码、测试、提交和 Pull Request 要求；
- [`SECURITY.md`](SECURITY.md)：安全漏洞的私密报告方式。

## 数据与安全

- 主密码通过 Argon2id 派生 256 位密钥加密密钥（KEK），默认参数为 64 MiB、3 次迭代、并行度 1。
- 每个密码库使用独立 DEK；DEK 由 KEK 包装，实际数据使用 XChaCha20-Poly1305 加密。
- 修改主密码会生成新的盐、KEK 和 DEK，并使用新参数重新加密密码库。
- 快速解锁只缓存经过设备保护包装的 DEK。Windows 在读取前会验证 Windows Hello；
  Android 使用 Android Keystore 中要求强生物识别的密钥。
- “冷启动直接快速解锁”只保存设备本地开关，不保存主密码或明文 DEK。
- 密码库写入采用临时文件、校验和 `.bak` 备份流程，避免直接覆盖最后一个可用文件。
- Android 禁用系统自动备份并设置 `FLAG_SECURE`，减少截图和最近任务泄露。

完整的威胁边界和已知取舍见 [`docs/security.md`](docs/security.md)。

## 局域网同步

1. 确保设备连接同一局域网，打开应用并解锁密码库。
2. 从任意一台设备进入“设备配对与同步”，输入所有设备共同使用的主密码。
3. 应用通过 UDP 发现设备，验证主密码证明，下载并合并已经加密的 `.pwv` 文档，再把合并结果写回各端。
4. 每台设备继续保留自己的密码库编号、KDF 参数和加密文件；主密码不在网络中直接传输。

同步按条目 ID 和更新时间合并，并保留删除标记；它不是云同步，也不提供中心服务器冲突仲裁。
Android 端依赖应用在前台且已解锁，锁定或进入后台后会停止监听。

## VPS 远程同步（开发中）

仓库的 [`vps/`](vps/) 目录已包含独立的 Go 服务端骨架：单账号多设备、一次性配对、设备撤销、
不可变加密 revision、parent hash 乐观并发、SQLite WAL 和纯 Go 静态 Linux 构建。
服务端只保存客户端生成的密文和不透明同步密钥信封，不接收主密码或明文密码条目。

服务端、Flutter 远程同步 core、`VaultController` 接口和 Prism UI 已实现，并通过 mock 服务端
测试覆盖双端合并、冲突、锁定、快速解锁、本地保存失败和设备撤销。真实
Windows / Android / VPS 端到端验收仍待完成，因此实际应用目前仍以本地密码库和局域网同步为主。
Windows / Android 的同步页可检测当前服务端与 GitHub 最新稳定 `vps-v*` Release；实际服务器升级
由 VPS 上的 `cipherbookd-update` 脚本执行，客户端不会远程修改服务器。
客户端格式见 [`docs/remote-sync-client.md`](docs/remote-sync-client.md)，协议、构建和部署边界见
[`vps/README.md`](vps/README.md)。

## Bitwarden 数据交换

### 向 Bitwarden 补充缺失项

Bitwarden 的文件导入只会新增条目，不会按账号、网址或来源 ID 更新已有条目。
因此 Bitwarden 中已有数据时，不要直接再次导入 Cipherbook 的全量导出文件。推荐流程：

1. 在 Bitwarden 中导出当前密码库，得到未加密 JSON 或 CSV，作为基线。
2. 在 Cipherbook 的“导出”页面点击“核对 Bitwarden 并导出缺失项”。
3. 选择第 1 步的 Bitwarden 文件，Cipherbook 会核对账号、网址、邮箱/手机号、标题、
   密码和安全笔记内容。
4. 查看“已匹配”和“缺失”数量，再导出缺失 JSON 或缺失 CSV。
5. 只把这份缺失文件导入 Bitwarden。Bitwarden 已有条目不会被改动或删除。

Bitwarden 基线与 Cipherbook 中密码不同但账号相同时，会视为已经存在而不重复导出；
这类密码更新目前仍需在 Bitwarden 条目中单独修改。完全相同的 Cipherbook 记录只会导出一次。

### 从 Bitwarden 导入 Cipherbook

在 Bitwarden 中导出未加密 JSON，或使用 CSV 兼容格式，再从 Cipherbook 的“导入”页面导入。
应用会：

- 导入登录项、安全笔记、文件夹、收藏、TOTP 和可用的来源 ID；
- 从混合账号文本中提取手机号和邮箱别名；
- 按来源 ID、网站、账号别名、标题、密码和 TOTP 给出重复候选；
- 对每条候选要求人工选择“两边都保留”“用导入项替换本机”或“不导入这一条”；
- 对额外网址、自定义字段、Passkey、附件、密码历史和不支持的项目给出提示。

Bitwarden JSON/CSV 是明文凭据文件。导出前应用会二次确认；导入目标密码管理器后应立即删除交换文件。
Bitwarden 加密 JSON 不能直接导入，需要先在 Bitwarden 中导出未加密 JSON 或 CSV。

## 项目结构

```text
lib/models/       密码库、KDF、同步与 Bitwarden 交换模型
lib/services/     加密、存储、导入导出、TOTP、快速解锁和局域网同步
lib/state/        VaultController、会话锁定、导入计划和合并编排
lib/presentation/ 默认 Prism 前端、页面、主题和 Riverpod 桥接
lib/ui/           旧 Material 回退界面，仅由 CIPHERBOOK_FRONTEND_V2=false 启用
packages/prism_shell/ 响应式应用壳与导航
plugins/prism_ui/     Prism 组件、动效、形状和主题
android/          Android 宿主、Keystore、Biometric 和网络桥接
windows/          Windows 宿主、Windows Hello 和 DPAPI 桥接
packaging/        Windows IExpress 安装器
vps/              可选自托管远程同步服务端（Go，开发中）
browser-extension/ Chromium Manifest V3 自动填充扩展
docs/             架构、前端、设计、安全、开发和发布文档
test/             单元测试和 Flutter 流程测试
tool/             调试种子、图标和本地工具脚本
```

更多说明：

- [`docs/architecture.md`](docs/architecture.md)：整体分层和核心数据边界
- [`docs/frontend.md`](docs/frontend.md)：当前前端结构和旧界面回退方式
- [`docs/design/README.md`](docs/design/README.md)：视觉基线与截图索引
- [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)：Prism/FlClash 来源与许可证

## 开发与验证

```powershell
flutter analyze --no-pub lib test
flutter test --no-pub
```

浏览器扩展：

```powershell
cd browser-extension
npm run typecheck
npm test
npm run build
```

Windows 端默认打开 Chrome Web Store 搜索页。正式详情页可在构建时配置：

```powershell
flutter build windows --release --dart-define=CIPHERBOOK_BROWSER_EXTENSION_URL=https://chromewebstore.google.com/detail/...
```

发布前还需构建两个平台：

```powershell
flutter build apk --release --no-pub
flutter build windows --release --no-pub
```

贡献代码前请阅读 [`CONTRIBUTING.md`](CONTRIBUTING.md)。安全问题请按
[`SECURITY.md`](SECURITY.md) 的方式报告。

## 当前限制

- VPS 同步的 Flutter core、控制器和 Prism UI 已实现，但尚未完成真实设备联调、生产数据库迁移
  和弱 VPS 长时间运行验证；当前不应把开发中的 `vps/` 能力描述为经过生产验证的云同步服务。
- 浏览器扩展目前通过开发者模式加载；正式 Chrome Web Store / Edge Add-ons 发布、固定扩展 ID、
  真实 Windows Hello PRF 验收和第三方安全审计尚未完成。
- 旧的 VPS 开发数据库如果是在 key envelope 轮换字段加入前创建的，没有
  `keyRotationVerifier`，需要重新初始化后才能轮换 envelope。
- iOS 版本尚未工程化；Windows 不能直接完成 iOS 构建和签名，详见 [`docs/ios.md`](docs/ios.md)。
- Bitwarden 桥接只覆盖登录项、安全笔记及已列出的字段，不支持加密 JSON、Passkey、附件、
  银行卡、身份资料、Collections、额外网址和任意自定义字段。
- Android Release 目前使用 debug 签名，`applicationId` 仍是 `com.example.cipherbook`；
  正式发布前必须替换唯一 ID 并配置独立签名密钥。
- Windows 安装包尚未配置正式代码签名证书。
- 根项目尚未声明统一的整体许可证；内置 Prism 前端组件按 GPL-3.0 提供，发布或复用到其他
  产品前需要完成许可证兼容性审查，详见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)。
- 当前已有 `vps-v*` Tag 触发的 Linux VPS 二进制发布流程；Windows、Android 安装包和未来 macOS
  产物仍没有统一自动发布，iOS 签名、TestFlight 和 App Store 上传仍需 Apple 开发者凭据。
- 构建产物位于本地 `build/` 和 `dist/`，不提交到 Git；如需公开提供，应作为 GitHub Release
  附件单独发布。
