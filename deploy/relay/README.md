# HFUT Classroom 双通道架构与部署指南（P2P 打洞 + 公网 HTTPS/frp + 桌面胖客户端）

`deploy/relay` 包含校园网服务端与公网中转节点的部署模板。系统支持以下 4 种客户端连接模式及两类服务端载体：

1. **客户端连接模式**：
   - **校园网直连**：客户端在校园网内直连教务、CAS 与直播系统。
   - **P2P 打洞（EasyTier `--no-tun`）**：客户端与服务端均不创建虚拟网卡、无需管理员/root 权限，在公网引导节点撮合后自动建立 UDP P2P 直连（失败时自动加密中转回退），本地通过回环端口映射（如 `127.0.0.1:18766`）接入中继 API。
   - **公网中继代理（HTTPS + frp）**：通过 `frpc -> 公网 frps -> 公网 Nginx TLS` 暴露 HTTPS 入口，由网关叠加校验 `X-Relay-Access-Key` 与 `/pair/` Basic Auth。
   - **旧外网地址映射**：兼容早期的纯域名映射模式。
2. **双形态主机（Host）**：
   - **Linux 无头中继主机（`hfut_relay`）**：适合校园网内 Ubuntu/Debian 长期后台运行。
   - **Windows / Linux 桌面胖客户端（本机主机模式）**：桌面 App 直接在进程内托管 `RelayServer`，共享本机登录态、学习通/雨课堂账号、`ffmpeg` 与 Agent/定时任务，并可随应用自动启停 `easytier-core` 与 `frpc`。

---

## 零、配对码快速连接（推荐）

新设备只需输入 8 位配对码，线路、密钥和设备凭据自动写入：

1. **生成配对码**：已连接中继的设备在「设置 → 连接学校平台 → 生成配对码」；桌面主机在「本机中继主机 → 一键开启主机 → 生成配对码」。码 10 分钟有效、只能用一次，关闭窗口即作废。
2. **输入配对码**：新设备在登录框或设置页点「输入配对码」。电脑优先 P2P（安装包自带 `bin\easytier-core.exe`），打不通自动改走公网 HTTPS；手机直接走 HTTPS。
3. **连接诊断**：逐项检查时区、公网、EasyTier、P2P 对端、中继 `/healthz`、设备凭据和中继端学校会话，并给出处理建议。

### 无头 Linux

- **中继主机出码**（不需要先有已连接设备）：在中继主机上以运行服务的同一用户执行 `hfut_relay pair-code`。它从 `~/.config/hfut-relay/relay.env`（或 `/etc/hfut-relay/relay.env`）读管理密钥，从同目录 `easytier.toml` 读 P2P 参数，向本机中继的 `/v1/admin/invite` 申请邀请后打印配对码，并等到对方用掉；`--no-wait` 打印后立即退出，`--json` 输出机器可读结果。管理密钥错 5 次后 10 分钟内拒绝。
- **命令行客户端入网**：`hfut_cli relay join --code XXXX-XXXX`。默认走公网 HTTPS（立即可用）；`--prefer p2p` 时写出 `tunnels/easytier-client.toml`，需另行常驻 `easytier-core -c <该文件> -r 15889`。凭据写入系统密钥库，无头机器需已解锁的 Secret Service。
- **命令行设备邀请别人**：已连接中继时 `hfut_cli relay pair-code [--wait]`。

### 配对码中转服务（公网 VPS）

- 程序：`dart compile exe --target-os=linux --target-arch=x64 bin/hfut_pair_broker.dart -o build/linux-relay/hfut_pair_broker`，放到 `/opt/hfut-pair-broker/`。
- 服务：[`hfut-pair-broker.service`](hfut-pair-broker.service)，只听 `127.0.0.1:18780`，无持久化。
- Nginx：把 [`nginx-pair-broker.location.example`](nginx-pair-broker.location.example) 加进 443 虚拟主机，对外地址为 `https://<域名>/rdv`（客户端默认内置 `https://livekit.acgzjd.cn/rdv`）。
- 安全：配对码经 PBKDF2 派生 AES-256-GCM 密钥和查询键，服务端只存查询键和密文，无法解密；领取一次即删除；单 IP 10 分钟内错 20 次即限流。中继签发的邀请 Token 15 分钟内未使用自动作废。
- 中继端在 `relay.env` 设置 `HFUT_RELAY_GATEWAY_KEY`（与 Nginx 访问密钥相同），受邀手机才能走公网 HTTPS。

---

## 一、快速构建无头服务端与 CLI

在开发机交叉编译纯 Dart 的 Linux x64 产物（不含 Flutter 依赖）：

```powershell
E:\dev\flutter\bin\dart.bat compile exe --target-os=linux --target-arch=x64 bin\hfut_relay.dart -o build\linux-relay\hfut_relay
E:\dev\flutter\bin\dart.bat compile exe --target-os=linux --target-arch=x64 bin\hfut.dart -o build\linux-relay\hfut_cli
```

---

## 二、公网中转服务器部署（EasyTier + frps + Nginx 443 双层鉴权）

### 1. EasyTier 公网引导与回退中转节点

安装 EasyTier v2.6.4 至 `/opt/easytier/`，参考 [`easytier-server.toml.example`](easytier-server.toml.example) 创建 `/etc/easytier/hfut.toml`（`chmod 600`）：

- 若云安全组放行 `11010/tcp` 与 `11010/udp`，引导地址可用 `tcp://<公网IP>:11010`。
- 若云厂商仅放行 `80/443`，可令 `easytier-core` 监听本地 `ws://127.0.0.1:11011`，通过 Nginx 443 的 `location = /et-ws` 暴露为 `wss://<域名>:443/et-ws`。注意 P2P UDP 打洞仍直接在两端物理出口之间发生。

校验与启动：

```bash
/opt/easytier/easytier-core --check-config -c /etc/easytier/hfut.toml
/opt/easytier/easytier-core -c /etc/easytier/hfut.toml -r 15880
```

### 2. frps 与 Nginx 双层鉴权

- `frps` 配置可参考 [`frps.toml`](frps.toml)。若公网既有 `frps` **未开启** TLS 强制校验，`frpc.toml` 中须设置 `transport.tls.enable = false`（不要照搬模板的 `tls.enable = true`）。
- 建议将 `frps` 暴露的 `18765` 端口置于安全组白名单之外或绑定 `127.0.0.1`，仅允许本机 Nginx 反代访问。
- 参考 [`nginx-hfut-relay.conf.example`](nginx-hfut-relay.conf.example) 配置 443 虚拟主机：
  - `location ^~ /pair/`：挂载 `auth_basic` 与 `auth_basic_user_file`（`chmod 640 root:www-data`）；
  - `location = /healthz` 与 `location ~ ^/(v1|api|media)/`：校验 `$http_x_relay_access_key`，不匹配直接返回 `403`；
  - `location = /et-ws`：开启 HTTP/1.1 Upgrade 转发至 EasyTier `127.0.0.1:11011`。

---

## 三、校园网 Linux 主机部署

1. 将编译好的 `hfut_relay`、`hfut_cli` 部署至 `~/.local/opt/hfut-relay/`（或 `/opt/hfut-relay/`），并将 `easytier-core`、`easytier-cli`、`frpc` 放入同级 `bin/` 目录。
2. 环境文件参考 [`relay.env.example`](relay.env.example)：
   - `HFUT_RELAY_PUBLIC_URL=https://<你的公网域名>`
   - `HFUT_RELAY_OWNER_KEY=<至少 32 位随机 hex>`
   - 可选 `HFUT_RELAY_ACCESS_KEY=<与 Nginx 相同的 Access Key>`（用于直曝端口场景应用层双重防护）。
3. 校园网系统服务参考 [`hfut-relay.service`](hfut-relay.service)（或用户级 `~/.config/systemd/user/`）。若保留局域网直连调试入口，可搭配 [`Caddyfile`](Caddyfile) 反代 `127.0.0.1:8765`。
4. EasyTier Host 配置参考 [`easytier-host.toml.example`](easytier-host.toml.example)，使用 `-r 15888` 隔离 RPC 端口，避免与同机客户端默认端口（`15889`）冲突；`--no-tun` 模式下发往主机虚拟 IP（如 `10.144.144.10:8765`）的连接会自动转回主机 `127.0.0.1:8765`。

---

## 四、桌面端胖客户端 & CLI 使用要点

- **桌面端本机主机模式**：在客户端「设置 -> 本机中继主机（胖客户端模式）」中填写监听端口与随机生成的管理密钥，按需开启 EasyTier P2P 或 frp 发布，点击「保存并启动本机主机」即可生成 `hfut-relay://v1/...` 连接口令或一次性设备 Token 供手机/外网设备配对。
- **P2P 隧道端口隔离约定**：
  - Host 侧 `easytier-core` 固定使用 `-r 15888`；
  - 客户端访客侧 `easytier-core` 固定使用 `-r 15889` 并映射回环端口（默认 `18766 -> <targetVirtualIp>:<targetPort>`）。
- **常用 CLI 命令**：
  - `hfut_cli relay p2p-config` / `hfut_cli relay p2p-status` / `hfut_cli relay frp-config`
  - `hfut_cli relay mode --mode p2p` / `hfut_cli relay pair ...`
  - 当公网 Nginx 启用了网关鉴权头时，可通过 `--relay-access-key` 或环境变量 `HFUT_RELAY_ACCESS_KEY` 传入。
