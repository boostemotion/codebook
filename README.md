# Cipherbook / 密码本

本地优先的 Windows / Android 加密密码库，支持局域网同步、可选的自托管 VPS 同步和
Chromium 浏览器自动填充。密码默认只保存在当前设备，主密码不会直接上传到服务器。

| 组件 | 当前版本 | 状态 |
| --- | --- | --- |
| Windows / Android 应用 | `1.6.17` | 可用，自用测试版 |
| 自托管 VPS 服务端 | `0.2.1` | 可用，自托管单账号 |
| Chrome / Edge 扩展 | `0.1.1` | 可用，开发者模式加载 |

> Android 目前使用 debug 签名，Windows 安装包尚未配置正式代码签名，浏览器扩展尚未上架。
> 正式公开分发前请阅读 [`docs/release.md`](docs/release.md)。

## 核心能力

- **本地加密**：Argon2id + XChaCha20-Poly1305，主密码和明文密码库不会离开设备。
- **完整密码库**：登录项、安全笔记、分类、收藏、回收站、搜索、排序和密码生成器。
- **TOTP**：兼容现有验证器密钥和 `otpauth://totp` URI。
- **备份与恢复**：加密 `.pwv` 导入导出、导入预览、备份校验和损坏文件恢复。
- **快速解锁**：Windows Hello、Android 强生物识别；冷启动策略可按设备设置。
- **局域网同步**：自动发现设备，验证共同主密码后双向合并；不依赖外部服务器。
- **VPS 同步**：一次性配对、多设备撤销、不可变加密 revision 和冲突合并。
- **浏览器自动填充**：按完整 origin 匹配，用户选择条目后填充用户名、密码和 TOTP。
- **Bitwarden 桥接**：支持未加密 JSON / CSV，重复候选人工核验和仅导出缺失项。
- **应用更新检查**：工具页读取安装版本，并经 GitHub Releases JSON API 检查本平台的稳定应用 Release（纯 `vX.Y.Z` 全平台版，或当前平台的 `android-v`/`windows-v`/`ios-v` 平台版，且须带本平台产物）；VPS 与浏览器扩展使用各自独立的版本线。

## 平台支持

| 平台 | 状态 | 说明 |
| --- | --- | --- |
| Windows 10/11 | 支持 | Flutter 桌面应用；Windows Hello + DPAPI 快速解锁 |
| Android 7.0+ / API 24+ | 支持 | Flutter 应用；快速解锁要求强生物识别 |
| Chrome / Edge 123+ | 可用 | Manifest V3；当前通过“加载已解压的扩展程序”使用 |
| 自托管 Linux VPS | 可用 | Go + SQLite；支持 systemd 和 GitHub Release 升级 |
| iOS / iPadOS | Phase 1（未验证） | 已有宿主工程、Keychain + Face ID 桥接和未签名 IPA 的 SideStore 侧载路径；免费签名 7 天过期，待真机验证 |

iOS 的边界和后续路径见 [`docs/ios.md`](docs/ios.md)。

## 快速开始

### 从源码运行

```powershell
git clone https://github.com/boostemotion/codebook.git
cd codebook
flutter pub get
flutter run -d windows
```

Android 设备：

```powershell
flutter devices
flutter run -d <device-id>
```

构建、ADB 安装、常见问题和发布流程统一记录在
[`docs/development.md`](docs/development.md) 与 [`docs/release.md`](docs/release.md)。

### 安装浏览器扩展

```powershell
cd browser-extension
npm ci
npm run build
```

打开 `chrome://extensions` 或 `edge://extensions`，启用开发者模式，选择
`browser-extension/dist` 作为“加载已解压的扩展程序”。首次使用需要在已解锁的
Windows / Android 客户端生成一次性配对码。

扩展按协议、主机和有效端口组成的完整 `origin` 隔离账号。例如：

```text
https://panel-a.example.com:8443
https://panel-b.example.com
```

两者不会互相匹配。相同 origin 下标题、用户名和网址可继续用搜索框过滤。

## 多设备同步

### 局域网同步

1. 将所有设备连接到同一局域网并解锁密码库。
2. 进入“设备配对与同步”，输入各设备共同使用的主密码。
3. 应用通过 UDP 发现设备，验证主密码证明并双向合并数据。
4. 每台设备保留自己的密码库编号、KDF 参数和加密文件。

局域网同步以前台、已解锁设备为边界，不提供云端冲突仲裁。

### 自托管 VPS

[`vps/`](vps/) 提供单账号、多设备的 Go 服务端：

- 服务端只保存加密 revision、内容寻址 blob 和不透明同步密钥信封；
- 设备 token 以加 pepper 的哈希保存；
- 支持配对码、设备撤销、能力控制和当前设备名称更新；
- 支持 `vps-vX.Y.Z` GitHub Release 与带校验、备份、回滚的升级脚本；
- 不兼容 Bitwarden / Vaultwarden API。

部署、协议和限制见 [`vps/README.md`](vps/README.md)、
[`vps/docs/deployment.md`](vps/docs/deployment.md) 和
[`vps/docs/protocol-v1.md`](vps/docs/protocol-v1.md)。

## 安全模型

- 主密码通过 Argon2id 派生 KEK；默认参数为 64 MiB、3 次迭代、并行度 1。
- 每个密码库使用独立 DEK，数据通过 XChaCha20-Poly1305 加密。
- 修改主密码会生成新的盐、KEK 和 DEK，并重新加密密码库。
- 快速解锁只缓存设备保护的 DEK；主密码和明文 DEK 不写入快速解锁文件。
- 密码库保存采用临时文件、完整性校验和 `.bak` 备份，避免直接覆盖最后一个可用文件。
- Android 禁用自动备份并设置 `FLAG_SECURE`，减少截图和最近任务泄露。
- 浏览器扩展以 `vault:read` 设备连接 VPS，按完整 origin 校验后才填充，不自动提交表单。
- 锁定时会清理会话密钥，并尽力清理本应用写入剪贴板的内容。

完整威胁模型和已知取舍见 [`docs/security.md`](docs/security.md)。

## 项目结构

```text
lib/models/           密码库、同步、版本和 Bitwarden 交换模型
lib/services/         加密、存储、同步、导入导出和更新检查
lib/state/            会话、锁定、合并和应用状态
lib/presentation/     默认 Prism 前端与响应式页面
packages/prism_shell/ 可复用应用壳和导航
plugins/prism_ui/     Prism 组件、主题和动效
android/              Android 宿主、Keystore、Biometric 和局域网桥接
windows/              Windows 宿主、Windows Hello、DPAPI 和设备身份
vps/                  Go 自托管同步服务端
browser-extension/    Chromium Manifest V3 自动填充扩展
packaging/            Windows 安装器
docs/                 架构、前端、安全、开发、发布和协议文档
test/                 Flutter 单元测试与界面流程测试
```

## 开发与验证

Flutter：

```powershell
flutter pub get
dart format --output=none --set-exit-if-changed lib test
flutter analyze --no-pub lib test
flutter test --no-pub --concurrency=1
```

Go VPS：

```powershell
cd vps
go test ./...
go vet ./...
```

浏览器扩展：

```powershell
cd browser-extension
npm ci
npm run typecheck
npm test
npm run build
```

提交代码前请阅读 [`CONTRIBUTING.md`](CONTRIBUTING.md)。安全问题请按
[`SECURITY.md`](SECURITY.md) 的私密流程报告，不要在 Issue 中提交真实凭据。

## 目前不承诺

- Windows、Android 安装包尚未正式签名，Android `applicationId` 仍为开发值。
- iOS 仅有 Phase 1 的未签名 SideStore 构建路径，尚未在真实 iPhone 上验证；导出流程仍待实现。
- 浏览器扩展尚未上架商店，也未完成固定扩展 ID、商店披露和第三方安全审计。
- VPS 为单账号自托管版本，不支持多账号、Web 管理、集群、高可用或自动 blob 垃圾回收。
- VPS 已完成基本 Windows / Android 自托管联调，但长时间压力、故障恢复、生产迁移演练和
  独立安全审计仍待补充。
- Bitwarden 桥接不支持加密 JSON、Passkey、附件、银行卡、身份资料、Collections 或任意扩展字段。
- 根项目尚未声明统一许可证；Prism 前端组件按 GPL-3.0 提供，复用或分发前必须完成许可证审查。

## 文档

- [`docs/README.md`](docs/README.md)：文档索引和推荐阅读顺序
- [`docs/architecture.md`](docs/architecture.md)：分层、加密文件和数据流
- [`docs/security.md`](docs/security.md)：威胁模型和信任边界
- [`docs/frontend.md`](docs/frontend.md)：Prism 前端结构
- [`docs/browser-extension.md`](docs/browser-extension.md)：扩展权限、配对和填充边界
- [`docs/remote-sync-client.md`](docs/remote-sync-client.md)：VPS 客户端密钥和冲突处理
- [`docs/development.md`](docs/development.md)：本地开发与构建
- [`docs/release.md`](docs/release.md)：版本、产物和发布检查
- [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)：第三方来源与许可证

## 许可证

本仓库当前没有统一的项目级许可证。内置的 `packages/prism_shell/` 和
`plugins/prism_ui/` 按各自目录中的 GPL-3.0 许可证提供；在使用、修改或再分发前请阅读
[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)。
