# 安全模型

Cipherbook 处理高价值凭据。本文说明已经实现的保护、明确不覆盖的风险，
以及快速解锁和局域网同步的安全取舍。

> 本项目尚未提供可公开验证的独立安全审计或渗透测试报告。不要把“使用了加密算法”
> 等同于“已经通过安全认证”。

## 主要资产

- 用户主密码；
- 密码库 DEK 和 KEK；
- 登录项中的账号、密码、网址、备注和 TOTP 密钥；
- Bitwarden 明文交换文件；
- 局域网设备身份、访问 token 和配对记录；
- VPS 设备 token、同步密钥信封、远程 revision 和本机 `syncDEK` 缓存；
- 快速解锁缓存和冷启动偏好。

## 静态数据保护

密码库保存在应用支持目录的 `vault.pwv`。核心密钥链是：

```text
主密码 -> Argon2id -> KEK
随机 DEK -> 由 KEK 包装
VaultData -> 由 DEK + XChaCha20-Poly1305 加密
```

默认 Argon2id 参数为 64 MiB 内存、3 次迭代和并行度 1。KEK 和 DEK 都是 256 位。
文档使用认证附加数据（AAD）绑定密码库 ID、key generation 和 revision。

修改主密码会重新生成盐、KEK 和 DEK，而不是只替换一个口令字段。主密码遗失后没有恢复后门，
只能依靠已知密码、已有导出文件或用户自行保存的备份。

## 会话与锁定

- 解密数据只存在于当前进程内存。
- 锁定会清空控制器中的条目、DEK 和 KEK。
- 自动锁定时间可选 1、2、5 或 15 分钟，默认 2 分钟。
- 切换到其他窗口时保持当前会话，方便复制密码后粘贴；应用进入后台、窗口隐藏或自动锁定计时到期后会主动锁定。
- 复制密码后 30 秒会尝试清空剪贴板；锁定或退出时也会尝试清理本应用写入的内容。
- Android 设置 `FLAG_SECURE`，阻止常规截图和最近任务缩略图。
- Android Manifest 设置 `allowBackup="false"`，避免系统云备份复制应用私有数据。

进程内存仍可能受到恶意调试器、内核级恶意软件、注入或内存转储影响。应用无法防御已经取得
操作系统管理员/root 权限的攻击者。

## 快速解锁

快速解锁缓存的是经过平台保护的 KEK，不保存主密码。

### Windows

- 缓存文件位于当前用户的 LocalAppData。
- 缓存使用当前 Windows 用户范围的 DPAPI 保护。
- 读取缓存前调用 Windows Hello 验证。
- 如果 Windows Hello 取消、失败或不可用，快速解锁返回失败，必须使用主密码。
- “冷启动直接快速解锁”默认关闭；开启后仍要求 Windows Hello 成功。

DPAPI 不能抵御已经完全控制当前 Windows 用户会话的攻击者。系统账户被入侵时，
密码库的本地保护边界也会降低。

### Android

- 包装密钥位于 Android Keystore。
- 使用 AES-GCM，并要求强生物识别认证。
- 生物识别录入发生变化时，旧 Keystore 密钥会失效。
- 设备 PIN、图案或弱生物识别不用于快速解锁。
- 快速解锁失败时不会回退到明文 DEK 或主密码缓存。

### iOS

当前版本没有 iOS 宿主工程，也没有 Keychain、Face ID / Touch ID 或系统认证桥接。
任何第三方重签版本都不在本项目的安全支持和发布范围内。

“冷启动直接快速解锁”只保存布尔偏好。关闭快速解锁时会删除平台包装密钥并关闭该偏好。

## 局域网同步

局域网同步只在应用解锁并主动开启分享时运行。安全边界包括：

- UDP 仅用于局域网发现；
- 发现信息包含设备名、密码库 ID、版本、KDF 参数和 challenge，不包含主密码；
- 主密码验证通过 HMAC-SHA256 challenge proof 完成，主密码本身不发送；
- 传输内容是已经加密的 `.pwv` 文档；
- 已配对设备使用随机 device ID 和 access token；
- 请求有超时和 16 MiB 文档大小上限；
- 锁定或进入后台会停止 HTTP 分享与发现。

传输层是局域网 HTTP，因此同网段观察者可能看到设备地址、端口和协议元数据。
应用依赖密码库自身的加密和 HMAC 认证保护内容，不应把端口映射到公网，也不应在不可信公共 Wi-Fi
上执行同步。当前实现没有证书固定、跨公网穿透或中心服务器吊销机制。

## VPS 远程同步服务端（开发中）

`vps/` 服务端只保存客户端生成的密文、不可变 revision 元数据、不透明同步密钥信封和带 pepper
的设备 token 哈希。它不接收主密码、KEK、sync KEK、明文 DEK 或明文密码条目。

Flutter 客户端 core、`VaultController` 和 Prism UI 已经接入同一协议，但真实设备联调和独立
审计仍未完成。客户端使用独立远程盐派生 `syncKEK`，只在成功验证主密码或快速解锁本机会话后
打开 key envelope；设备 token 和 `syncDEK` 缓存均由当前会话 KEK 包装，AAD 绑定服务端 URL、
账号 ID、设备 ID 和 key generation。锁定会清零内存密钥并丢弃过期会话的网络结果。细节见
[`remote-sync-client.md`](remote-sync-client.md)。

- 公网部署必须经 HTTPS 反向代理，`cipherbookd` 默认只监听 `127.0.0.1:8787`；
- 首次账号初始化使用独立 bootstrap secret；
- 配对码 10 分钟有效且只能使用一次；
- `CIPHERBOOK_TOKEN_PEPPER` 至少 32 字节，首次配对其他设备后不得无计划更换；
- SQLite、blob 和备份仍包含敏感密文与设备元数据，必须限制目录权限；
- 当前没有真实设备联调、独立安全审计、垃圾回收或管理员恢复流程。主密码修改后的 envelope
  轮换已经实现，但旧的开发数据库没有保存 `keyRotationVerifier`，需要重新初始化后才能使用
  该能力。

因此这部分目前只属于开发能力，不能描述为经过生产验证的云同步。协议和部署边界见
[`../vps/docs/protocol-v1.md`](../vps/docs/protocol-v1.md) 与
[`../vps/docs/deployment.md`](../vps/docs/deployment.md)。

## 浏览器扩展

浏览器扩展是独立的 VPS 设备，默认只获得 `vault:read` 能力。它不依赖 Windows 客户端，也不能
通过 Native Messaging 读取桌面应用内存。

- VPS 只接收设备配对、key envelope 读取、head 读取和 revision 下载；
- 浏览器设备不能上传 revision、生成配对码、撤销其他设备或轮换 key envelope；
- 持久化的设备 token 由 `syncKEK` 包装；明文 token、`syncDEK` 和解密密码库只进入
  `chrome.storage.session`；
- 快速解锁使用本机 Passkey PRF 派生包装密钥，主密码、指纹和 PRF 输出均不上传；
- PRF 不支持或验证失败时回到主密码，不生成明文降级缓存；
- 内容脚本只获得用户当前选择的单条凭据，不接触完整密码库；
- 只在 HTTPS 或 loopback HTTP 页面填充，不自动提交；
- 关闭“网页密码框旁显示”会移除扩展的全站可选权限。

扩展仍属于本机代码。能够修改浏览器配置、扩展包或当前用户会话的恶意软件，可以尝试读取扩展
页面和会话数据。Chrome Web Store / Edge Add-ons 发布、固定扩展 ID、真实验证器测试和第三方
安全审计完成前，不应把浏览器扩展描述为生产级密码管理器。详见
[`browser-extension.md`](browser-extension.md)。

## Bitwarden 数据交换

Bitwarden JSON/CSV 交换文件是明文凭据：

- 导出前有二次确认；
- 文件可由任何获得它的人直接读取；
- 不应提交到 Git、云盘公开目录、聊天记录或工单；
- 导入目标管理器后应立即删除；
- `.pwv` 仍是 Cipherbook 设备间推荐的迁移格式。

Bitwarden 加密 JSON 暂不支持，因为当前桥接不实现 Bitwarden 云端密钥体系。

## 部署与发布风险

- Android Release 当前使用 debug 签名，`applicationId` 仍是 `com.example.cipherbook`。
- Windows 安装包当前没有正式代码签名证书，系统可能显示未知发布者。
- iOS 当前没有官方构建、签名和安装渠道；不要把第三方签名工具提供的可用性当作项目保证。
- Git 仓库不得包含 `.jks`、`.keystore`、`key.properties`、私钥或真实测试密码库。
- Release 产物应从已验证的同一源码版本构建，并核对版本号、构建号和哈希。
- 正式公开发布前需要唯一 Android ID、独立签名、Windows 代码签名、审计和漏洞响应流程。

## 不在保护范围内

- 已 root / 越狱且被完全控制的设备；
- 操作系统、Flutter 引擎或依赖供应链被攻破；
- 用户主动导出明文、复制密码或截图；
- 用户遗失主密码、设备损坏且没有备份；
- 恶意输入法和无障碍服务读取用户输入；
- 公网暴露的局域网同步端口；
- 第三方 iOS 重签、证书吊销、签名过期或 Apple 账户限制；
- 未经审计的自定义修改版 APK 或 Windows 二进制。

## 报告安全问题

请勿在公开 Issue 中粘贴密码库、主密码、TOTP 密钥、设备 token 或可复现的真实凭据。
报告方式见仓库根目录的 [`SECURITY.md`](../SECURITY.md)。
