# Cipherbook VPS 部署

本文描述首版单机部署：Windows 生成 Linux 静态二进制，弱性能 VPS 只运行
`cipherbookd` 和反向代理，不需要安装 Go、Docker 或数据库服务。

## 1. 构建

在 Windows 仓库中执行：

```powershell
cd D:\b1497\Downloads\codebook\vps
powershell -ExecutionPolicy Bypass -File .\scripts\build-linux.ps1
```

默认生成：

```text
dist/cipherbookd-linux-amd64
dist/cipherbookd-linux-arm64
```

脚本设置 `CGO_ENABLED=0`，因此现代纯 Go SQLite 驱动会编入二进制，不依赖目标机 libc。
用下面的命令确认 VPS 架构：

```bash
uname -m
```

`x86_64` 使用 `amd64`，`aarch64` 使用 `arm64`。

## 2. 安装系统用户和目录

以下示例基于 Debian/Ubuntu + systemd。先上传对应二进制到 VPS，然后执行：

```bash
sudo useradd --system \
  --home-dir /var/lib/cipherbook \
  --create-home \
  --shell /usr/sbin/nologin \
  cipherbook
sudo install -d -o cipherbook -g cipherbook -m 0700 /var/lib/cipherbook
sudo install -d -o root -g cipherbook -m 0750 /etc/cipherbook
sudo install -d -o root -g root -m 0755 /opt/cipherbook
sudo install -o root -g root -m 0755 cipherbookd-linux-amd64 /opt/cipherbook/cipherbookd
```

如果 `useradd --create-home` 已创建目录，后面的 `install -d` 会保留目录并收紧权限。

## 3. 生成服务端密钥

`CIPHERBOOK_BOOTSTRAP_TOKEN` 只用于首次创建账号。
`CIPHERBOOK_TOKEN_PEPPER` 用于哈希设备 token，**首次配对后不可随意更换**；更换会使所有已配对
设备 token 失效。

```bash
bootstrap_token="$(openssl rand -base64 48 | tr -d '\n')"
token_pepper="$(openssl rand -base64 48 | tr -d '\n')"

sudo tee /etc/cipherbook/cipherbookd.env >/dev/null <<EOF
CIPHERBOOK_LISTEN_ADDR=127.0.0.1:8787
CIPHERBOOK_DATA_DIR=/var/lib/cipherbook
CIPHERBOOK_BOOTSTRAP_TOKEN=$bootstrap_token
CIPHERBOOK_TOKEN_PEPPER=$token_pepper
CIPHERBOOK_TRUST_PROXY=true
CIPHERBOOK_MAX_BLOB_BYTES=16777216
EOF

unset bootstrap_token token_pepper
sudo chown root:cipherbook /etc/cipherbook/cipherbookd.env
sudo chmod 0640 /etc/cipherbook/cipherbookd.env
```

不要把这些值写进 Git、聊天记录、命令历史或普通备份。环境文件中的值应存入密码管理器或
受控的服务器密钥存储。

## 4. 安装 systemd 单元

从仓库上传 `systemd/cipherbookd.service` 后执行：

```bash
sudo install -o root -g root -m 0644 cipherbookd.service /etc/systemd/system/cipherbookd.service
sudo systemctl daemon-reload
sudo systemctl enable --now cipherbookd
sudo systemctl status cipherbookd --no-pager
```

查看日志：

```bash
sudo journalctl -u cipherbookd -f
```

单元启用了 `UMask=0077`、`ProtectSystem=strict`、空 capability 集合和 systemd
`StateDirectory`。默认只监听 `127.0.0.1`。

## 5. HTTPS 反向代理

公网不能直接暴露明文 HTTP。Caddy 示例：

```caddyfile
sync.example.com {
    reverse_proxy 127.0.0.1:8787
}
```

```bash
sudo caddy validate --config /etc/caddy/Caddyfile
sudo systemctl reload caddy
```

验证：

```bash
curl --fail --silent --show-error https://sync.example.com/healthz
curl --fail --silent --show-error https://sync.example.com/v1/server-info
```

防火墙只开放 SSH、80 和 443，不要开放 8787。`CIPHERBOOK_TRUST_PROXY=true` 只应在 8787
确实无法绕过反向代理、且代理会覆盖 `X-Forwarded-For` 时使用。

## 6. 首次账号初始化

真实账号初始化必须由 Cipherbook 客户端生成密钥信封，不能手写 JSON 或复用测试数据。

```bash
curl --fail --silent --show-error https://sync.example.com/healthz
curl --fail --silent --show-error https://sync.example.com/v1/server-info
```

然后在一台已解锁的客户端中：

1. 进入“设备同步”；
2. 在“VPS 远程同步”中点击“创建账号”；
3. 输入 `https://sync.example.com`、初始化凭据、密码库名称、设备名称和主密码；
4. 创建成功后点击“配对码”，在下一台设备点击“加入设备”并输入配对码；
5. 在设备列表中撤销遗失或停用设备。

初始化凭据只用于创建第一个账号。账号创建完成后接口会返回 `account_exists`，仍应把该值保存在
受控位置，避免误操作全新数据目录时重复初始化。

## 7. 从 GitHub 升级

`vps-v0.2.0` 起，服务端二进制和更新器由 GitHub Release 发布。首次从旧版本升级时安装一次更新器：

```bash
sudo curl \
  --fail \
  --location \
  --output /usr/local/sbin/cipherbookd-update \
  https://github.com/boostemotion/codebook/releases/download/vps-v0.2.0/update-cipherbookd.sh
sudo chmod 0755 /usr/local/sbin/cipherbookd-update
```

之后不再需要手动上传二进制：

```bash
sudo cipherbookd-update --check
sudo cipherbookd-update
```

更新器会：

- 从 GitHub Releases 查找最新的稳定 `vps-vX.Y.Z`；
- 按 `uname -m` 选择 Linux `amd64` 或 `arm64`；
- 下载二进制和 `SHA256SUMS`，校验通过后才修改服务；
- 停止 `cipherbookd`，备份二进制到 `/var/backups/cipherbook`；
- 备份完整 `/var/lib/cipherbook` 后才启动新版本；
- 等待 `/healthz` 返回目标版本，失败时恢复旧二进制和旧数据目录。

环境文件 `/etc/cipherbook/cipherbookd.env` 和其中的 `CIPHERBOOK_TOKEN_PEPPER` 不会被替换。
默认不允许降级；需要安装指定版本时使用：

```bash
sudo cipherbookd-update --tag vps-v0.2.0
```

无人值守调用可使用 `--yes`。更新器会拒绝并发执行，并保留成功升级前的数据和二进制备份。

Windows / Android 的“VPS 远程同步”页面提供“检测更新”，但只读取版本并提示。客户端不会远程
执行服务器升级，实际升级始终在 VPS 上运行。

### 可选自动更新

仓库提供默认未启用的每日 systemd timer：

```bash
sudo install -o root -g root -m 0644 \
  cipherbookd-update.service \
  /etc/systemd/system/cipherbookd-update.service
sudo install -o root -g root -m 0644 \
  cipherbookd-update.timer \
  /etc/systemd/system/cipherbookd-update.timer
sudo systemctl daemon-reload
sudo systemctl enable --now cipherbookd-update.timer
```

timer 每天执行 `cipherbookd-update --yes`。涉及数据库 migration 的升级仍保留同样的数据备份和
启动失败回滚；需要严格人工窗口时不要启用 timer。

### 手动恢复流程

如果更新器自身不可用，仍可手工升级或恢复。SQLite migration 在启动时自动执行：

```bash
sudo systemctl stop cipherbookd
sudo install -o root -g root -m 0755 cipherbookd-linux-amd64 /opt/cipherbook/cipherbookd
sudo systemctl start cipherbookd
sudo systemctl status cipherbookd --no-pager
```

降级不保证可用，因为旧二进制不会反向执行已完成的 migration。优先使用更新器创建的成对数据和
二进制备份，并保持目录权限与 `CIPHERBOOK_TOKEN_PEPPER` 不变。

## 8. 离线备份

首版没有内置在线快照。需要数据库和 blob 同时一致时，先停止服务：

```bash
sudo systemctl stop cipherbookd
sudo tar \
  --create \
  --gzip \
  --file /root/cipherbook-backup-$(date +%Y%m%d-%H%M%S).tar.gz \
  --directory /var/lib \
  cipherbook
sudo systemctl start cipherbookd
```

备份仍包含已加密密码库、包装后的同步密钥和设备认证哈希，应按敏感数据保护。恢复时保持目录
权限为 `cipherbook:cipherbook`，先停止服务，再整体恢复 `/var/lib/cipherbook`。

## 9. 当前生产限制

- 还没有 revision 历史清理和 blob 垃圾回收，磁盘会随上传版本增长。
- 旧数据库升级后可能没有保存 `keyRotationVerifier`，此时主密码修改后的信封轮换会返回
  `key_rotation_unavailable`；开发环境应重新初始化数据库。
- 还没有管理员恢复命令；不要撤销最后一台仍保存 token 的设备。
- 还没有多账号、Web 管理界面、集群或自动容灾。
- Flutter Windows/Android 客户端已接入本服务端协议和 Prism UI，但尚未完成真实弱 VPS 与双端设备
  的长时间联调。
- 当前只有自动化服务端测试，没有在真实弱 VPS 上完成长时间运行和恢复演练。

在这些边界完成前，应把它视为开发中的自托管同步后端，不要承载唯一一份重要密码库。
