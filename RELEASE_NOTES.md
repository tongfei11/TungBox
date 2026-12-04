# TungBox 0.5.0

编译版本：0323

## 更新内容

### 订阅解析与节点参数完整度
- **修复 Clash YAML 订阅参数丢失**：
  - 修复 Trojan 节点省略 `tls: true` 时丢失全部 TLS 参数（SNI、uTLS、ALPN、insecure、Reality、ECH）的问题；同时对携带 `reality-opts` 的节点自动开启 TLS。
  - 完善 uTLS 支持：读取 Clash 顶层 `global-client-fingerprint` 作为全局兜底；区分证书 SHA256 Pinning（`fingerprint`）与 uTLS 指纹；Reality 节点缺省 uTLS 时自动补齐 `chrome`。
  - 修复自研 YAML 解析器无法解析块序列标量项（如多行 `alpn:` / `path:`）的问题，并支持 Base64 编码的 Clash YAML 订阅。
  - 补齐传输层与协议参数：Shadowsocks `plugin` / `plugin-opts`（`obfs`、`v2ray-plugin`）与 `udp-over-tcp`、WS `v2ray-http-upgrade` 自动转 `httpupgrade` 与自定义 Headers、HTTP 数组 `path` / `method` / `headers`、gRPC 超时与保活参数、Hysteria2/1 端口跳跃（`ports` / `hop-interval`）与 `Gbps` 带宽解析、TUIC / AnyTLS / Naive / ShadowTLS / VMess 可选参数，以及通用 `udp: false`、`dialer-proxy`（`detour`）、`tfo`、`mptcp`、`smux`（含 VLESS Vision 冲突防护）。
  - 显式跳过 `xhttp` / `splithttp` 等 sing-box 不支持的传输类型，不再静默退化为不可用的裸 TCP 节点。
- **sing-box JSON 订阅边界修复**：节点因重名被自动重命名时，同步更新其他节点的 `detour` 引用。
- **订阅管理体验**：添加订阅前先校验可用节点；分离订阅选中与生效切换，明确展示当前生效订阅，并紧凑化订阅卡片布局。

### 内存占用与后台性能优化
- 显著降低控制台窗口及后台驻留时的内存占用：采用按需延迟挂载页面、关窗后释放视图并主动归还空闲堆页。
- 精简后台托盘刷新与无窗状态下的逐连接计算开销，减少定时器与对象分配抖动。
- 优化 TUN 物理网络变化监听与 IPv4 直连出口刷新逻辑，网络切换更稳。
- 移除状态栏图标的粘滞版本提示，修复交互细节。

### OpenWrt 路由端（源码同步）
- 新增 OpenWrt Rust 守护进程 `tungboxd`、nftables 回滚机制与 LuCI 管理界面，并同步对齐 Clash YAML 全参数解析（Hy2 混淆/端口跳跃、TUIC ALPN/参数、SS 插件、`smux`、`httpupgrade`/`h2` 等）。

---

## 安装注意事项

1. **选择对应芯片的安装包**：
   - Apple Silicon（M1 / M2 / M3 / M4 等）请下载 **`TungBox-0.5.0-macos-arm64.dmg`**
   - Intel Mac 请下载 **`TungBox-0.5.0-macos-x86_64.dmg`**
   - 系统要求：**macOS 13.0 及以上**
2. **首次打开出现“无法验证开发者”或“已损坏”提示**（应用为本地 Ad-hoc 签名，未经 Apple 公证）：
   - 先将 `TungBox.app` 拖入 `/Applications`（应用程序）文件夹。
   - **方法一（推荐）**：尝试打开一次后，前往 **系统设置 → 隐私与安全性**，在底部找到 TungBox 提示并点击 **“仍要打开”**。
   - **方法二（终端放行）**：如系统提示“已损坏，无法打开”，在终端执行以下命令移除隔离属性后重新打开：
     ```bash
     xattr -cr /Applications/TungBox.app
     ```
3. **验证安装包完整性（可选）**：
   - 可下载对应的 `.dmg.sha256` 文件，在终端运行 `shasum -a 256 TungBox-0.5.0-macos-*.dmg` 比对校验和。
4. **覆盖升级与 TUN 模式说明**：
   - 覆盖安装前请先完全退出旧版 TungBox（菜单栏图标 → 退出）。
   - 升级会保留原有订阅、规则集、自定义规则及本地 Core；内置官方 **sing-box 1.14.2** Core。
   - 如此前启用了 TUN 模式，升级后首次开启 TUN 若系统提示更新后台服务或输入管理员密码，请按提示授权。
