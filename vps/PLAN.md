# Cipherbook VPS 服务端完成计划

- 状态：服务端 M0-M4、客户端 Prism UI、GitHub Release 更新链路完成，真实设备端到端验收进行中
- 计划日期：2026-11-16
- 首版服务名：`cipherbookd`

## 1. 产品目标

为现有 Cipherbook 增加一个可选的自托管远程同步服务：

1. Windows 和 Android 继续使用同一个 Cipherbook 客户端。
2. 保留 Prism 界面、本地 `.pwv`、局域网同步、快速解锁和 Bitwarden 迁移工具。
3. 多台设备可通过 VPS 在非同局域网环境下同步同一个密码库。
4. 服务端无法读取主密码、KEK、DEK 或明文条目。
5. 服务端停止、离线或同步失败时，客户端仍能完整使用本地密码库。
6. Windows 负责开发和交叉编译，弱性能 VPS 只运行最终 Linux 二进制。

## 2. 明确不做

- 不兼容 Bitwarden / Vaultwarden API。
- 不使用 Bitwarden 官方客户端或浏览器扩展。
- 不复制 Vaultwarden 的 AGPL 服务端代码。
- 不替换现有 Cipherbook 客户端和 Prism 界面。
- 首版不做 Web 密码库、组织、共享密码库或多用户协作。
- 首版不做多 VPS 集群、数据库主从复制或跨地域容灾。
- 首版不存明文、明文备份或服务端可恢复的主密码。

## 3. 总体架构

```text
Cipherbook Windows / Android
  -> 本地解锁与解密
  -> 本地 VaultData.merge
  -> 自有 Cipherbook Sync v1 协议
  -> HTTPS
  -> cipherbookd（单个 Go 二进制）
       -> SQLite WAL（账号、设备、revision 元数据）
       -> data/blobs/（不可变加密版本文件）
```

服务端职责：

- 账号与设备认证；
- 一次性设备配对；
- 保存不可变加密版本；
- 使用 revision 和 parent hash 做乐观并发控制；
- 版本保留、垃圾回收、健康检查和审计事件。

服务端不负责：

- 密码库解密；
- 条目冲突合并；
- 主密码验证；
- 生成或保存 DEK / KEK；
- 解析密码条目。

## 4. 远程加密模型

远程同步不能直接复用每台设备本地 `.pwv` 的 KDF 盐，因为不同设备的本地 KEK 不同。
客户端会增加一套独立的“账号同步密钥”，但主密码仍只在客户端内存中使用。

```text
主密码 + accountSyncSalt
  -> Argon2id
  -> syncKEK（32 字节）

随机 syncDEK（32 字节）
  -> 使用 syncKEK + XChaCha20-Poly1305 包装
  -> wrappedSyncDEK（服务端可保存的密钥信封）

VaultData
  -> 使用 syncDEK + XChaCha20-Poly1305 加密
  -> 上传为不可变远程 revision
```

设计约束：

- `accountSyncSalt` 是随机、公开元数据，但创建账号后不可静默替换。
- `wrappedSyncDEK` 可以存服务端，服务端没有 `syncKEK`，无法解开。
- 修改主密码时必须重新包装 `syncDEK` 并递增 `envelopeRevision`，`keyGeneration` 保持不变。
- 远程 `syncKEK` 只在密码库已解锁且启用了远程同步时派生并保存在当前会话内存。
- 锁定、应用进入后台或窗口隐藏时，清空 `syncKEK`、`syncDEK` 和远程同步状态。
- 所有远程 AAD 至少绑定 `accountId`、`keyGeneration`、`revision` 和 `parentHash`。

首版不把服务端视为可完全信任的“新鲜度权威”。客户端保存最近一次成功同步的 revision 和
head hash；服务端返回更低 revision、错误 parent hash 或不连续历史时停止同步并提示。

## 5. 账号与设备认证

### 首版模式

- 服务端使用单账号、多设备模式；数据表从一开始保留 `account_id`，以后可扩展多账号。
- 首次创建账号需要服务端环境变量中的 `CIPHERBOOK_BOOTSTRAP_TOKEN`。
- 每台设备拥有随机设备 ID 和 32 字节设备 token。
- 服务端只保存设备 token 的慢哈希，不保存 token 原文。
- 已授权设备可生成 10 分钟有效、只能使用一次的配对码。
- 新设备先领取配对码，再在本地输入主密码、下载 `wrappedSyncDEK` 并解锁远程密码库。
- 设备可单独撤销，撤销后所有请求立即拒绝。

主密码、`syncKEK`、`syncDEK` 不进入 URL、日志、数据库或设备 token。

### 后续可选

在首版稳定后，可评估 OPAQUE 等 PAKE，让新设备只输入主密码即可注册。PAKE 不进入首版，
避免在核心同步尚未稳定时同时引入复杂密码学实现。

## 6. 数据模型

首版 SQLite 建议包含以下表：

### `accounts`

- `id`
- `display_name`
- `sync_kdf_salt`
- `sync_kdf_parameters`
- `key_generation`
- `wrapped_sync_dek`
- `created_at`
- `updated_at`

### `devices`

- `id`
- `account_id`
- `name`
- `token_hash`
- `status`：`active` / `revoked`
- `created_at`
- `last_seen_at`
- `revoked_at`

### `pairing_codes`

- `id`
- `account_id`
- `created_by_device_id`
- `code_hash`
- `expires_at`
- `used_at`

### `vault_heads`

- `account_id`
- `revision`
- `head_hash`
- `updated_at`

### `vault_revisions`

- `account_id`
- `revision`
- `parent_hash`
- `blob_hash`
- `size_bytes`
- `created_by_device_id`
- `created_at`

### `audit_events`

- `id`
- `account_id`
- `device_id`
- `event_type`
- `created_at`
- 不含 token、主密码、密文正文或明文条目

## 7. 密文存储

- 每个 revision 保存为不可变文件。
- 路径采用内容寻址，例如 `data/blobs/ab/cd/<sha256>`。
- 先写同目录临时文件，完成 `fsync` 后再原子 rename。
- SQLite 提交失败时，未被引用的新 blob 进入后续垃圾回收。
- 默认最多保留最近 20 个 revision，并额外遵守至少 30 天保留期。
- 当前 head 对应的 blob 永不删除。
- 相同内容可以复用同一个 blob；revision 元数据仍单独保留。

## 8. Cipherbook Sync v1 API

所有 API 以 `/v1` 开头，响应使用 JSON 错误结构，密文使用
`application/octet-stream`。

### 公共与账号

- `GET /healthz`
- `GET /v1/server-info`
- `POST /v1/account/bootstrap`
- `GET /v1/account/key-envelope`
- `PUT /v1/account/key-envelope`

### 设备与配对

- `POST /v1/pairings`
- `POST /v1/pairings/claim`
- `GET /v1/devices`
- `DELETE /v1/devices/{deviceId}`

### 密码库同步

- `GET /v1/vault/head`
- `GET /v1/vault/revisions/{revision}`
- `PUT /v1/vault/revisions/{revision}`

上传请求必须携带：

- `X-Cipherbook-Base-Revision`
- `X-Cipherbook-Parent-Hash`
- `Idempotency-Key`
- `Content-SHA256`

状态码：

- `201`：创建新 revision
- `204`：幂等重试且 revision 已存在
- `401/403`：设备认证或权限失败
- `409`：head 已变化，返回当前 head，由客户端重新合并
- `413`：超过 16 MiB 文档上限
- `422`：revision、parent hash 或密文结构不合法

客户端收到 `409` 后最多执行三次“下载最新版 -> 本地解密并合并 -> 重新上传”，仍冲突则停止并
保留本地数据。

## 9. 客户端接入流程

新增客户端服务边界：

```text
RemoteSyncConfigStore
RemoteSyncService
RemoteVaultCryptoService
        ↓
VaultController
        ↓
现有 VaultData.merge / VaultRepository / CryptoService
```

同步步骤：

1. 客户端确认密码库已解锁且 session generation 未变化。
2. 读取服务端 head。
3. head 与本机最后成功记录一致时直接结束。
4. 下载最新加密 revision。
5. 使用会话内 `syncDEK` 解密并校验 AAD。
6. 与本地 `VaultData` 执行现有 merge。
7. 本地保存成功后，再用 `syncDEK` 生成新的远程 revision。
8. 上传成功后才更新本地记录的 head revision 和 hash。
9. 任一步失败都不能删除或覆盖最后一个可用本地密码库。

触发方式：

- 首次配置后执行一次全量同步；
- 解锁后检查一次；
- 本地保存后延迟合并同步，避免每次输入都上传；
- 保留手动“立即同步”；
- Android 不依赖后台常驻任务。

## 10. 实施阶段

### M0：工具链和项目初始化

- 启用现有 Go 1.26.8：`D:\DevTools\go1.26.8\go\bin\go.exe`，不重复安装。
- 设置当前用户 `PATH`、`GOPATH=D:\DevTools\go-work` 和
  `GOCACHE=D:\DevTools\go-cache`。
- 在 `vps/` 初始化独立 `go.mod`。
- 建立 `cmd/cipherbookd`、`internal/`、`migrations/` 和 `scripts/`。
- 验证 Windows 本机编译与 Linux 交叉编译。
- 加入 `vps/.gitignore`，排除数据库、blob、日志和构建产物。

当前进度（2026-11-16）：完成。Go 1.26.8 已加入当前用户 `PATH`，`GOPATH` 和 `GOCACHE`
已指向 `D:\DevTools`。为兼容 Codex 独立裁剪并可能缓存旧值的 `PATH`，用户命令目录已增加
`go.cmd` 启动器，直接调用 `D:\DevTools` 内的 Go 并设置缓存。独立 Go module、目录骨架和
Linux 交叉编译脚本均已建立。

验收：Windows 能生成 Linux `amd64` / `arm64` 静态二进制，二进制不依赖 Go 环境。

### M1：协议和密码学规格冻结

- 编写 `vps/docs/protocol-v1.md`。
- 定义所有 DTO、错误码、大小上限、时间字段和幂等语义。
- 定义账号同步密钥信封和远程密码库文档格式。
- 生成固定测试向量，Go 与 Dart 必须得到一致字节结果。
- 明确恶意服务端、回滚、重放和并发上传的测试用例。

验收：协议不依赖实现代码也能完成双端互操作测试。

当前进度：协议草案已写入 `docs/protocol-v1.md`；Dart 客户端 key envelope、远程密码库文档、
确定性 AAD、回滚和已知 revision 改写测试已实现，格式记录在
[`../docs/remote-sync-client.md`](../docs/remote-sync-client.md)。跨语言固定测试向量和更完整的
恶意服务端测试仍待完成。

### M2：Go 服务骨架和存储层

- 配置加载、结构化日志和优雅退出。
- `/healthz`、请求大小限制、超时和 panic 恢复中间件。
- 纯 Go SQLite（`modernc.org/sqlite`）和版本化 migration。
- 内容寻址 blob store、原子写入、哈希校验和读取接口。
- 数据库与 blob 一致性测试。

验收：服务重启后账号和 revision 元数据、密文都可正确恢复。

当前进度：SQLite migration、WAL、内容寻址 blob、原子写入、哈希校验、基础 API 集成测试
和目录权限收紧已完成。

### M3：账号、设备和配对

- bootstrap token、账号与设备 token 哈希。
- 一次性配对码、过期、重放和撤销。
- 设备列表、最后活跃时间和失败限流。
- 安全日志不记录 token、密文和请求正文。

验收：新设备只能通过有效配对码加入，撤销后立即无法下载或上传。

当前进度：服务端部分已完成，包括 token 哈希、一次性配对、过期清理、设备上限、设备撤销和
基础限流；真实客户端配对验收待 M5/M6。

### M4：远程同步 API

- head、历史 revision 下载和乐观并发上传。
- parent hash 链、content hash、幂等上传和 16 MiB 限制。
- 版本保留、垃圾回收和失败恢复。
- 完整 API 集成测试。

验收：两个客户端并发上传时只有一个成功，另一个收到 `409` 并能重新合并。

当前进度：head、历史 revision 下载、乐观并发、parent hash、content hash、幂等上传、
16 MiB 限制和冲突响应已实现。revision 保留策略、垃圾回收和完整并发压力测试仍待完成。

### M5：Flutter 客户端远程同步

- 安全保存服务端 URL、账号、设备 ID 和 token。
- 实现远程密钥信封、远程快照加解密和同步服务。
- 接入 `VaultController`，处理锁定竞态、revision 和本地保存失败。
- 使用 mock HTTP 测试离线、冲突、回滚、撤销和大小限制。

验收：Windows 与 Android 测试实例可在不破坏本地 `.pwv` 的情况下完成合并同步。

当前进度：设备凭据加密状态、远程 key envelope、`syncDEK` 加密、revision 加解密、双向 merge、
冲突重试、session generation 中止、本地保存失败保护、快速解锁本机缓存、设备列表和撤销均已
实现并接入 `VaultController`。已通过 mock 服务端的两设备 controller 测试，Prism UI 入口也已
完成。真实 Windows / Android / VPS 端到端验收仍属于 M8。

### M6：客户端界面

- 在现有“设备配对与同步”页面增加“局域网”和“VPS 远程同步”两个明确区域。
- 提供服务器地址、设备名称、配对、撤销、立即同步和状态展示。
- 不重做 Prism 框架，不复制 Bitwarden 页面。
- 错误提示说明“本地密码库仍可用”，不得制造数据丢失恐慌。

验收：用户可从 UI 完成首次配置、配对、同步和撤销设备。

当前进度：已完成 `设备同步` 页的 VPS 区域，覆盖创建账号、配对加入、同步密钥解锁、立即同步、
自动同步开关、生成配对码、设备列表和撤销。真实设备验收待 M8。

### M7：部署、备份和弱 VPS 运行

- Windows PowerShell 交叉编译脚本。
- systemd unit、环境变量模板和最小权限用户。
- 反向代理 HTTPS 示例。
- SQLite 和 blob 的一致备份、恢复脚本及恢复演练。
- 默认只监听 `127.0.0.1`，由反向代理对公网提供 HTTPS。

验收：弱性能 VPS 不安装 Go、不需要 Docker，仅运行一个服务进程和反向代理。

### M8：最终验收与文档

- Go `test`、`vet` 和必要的 race 检查。
- Flutter format、analyze 和全量测试。
- Windows + Android 双端真机同步。
- 服务端重启、断网、回滚、撤销、冲突和备份恢复测试。
- 对齐 `vps/README.md`、协议文档、根 README 和部署文档。

验收：所有自动化测试通过，真机完成同步和恢复，文档不再描述未实现能力。

## 11. 测试计划

### 服务端

- DTO 校验、认证、token 哈希和配对过期；
- SQLite migration、事务回滚和并发；
- blob 原子写、哈希不匹配和磁盘满错误；
- revision 乐观锁、幂等上传、parent hash 链；
- 16 MiB 上限、超时、路径穿越和异常 JSON；
- `go test ./...` 与 `go vet ./...`。

### 客户端

- 远程密钥信封和 VaultData 加密测试向量；
- 首次同步、无变化同步、远端新增、本地新增和双端新增；
- 并发 `409` 自动重试；
- 服务端离线、错误 token、设备撤销和异常 blob；
- 同步期间自动锁定、session generation 变化和本地保存失败；
- 远程同步失败后本地 `.pwv` 仍可打开。

### 端到端

1. Windows 创建账号并上传。
2. Android 通过配对码加入并下载。
3. 两端各新增不同条目后双向合并。
4. 两端同时修改同一 revision，验证冲突重试。
5. 撤销 Android，验证其无法继续同步。
6. 删除 VPS 数据库并从备份恢复，验证数据完整。

## 12. 安全与运维边界

- 公网必须使用 HTTPS。
- 认证和配对接口必须限流。
- 服务端不能记录主密码、syncKEK、syncDEK、设备 token 原文或明文导出。
- 数据库和 blob 备份仍是敏感数据，需要加密保存。
- 单 VPS 可以保证可用性，但不承诺服务端不可抵赖或恶意服务端绝对无法回滚。
- 如果需要更强的新鲜度和防分裂证明，在首版稳定后增加设备签名 head chain。
- 当前项目没有整体许可证决定；服务端代码必须独立原创，不能直接复制 Vaultwarden 代码。

## 13. 首版完成定义

满足以下全部条件才算完成：

- `cipherbookd` 可从一个静态 Linux 二进制启动；
- 服务端只保存密文和必要元数据；
- Windows 与 Android 可安全配对并双向同步；
- 服务端冲突通过客户端 merge 解决；
- VPS 离线或同步失败不影响本地密码库；
- 设备可以撤销，敏感信息不进入日志；
- 备份恢复经过实际演练；
- Go 服务端测试、Flutter 静态分析和全量测试通过；
- README、协议、部署和安全边界文档与实际实现一致。

## 14. 首版默认参数

- 单账号；
- 最多 16 台设备；
- 单次密文上限 16 MiB；
- 配对码有效期 10 分钟；
- 保留最近 20 个 revision，至少保留 30 天；
- 自动同步在解锁后和本地保存后触发，使用合并防抖；
- 上传冲突最多自动重试 3 次；
- 服务端默认监听 `127.0.0.1:8787`；
- 数据目录默认 `vps/data/`，生产环境通过环境变量覆盖。
