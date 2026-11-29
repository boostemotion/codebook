# Cipherbook 浏览器扩展

浏览器扩展用于在 Chrome、Edge 等 Chromium 浏览器中读取自托管 Cipherbook VPS 的加密密码库，
并在用户主动选择登录项后填充用户名、密码和 TOTP。它不依赖 Windows 客户端、Native Messaging
或本机桥接程序。

## 当前边界

- Manifest V3，目标为 Chrome 123 及更高版本；
- 浏览器是 VPS 账号下的独立设备；
- 首版设备能力固定为 `vault:read`，只能读取 key envelope、vault head 和 revision；
- 浏览器设备不能上传 revision、生成配对码、撤销其他设备或轮换 key envelope；
- 主密码不上传，VPS 只保存客户端生成的密文；
- 内容脚本只在 HTTPS 页面或 loopback HTTP 开发页面工作；
- 登录项按完整 origin（含协议和端口）匹配，不在相邻子域之间自动填充；
- 用户选择条目后才发送一条凭据到页面，不自动提交表单；
- Windows 工具页只负责打开安装页，最终安装确认由浏览器完成。

## 解锁与存储

首次配对需要：

1. 在已解锁的 Windows 或 Android 客户端生成一次性配对码；
2. 在扩展设置页填写 VPS 地址、配对码和同步主密码；
3. 扩展请求该 VPS 主机的可选访问权限；
4. 扩展使用主密码打开 VPS key envelope，并取得浏览器设备 token 与 `syncDEK`；
5. 扩展下载、校验并解密最新 revision。

设备 token 使用 `syncKEK` 包装后写入 `chrome.storage.local`。明文 `syncDEK`、设备 token 和解密后
的密码库只保存在 `chrome.storage.session`，并限制为扩展的可信上下文读取。自动锁定、手动锁定、
浏览器重启或 VPS 撤销设备后，会话内容会被清除。

快速解锁使用本机 Passkey PRF：

- Passkey 只调用 Windows Hello、Touch ID 等系统验证器；
- PRF 输出在本机派生包装密钥；
- 包装密钥保护设备 token 和 `syncDEK` 缓存；
- 指纹、主密码和 PRF 输出都不发送给 VPS；
- PRF 不可用时继续使用主密码，不降级为明文缓存。

## 网站权限

配对时只申请用户填写的 VPS 主机权限。要使网页密码框旁自动出现 Cipherbook 入口，用户还需在
设置中主动开启“在网页密码框旁显示 Cipherbook”，此时扩展申请 HTTPS 网站和 loopback HTTP
权限。关闭开关会移除该网站权限。

Chrome 的主机匹配模式不支持端口号，因此 `https://sync.example.com:8443` 对应的授权模式为
`https://sync.example.com/*`；实际请求仍只发送到用户填写的带端口 VPS 地址。

即使没有全站权限，用户打开扩展并点击匹配条目时仍可通过 `activeTab` 临时注入填充脚本。

## VPS 协议增补

浏览器通过现有配对接口加入：

```json
{
  "code": "ABCD-EFGH-JKLM-NPQR",
  "deviceName": "Cipherbook Chrome Extension",
  "capabilities": ["vault:read"]
}
```

旧客户端不发送 `capabilities` 时，服务端继续授予 `desktop:full`。支持的能力只有：

- `desktop:full`：现有客户端完整同步与管理权限；
- `vault:read`：只读 key envelope、head 和 revision，并隐含读取权限。

无权限的写操作返回 `403 insufficient_device_capability`。

## Windows 安装入口

Windows 的“工具”页提供“浏览器扩展”卡片。点击后使用系统默认浏览器打开：

```text
https://chromewebstore.google.com/search/cipherbook
```

该默认地址只是公开商店搜索页。正式发布扩展后，应通过
`--dart-define=CIPHERBOOK_BROWSER_EXTENSION_URL=https://...` 构建为正式详情页。桌面程序不能
静默安装、启用或修改浏览器扩展，用户必须在浏览器权限提示中确认。

## 本地开发

```powershell
cd browser-extension
npm install
npm run typecheck
npm test
npm run build
```

然后在 `chrome://extensions` 打开开发者模式，选择“加载已解压的扩展程序”并加载：

```text
D:\b1497\Downloads\codebook\browser-extension\dist
```

本地 VPS 可使用 loopback HTTP：

```text
http://127.0.0.1:8787
```

生产 VPS 必须使用有效 HTTPS 证书。扩展包不加载远程 JavaScript。

## 发布前仍需完成

- 在真实 Windows Hello 和至少一台指纹设备上验证 PRF；
- 完成 Chrome 与 Edge 的打包加载测试；
- 准备 Chrome Web Store 隐私披露、权限说明和商店截图；
- 获取固定扩展 ID，并把 Windows 默认安装地址替换为正式详情页；
- 完成独立安全评审。当前实现不能被描述为经过第三方审计。
