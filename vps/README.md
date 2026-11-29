# Cipherbook VPS

`vps/` 是 Cipherbook 的可选自托管远程同步服务端。当前已经包含可运行的 Go 服务端，以及
Flutter Windows / Android 共用的客户端同步 core、`VaultController` 接口和 Prism UI 入口。
Windows / Android 已完成基本自托管联调；长时间压力、故障恢复、生产迁移演练和独立安全审计
仍待补充。

## 当前能力

- 单账号、多设备；首次初始化需要 `CIPHERBOOK_BOOTSTRAP_TOKEN`；
- 设备 token 只保存加 pepper 的哈希；
- 设备能力区分 `desktop:full` 与 `vault:read`，浏览器扩展只能读取加密 revision；
- 10 分钟一次性配对码，最多 16 台活跃设备；
- 设备列表与单设备撤销；
- 当前设备可更新自身显示名称，用于自动修复旧版本写入的平台回退名称；
- 保存不透明同步密钥信封，服务端无法派生或解开主密码；
- 不可变加密 revision、parent hash 链和乐观并发控制；
- 主密码修改后的 key envelope 轮换，复用同一 `syncDEK` 并递增 `envelopeRevision`；
- 内容寻址 blob 存储、SQLite WAL、幂等上传和请求大小限制；
- 纯 Go SQLite，Windows 可交叉编译 Linux `amd64` / `arm64` 静态二进制；
- `vps-vX.Y.Z` Tag 触发 GitHub Release，自动发布静态二进制、校验文件与更新脚本；
- `cipherbookd-update` 从 GitHub Release 下载、校验、备份、升级并在启动失败时回滚；
- Flutter 同步页可手动检测当前 VPS 版本与最新稳定 Release；
- systemd、环境文件、HTTPS 反向代理和离线备份示例。
- Flutter 客户端已实现 key envelope、远程 revision 加解密、双向 merge、冲突重试、
  锁定期中止、快速解锁后的本机 `syncDEK` 缓存和设备撤销。

服务端不兼容 Bitwarden / Vaultwarden API，也不复制 Vaultwarden 代码。

## 技术栈

- Go 标准库 `net/http`
- `modernc.org/sqlite` 纯 Go SQLite 驱动
- SQLite WAL + 内容寻址文件
- systemd + Caddy/Nginx HTTPS 反向代理

首版不引入 Docker、Redis、消息队列、微服务或多节点集群。

## 本地开发

要求 Go 位于 `D:\DevTools` 并已加入 `PATH`。复制环境模板：

```powershell
cd D:\b1497\Downloads\codebook\vps
Copy-Item .\config.example.env .\config.local.env
```

为 `config.local.env` 中的两个空值生成高熵随机内容。优先使用 `openssl rand -base64 48`；
Windows 开发环境也可以使用密码管理器生成至少 32 字节的随机值。不要把测试值或聊天记录中的
示例值用于真实生产部署。

启动：

```powershell
.\scripts\run-dev.ps1
```

健康检查：

```powershell
Invoke-RestMethod http://127.0.0.1:8787/healthz
Invoke-RestMethod http://127.0.0.1:8787/v1/server-info
```

对本机开发服务执行客户端互操作 smoke test：

```powershell
$env:CIPHERBOOK_E2E_URL = 'http://127.0.0.1:8787'
$env:CIPHERBOOK_E2E_BOOTSTRAP_TOKEN = '<开发 bootstrap token>'
$env:CIPHERBOOK_E2E_PASSWORD = '<测试主密码>'
dart run ..\tool\remote_sync_smoke.dart
```

smoke test 会创建一个临时测试账号并产生 revision；不要对真实密码库所在服务执行。

## 验证与构建

```powershell
go fmt ./...
go test ./...
go vet ./...
.\scripts\build-linux.ps1
```

构建产物位于 `vps/dist/`，不会提交到 Git。

发布时创建 `vps-vX.Y.Z` Tag，例如：

```powershell
git tag vps-v0.2.0
git push origin vps-v0.2.0
```

GitHub Actions 会测试服务端、运行更新脚本测试，并发布
`cipherbookd-linux-amd64`、`cipherbookd-linux-arm64`、`SHA256SUMS` 和
`update-cipherbookd.sh`。

## 文档

- [`PLAN.md`](PLAN.md)：完整架构、阶段、验收和安全边界；
- [`docs/protocol-v1.md`](docs/protocol-v1.md)：HTTP API、认证、同步和错误契约；
- [`docs/deployment.md`](docs/deployment.md)：Linux 安装、systemd、HTTPS、升级和备份；
- [`config.example.env`](config.example.env)：本地与生产环境变量模板；
- [`systemd/cipherbookd.service`](systemd/cipherbookd.service)：首版 systemd unit。
- [`systemd/cipherbookd-update.timer`](systemd/cipherbookd-update.timer)：可选的每日自动升级；
- [`scripts/update-cipherbookd.sh`](scripts/update-cipherbookd.sh)：带校验与回滚的 GitHub Release 更新器。

## 当前限制

- 生产数据库迁移演练、弱 VPS 长时间压力、故障恢复和独立安全审计尚未完成；
- 没有 revision 历史列表、自动保留策略或 blob 垃圾回收；
- 旧开发数据库没有 `keyRotationVerifier`，不能执行 key envelope 轮换，需要重新初始化；
- 没有撤销最后一台设备后的管理员恢复流程；
- 没有多账号、Web 管理、集群或高可用；

完整边界以 [`PLAN.md`](PLAN.md) 和协议文档为准。
