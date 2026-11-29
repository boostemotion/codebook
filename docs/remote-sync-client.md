# Cipherbook VPS 客户端同步

## 当前状态

Flutter 客户端已经实现可由 Windows / Android 共用的 VPS 同步核心和
`VaultController` 接口：

- 初始化单账号、配对其他设备、查看和撤销设备；
- 下载远端加密 revision、与本地 `VaultData` 合并、上传新 revision；
- `409 revision_conflict` 自动重新下载、合并并重试；
- 手动同步和可持久化的自动同步开关；
- 锁定、快速解锁、本地保存失败、revision 回退和已知 revision 被改写时的防护。

Prism UI 已提供 VPS 创建账号、手动加入已有同步、解锁同步密钥、立即同步、自动同步、配对码和
设备撤销入口，并可手动检测服务端是否有新的稳定 GitHub Release。设备名称由 Windows 计算机名
或 Android 系统设备名自动生成，读取失败时才回退到平台名称，不能在配对弹窗中修改。Windows /
Android 已完成基本自托管 VPS 联调；长时间压力、故障恢复、生产迁移和独立安全审计仍待补充。

`VaultController` 只有在构造时显式注入 `RemoteSyncService` 才启用远程状态读写；正式应用入口
现在使用 `FileRemoteSyncStateStore` 注入该服务。未配置远程同步时不会发起 VPS 网络请求；已配置
时，状态文件读取、显式同步、自动同步和远端密钥解锁按当前会话安全边界执行。

打开“已配对设备”时会再次读取当前设备身份，并调用 VPS 的
`PATCH /v1/devices/current` 校准服务端保存的名称。该接口只允许修改当前设备，不能借机修改
其他设备；旧服务端尚未升级时，客户端会保留本机新名称且不阻塞同步，服务端升级后刷新列表
即可修复已有配对记录。

## 与本地密码库的边界

VPS 同步不会替换或改写本地 `.pwv` 的密钥体系：

```text
本地 vault.pwv
  主密码 + 本机 KDF 盐
  -> 本机 KEK
  -> 包装本机 DEK

VPS 远程文档
  主密码 + 独立远程同步盐
  -> syncKEK
  -> 包装随机 syncDEK
  -> 加密 VaultData JSON
```

本地 KEK、本地 DEK、`syncKEK` 和 `syncDEK` 是四组独立用途的密钥。服务端不接收主密码、
本地 KEK/DEK、`syncKEK`、明文 `syncDEK` 或明文密码条目。

## 远程同步状态

客户端把远程账号状态保存在应用支持目录的 `remote-sync-state.json`：

- 服务端 URL、账号 ID、设备 ID 和显示名称；
- 不透明 key envelope；
- key envelope 的 `envelopeRevision`；
- 最近一次成功同步的 revision 和 hash；
- 自动同步开关；
- 当前设备 token 的 XChaCha20-Poly1305 密文；
- 可选的当前设备 `syncDEK` 缓存密文。

设备 token 和本机 `syncDEK` 缓存都使用当前会话的本机 KEK 包装，不能脱离已解锁会话直接读取。

状态文件使用临时文件、原子替换和 `.bak` 恢复。锁定会清空内存中的 `syncKEK`、`syncDEK`、
设备 token 和远程账号对象；解锁后从受保护状态中恢复。

## Key envelope

`RemoteSyncKeyEnvelope` 包含：

- `algorithm = argon2id`；
- KDF 的 memory、iterations、parallelism 和盐；
- `keyGeneration`；
- `envelopeRevision`（包装信封版本）；
- 使用 `syncKEK + XChaCha20-Poly1305` 包装的 `syncDEK`。

Key envelope AAD 的确定性字段顺序是：

```text
context, algorithm, memoryKiB, iterations, parallelism,
saltBase64, keyGeneration, envelopeRevision
```

字段编码为长度前缀：

```text
utf8Length:field|utf8Length:field|...
```

这避免了依赖 JSON 对象字段顺序，也避免字段拼接歧义。

## 本机 syncDEK 缓存

本机缓存只用于快速解锁后继续 VPS 同步，不替代主密码：

- 明文 `syncDEK` 只在当前内存中短暂存在；
- 落盘内容由当前本机会话 KEK 再次包装；
- AAD 绑定服务端 URL、账号 ID、设备 ID 和 key generation；
- 缓存无法解开时只影响 VPS 同步，不影响本地 `.pwv` 解锁；
- 锁定、替换会话或退出时清零内存 `syncDEK`。

修改本机主密码后，控制器会先用新会话 KEK 重新包装本机缓存。如果当前会话仍持有可用的
`syncDEK`，控制器会用新主密码、新的 KDF 盐和相同的 `syncDEK` 重新包装远端 key envelope，
调用 `PUT /v1/account/key-envelope` 将 `envelopeRevision` 原子递增，并在服务端确认后更新本机
状态。该操作不会改变 `keyGeneration`、已有远程 revision 或 revision AAD；其他旧设备在解锁
VPS 同步前会先刷新最新 envelope，再使用新主密码恢复同步。

轮换请求携带 `HMAC-SHA256(syncDEK, "cipherbook:remote-sync-key-rotation-verifier:v1")` 的
32 字节校验值。服务端只在初始化或配对时保存该值，并用常量时间比较确认请求来自持有旧
`syncDEK` 的设备。`envelopeRevision` 只表示包装信封的版本，不能用于表示数据密钥代次；
`keyGeneration` 必须保持不变，否则旧 revision 的 AAD 会失效。

## 远程密码库文档

每个 revision 是一个 UTF-8 JSON 文档：

```json
{
  "version": 1,
  "algorithm": "xchacha20-poly1305",
  "accountId": "acct_...",
  "keyGeneration": 1,
  "revision": 7,
  "parentHash": "<64 hex characters>",
  "payload": {
    "nonce": "<base64>",
    "cipherText": "<base64>",
    "mac": "<base64>"
  },
  "createdAt": "2026-11-16T04:05:00Z"
}
```

`payload` 使用 `syncDEK + XChaCha20-Poly1305` 加密 `VaultData.toJson()`。AAD 的确定性字段顺序是：

```text
context, accountId, keyGeneration, revision, parentHash
```

解密前必须验证：

- 文档版本和算法；
- 账号 ID、key generation 和预期 revision；
- nonce、MAC 和密文长度；
- 下载内容 SHA-256 与服务端 head hash 一致；
- 本地已知 revision 未被服务器删除或改写；
- 新 head 没有发生 revision 回退或同 revision hash 改写。

## 同步流程

一次同步按以下顺序执行：

1. 读取服务端 head，并校验本机保存的同步进度；
2. 如果 head 非空，下载完整加密 revision；
3. 校验内容 hash，解密并合并远端 `VaultData`；
4. 如果合并结果变化，先通过本地 `.pwv` 保存流程成功落盘；
5. 通过 session generation 确认密码库仍处于同一已解锁会话；
6. 使用 `head.revision + 1`、parent hash 和当前 `syncDEK` 加密合并后的密码库；
7. 上传新 revision；
8. 只有服务端确认后，才保存新的同步进度和完成事件。

如果上传遇到 `409 revision_conflict`，客户端重新从第 1 步开始，默认最多重试三次。
本地保存失败时不会上传远端 revision。

服务端离线、证书错误、token 被撤销或同步失败都不会修改最后一个可用的本地 `.pwv`。

## 自动同步

自动同步默认关闭。开启后，只有以下条件全部满足时才会每五分钟尝试一次：

- 本地密码库已解锁；
- key envelope 已由主密码或本机缓存打开；
- 设备 token 可用；
- 当前没有另一项远程同步在执行。

自动同步失败只记录远程同步错误，不会把本地密码库变成不可用状态。

## VPS 版本检测

“检测更新”只在用户点击时发起两项请求：

1. 从当前设备已配置的 VPS 读取公开的 `/v1/server-info`，取得实际运行版本；
2. 从 GitHub Releases 列表筛选稳定、非草稿、非预发布的 `vps-vMAJOR.MINOR.PATCH` 标签，
   按语义版本比较而不是按字符串排序。

同步卡片用一行显示“已是最新”“可升级到 X.Y.Z”或检测失败，不会后台轮询 GitHub，也不会把
GitHub token 或 VPS 设备 token 发给 GitHub。发现新版本后，客户端只给出提示；服务器升级仍由
VPS 上的 `cipherbookd-update` 执行。客户端不开放远程停止服务、替换二进制或执行 migration 的入口。

## 当前限制

- 配对接口要求本机先建立并解锁一个本地密码库，因为设备凭据需要当前会话 KEK 保护；
- 已覆盖基本自托管联调，但尚未完成长时间压力、故障恢复、生产迁移和独立安全审计；
- 没有 revision 保留策略、blob 垃圾回收或管理员恢复；
- 自动同步依赖应用前台且已解锁；
- 版本检测依赖 GitHub API 的匿名额度，频繁检测可能得到临时限流提示；
- 公网必须使用 HTTPS，loopback HTTP 只供本地开发；
- 未经过独立安全审计。

## 验证

```powershell
flutter analyze --no-pub lib test
flutter test --no-pub test\remote_sync_crypto_service_test.dart
flutter test --no-pub test\remote_sync_state_store_test.dart
flutter test --no-pub test\remote_sync_client_test.dart
flutter test --no-pub test\remote_sync_service_test.dart
flutter test --no-pub test\vault_controller_remote_sync_test.dart
flutter test --no-pub test\vps_release_service_test.dart
```

针对真实运行中的本地或测试 VPS，可运行：

```powershell
$env:CIPHERBOOK_E2E_URL = 'http://127.0.0.1:8787'
$env:CIPHERBOOK_E2E_BOOTSTRAP_TOKEN = '<测试服务器 bootstrap token>'
$env:CIPHERBOOK_E2E_PASSWORD = '<测试主密码>'
dart run tool\remote_sync_smoke.dart
```

该 smoke test 会创建两台设备、上传并读取两个 revision、轮换 key envelope，并验证撤销后的
设备 token 立即失效。不要在包含真实密码库的服务器上执行它。
