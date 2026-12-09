# 校园网中继

校园网内的 Linux 主机运行 `hfut_relay` 和 `frpc`。公网 VPS 运行 `frps` 和 Caddy。Windows、Android 和 Linux 的新版 Flutter 客户端只需要一个 HTTPS 地址，从校外读取课程、播放直播或录播、提交后台任务并取回结果。

[打开交互式架构图](CAMPUS_RELAY.html)

中继按单个校园账号部署，配对设备共享该账号可访问的课堂范围，后台任务和产物按设备隔离。使用有权访问及转播的课堂和录播，按学校规定选择可公开转发的范围。

## 已实现的链路

| 功能 | 运行位置与行为 |
| --- | --- |
| 实时课堂 | Linux 中继使用本地学校会话读取课表与通道。FFmpeg 拉取校园 RTMP，视频转封装为短窗口 HLS，经同一 HTTPS 域名送到内置播放器。客户端可保留 PPT、老师多画面。 |
| 网络波动 | 中继发现 HLS 分片停止更新时重启 FFmpeg。播放器根据播放进度、EOF 和原生错误重连，必要时替换本地解码实例。 |
| 录播 | 中继为播放签发限时地址，按需转发 Range 请求。受允许下载的录播可在 Linux 上导出 MP4 或 MP3。 |
| 课堂内容识别 | 转写任务在 Linux 提取音频，通过现有 DashScope 工作流生成带时间戳 TXT 和 SRT。用户确认费用后才排队。 |
| 配对码连接 | 已连接的设备或桌面主机生成 8 位配对码（10 分钟、一次性），新设备输入后自动配置 P2P 或公网 HTTPS 线路并取得设备凭据。公网中转服务只保存加密数据，见 `deploy/relay/README.md`。 |
| 扫码连接 | 客户端显示 3 分钟内有效的中继设备配对码。管理者在自己的手机浏览器扫描，对照短编号并输入中继管理密钥。客户端凭单独的校验值领取设备凭据。 |
| PPT 动态码 | 本地播放器支持持续识别。Linux 中继也可按计划采样 PPT 并裁剪识别到的二维码，供用户及时在官方客户端扫描。服务端截图的查看窗口为 15 秒。 |
| 后台答题 | 在中继队列约定执行时间。Linux 届时用题目文字或 PPT 截图调用百炼并保存建议答案，关闭外网客户端后仍可完成。答案由用户核对并在官方客户端操作。 |

学校账号在校内通过现有 CLI 登录。该流程继续处理学校要求的验证码或其它认证步骤。这里的二维码是 Linux 中继的设备配对，学校若提供经批准的官方扫码接口，可另行接入该身份提供方。

## 编译 Linux 服务端

有预编译的 Linux x64 服务包时，从包中取出 `hfut_relay` 和 `hfut_cli`。需要不同 CPU 架构时，可用目标 Linux 的 Flutter SDK 编译。

```bash
flutter pub get
mkdir -p build/relay
dart compile exe bin/hfut.dart -o build/relay/hfut_cli
dart compile exe bin/hfut_relay.dart -o build/relay/hfut_relay
```

运行主机需要 `ffmpeg`、`ffprobe`。使用学校账号登录时还需要当前登录会话的 Secret Service（如已解锁的 GNOME Keyring）与 `secret-tool`。

## 校园主机首次运行

使用同一 `--data-dir` 运行以下命令。CLI 的认证挑战输出包含本地验证码图片路径和挑战 ID。遇到学校要求的其他认证，按校方页面完成。

```bash
PROFILE="$HOME/hfut-relay-profile"
./hfut_cli --data-dir "$PROFILE" auth challenge --json
./hfut_cli --data-dir "$PROFILE" auth login --username YOUR_ACCOUNT \
  --challenge-id CHALLENGE_ID --captcha CODE --password-stdin
./hfut_cli --data-dir "$PROFILE" auth status --json

# 可选，启用课堂转写或答题
./hfut_cli --data-dir "$PROFILE" auth asr-key --api-key-stdin

# 预先生成并妥善保存管理密钥。交互式测试时从环境变量读取
read -rsp '中继管理密钥: ' HFUT_RELAY_OWNER_KEY
export HFUT_RELAY_OWNER_KEY
./hfut_relay --data-dir "$PROFILE" --public-url https://classroom.example.org
```

可从校园主机用 `curl -fsS http://127.0.0.1:8765/healthz` 验证侦听。默认媒体主机范围对应现有客户端预配置的校内服务。校园部署不同则用 `--media-hosts` 指定准确的上游主机列表。为中继进程配置出网限制，只允许校方 API、授权媒体节点及启用的识别服务。

## 后台常驻与 frp

1. 校园 Linux 安装 `deploy/relay/hfut-relay.service`。二进制放在 `/opt/hfut-relay/`，使用专用系统账号 `hfut-relay`。按 `relay.env.example` 建立权限为 0600 的 `/etc/hfut-relay/relay.env`。管理密钥可用 `openssl rand -hex 32` 生成。
2. 用同一登录用户运行下列导出命令，把学校会话交给 systemd 的加密凭据存储。识别功能启用时同样导出 DashScope 凭据，并为服务加入 unit 示例里的 `LoadCredentialEncrypted`。学校会话失效后在校内重新登录、更新加密凭据并重启中继。
3. 公网 VPS 安装 `frps.toml`，校园主机安装 `frpc.toml`。两端用相同的独立 `HFUT_FRP_TOKEN`。在校园主机设置 `HFUT_FRP_SERVER`，即 frps 的主机名。frpc 通过 CA 校验 frps 证书，证书的 SAN 应包含该主机名。
4. 公网 VPS 安装 `Caddyfile`。为 Caddy 服务设置 `HFUT_RELAY_DOMAIN`，将该域名的 DNS 指向 VPS。公网提供 Caddy 的 443（及证书签发所需的 80）和 frps 的控制端口 7000。经过 frp 映射的 18765 只绑定在 VPS 的 127.0.0.1。
5. 从校外访问 `https://classroom.example.org/healthz`，确认成功后在客户端的「设置 → 连接学校平台」保存中继地址，并点击「连接账号」扫码。课堂详情可发起下载、转写及中继 PPT 任务。「设置 → 连接学校平台 → 中继后台任务」可查看、取消和下载任务。

```bash
# 在有权读取 CLI 凭据的本地用户会话执行，避免在终端输出明文
set -o pipefail
./hfut_relay --data-dir "$PROFILE" --export-credential school-session \
  | sudo systemd-creds encrypt --name=school-session - /etc/hfut-relay/school-session.cred
# 启用转写/答题时执行
./hfut_relay --data-dir "$PROFILE" --export-credential dashscope-key \
  | sudo systemd-creds encrypt --name=dashscope-key - /etc/hfut-relay/dashscope-key.cred
```

部署适合绑定主机和系统服务的磁盘卷。保持时钟同步，为媒体缓存与产物设置磁盘配额，定期清理已下载产物。反向代理及诊断日志不要记录授权地址和请求头，播放地址可在有效期内直接读取。轮换中继管理密钥并重启会清空旧配对设备，客户端退出时会请求撤销自己的设备凭据。

## 后台队列 API

客户端协议为同一 origin 的 JSON，认证使用设备 Bearer Token，Flutter 兼容入口也接受 `Token` 请求头。服务器根据学校课表与详情查找课次和通道，调用者传 ID。任务由 `requestId` 去重。可选的 `notBefore` 指定未来七天内的 ISO 8601 时间。单个 worker 串行执行，已到期的任务按队列次序开始。重启后继续等待中的任务，运行中的任务标记为中断，避免自动重复付费。

| 方法 | 路径 | 用途 |
| --- | --- | --- |
| POST | `/v1/pair` | 生成短时配对挑战 |
| POST | `/v1/pair/{id}` | 携带 verifier 领取已批准的设备 token |
| GET | `/v1/jobs` | 当前设备的任务列表 |
| POST | `/v1/jobs` | 提交 `kind`、`courseId`、`sourceId`、`requestId`。转写与答题需 `confirmBilling: true` |
| GET / DELETE | `/v1/jobs/{id}` | 查询或取消任务 |
| GET | `/v1/jobs/{id}/{filename}` | 下载任务产物，支持 Range |
| POST | `/v1/invite` | 已配对设备签发 15 分钟内有效的一次性邀请 Token，供配对码使用 |
| DELETE | `/v1/device` | 撤销当前设备 |

当前允许 `video`、`audio`、`transcript`、`scan`、`answer`。PPT 任务从当时的直播取帧。答题是一次计划任务，可从界面安排稍后执行，也可通过上述 API 指定时间。现有客户端的校内接入、分屏和录播同步仍可使用。

## 本地验证与部署验收

`dart run tools/verify_relay.dart artifacts/player_fixture.mp4 [rtmp://127.0.0.1:19367/live/ppt]` 使用模拟课程和独立本地配置，验证设备批准、跨设备隔离、播放分片、录像 Range、FFmpeg 下载、任务持久化和撤销。可选 RTMP 测试源验证真正的转封装。测试不调用付费模型。

实际部署依次验收 HTTPS 域名、配对、校外播放 PPT／老师两路、录像跳转、FFmpeg 下载，再使用获准的样例测试一次转写和答题。关掉外网客户端后让一条预约任务运行，重开后核对结果。停掉 frpc 后断开一段时间再恢复，确认证书校验与重连正常。

配置参考 [frp TCP](https://gofrp.org/en/docs/features/tcp-udp/)、[frp 证书校验](https://gofrp.org/en/docs/features/common/network/network-tls/)、[Qwen 视觉请求](https://docs.modelstudio.console.alibabacloud.com/en/model-studio/qwen-vl-compatible-with-openai)。
