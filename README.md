# 工大课堂直播姬

合肥工业大学智慧课堂的第三方跨平台客户端：课表日历、直播与回放、下载与 AI 转写、学习通／雨课堂课程助手与自动签到，以及部署在校园网内、校外也能连回来的中继服务。

支持 **Windows**、**Android**、**Linux**，另有面向脚本与 Agent 的命令行工具。

[下载最新版本](https://github.com/asidjwiaijd/hfut-classroom/releases/latest) · [使用说明](docs/USAGE.md) · [校园中继](docs/CAMPUS_RELAY.md) · [命令行](docs/CLI.md)

![课程日历](docs/screenshots/desktop-calendar.png)

> 截图均为演示模式下的示例课程（`--demo`），不包含真实账号数据。

## 截图

| 播放工作台 | 快速配置：本机 / 中继 / 主机 |
| --- | --- |
| ![播放工作台](docs/screenshots/desktop-player.png) | ![快速配置](docs/screenshots/desktop-quick-setup.png) |
| **回放资料库** | **暗色主题** |
| ![回放资料库](docs/screenshots/desktop-library.png) | ![暗色主题](docs/screenshots/desktop-calendar-dark.png) |
| **下载与转写** | **智能体** |
| ![下载与转写](docs/screenshots/desktop-jobs.png) | ![智能体](docs/screenshots/desktop-agent.png) |

手机布局（Android）：

<p>
  <img src="docs/screenshots/phone-calendar.png" alt="手机：课程日历" width="230">
  <img src="docs/screenshots/phone-workspace.png" alt="手机：播放工作台" width="230">
  <img src="docs/screenshots/phone-library.png" alt="手机：回放资料库" width="230">
</p>

## 功能

**课表与播放**
- 周历、月历、日程视图，整合历史课堂、录像和未来安排；可隐藏不属于自己的课程。
- 内置 RTMP／HLS 播放器：多画面分屏、独立窗口、回放多路同步；直播默认低延时，可一键追到最新。
- 按课程导出 MP4／MP3，调用阿里云百炼（DashScope）生成带时间戳的全文、SRT 和 JSON。

**课程助手与自动签到**
- 在应用内登录学习通和雨课堂（多账号独立会话），读取课程与课堂活动。
- 全天候自动签到：学习通通过环信 IM 实时收到签到推送后秒签，并低频轮询兜底；雨课堂后台轮询签到。
- 普通签到、位置签到自动完成；手势、签到码等需要人工的签到会第一时间推送提醒，同一活动只提醒一次。
- **二维码签到**：中继找到正在直播且带 PPT 画面的课次，从直播画面里持续识别老师投屏的签到二维码并立即提交，签上后通知。
- 登录失效时，轮询会持续失败；超过 5 分钟后提醒重新登录，不会悄悄停止签到。

**校园中继（校外使用）**
- 校园网内的 Linux 主机（或一台 Windows 电脑）作为中继，校外的手机和电脑通过 EasyTier P2P 或公网 HTTPS 访问课表、直播和回放，并把下载、转写、自动签到放到中继上 24 小时运行。
- **8 位配对码**：在已连接的设备或中继主机（含无头 Linux：`hfut_relay pair-code`）上生成，新设备输入后自动配置线路与凭据。配对码 10 分钟有效、只能用一次，中转服务只保存加密数据。
- 瘦客户端可以给中继登录学校账号。密码加密保存，会话过期时中继自动续登；密码错误时停用自动续登，避免账号被锁。
- 顶栏「快速配置」三选一：本机直连 / 连接中继 / 本机作主机。

**命令行与智能体**
- `hfut_cli` 支持课程查询、录播下载、截图采样、后台转写、检索与总结，输出 JSON，适合脚本和 Agent 调用（见 [CLI 说明](docs/CLI.md)）。
- 应用内「智能体」可按计划执行课堂相关任务。

所有课表、签到、预约时间一律按北京时间（UTC+8）计算，与设备时区无关。

## 下载与安装

在 [Releases](https://github.com/asidjwiaijd/hfut-classroom/releases/latest) 下载对应平台的包，每个包都附带 SHA256 校验值。

| 平台 | 文件 | 说明 |
| --- | --- | --- |
| Windows 10/11 x64 | `HFUTClassroom-<版本>-Windows-x64.7z` | 解压后运行 `启动.cmd` 或 `hfut_live.exe`；已附带 FFmpeg、cloudflared、EasyTier 和 VC++ 运行库。课程助手需要 Microsoft Edge WebView2 |
| Android 7.0+（arm64） | `HFUTClassroom-<版本>-Android-arm64.apk` | 直接安装；使用开发签名，可覆盖安装上一版 |
| Linux x64 | `HFUTClassroom-<版本>-Linux-x64.deb` / `.tar.gz` | Ubuntu 24.04 推荐 `.deb`；运行依赖见 [Android 与 Linux 说明](docs/PORTABILITY.md) |
| 校园中继（Linux x64） | `HFUTClassroom-<版本>-Relay-Linux-x64.tar.gz` | `hfut_relay`、`hfut_cli`、`hfut_pair_broker` 与部署模板，见 [中继部署](deploy/relay/README.md) |

首次使用：

1. 在校园网（或 VPN）内打开应用，右上角「连接账号」登录学校统一认证；只想看看界面可以用演示模式（Windows 运行 `演示模式.cmd`，Linux 运行 `./start.sh --demo`）。
2. 在校外：在已连好中继的设备或中继主机上生成配对码，新设备在顶栏「快速配置 → 连接中继」里输入即可。
3. 课程助手：「课程助手」页登录学习通／雨课堂，在「自动签到」面板打开全天候自动签到。

## 校园中继

中继由三部分组成：

- 校园网内的 `hfut_relay`：负责学校会话、拉流转封装、后台任务和自动签到。
- EasyTier P2P 节点或 frp 隧道：让校外设备连回校园网。
- 可选的公网配对码中转服务 `hfut_pair_broker`。

部署步骤、systemd 单元和 Nginx 模板见 [deploy/relay/README.md](deploy/relay/README.md)，架构与安全说明见 [docs/CAMPUS_RELAY.md](docs/CAMPUS_RELAY.md)。

```bash
# 在中继主机上为新设备生成配对码（无头 Linux 也可以）
hfut_relay pair-code --env-file ~/.config/hfut-relay/relay.env
# 在另一台 Linux 上用配对码加入
hfut_cli relay join --code XXXX-XXXX
```

## 从源码构建

需要 Flutter 3.35.5（Dart 3.9.2）。

```powershell
flutter pub get
flutter analyze
flutter test

# Windows：构建并附带 FFmpeg / cloudflared / EasyTier，再打包为 7z
pwsh tools/build.ps1 -BundleTools
pwsh tools/build-cli.ps1
pwsh tools/package.ps1
```

```bash
bash tools/build-android.sh     # Android APK（JDK 17、SDK 36、NDK 27）
bash tools/build-linux.sh       # Linux 桌面 .deb / .tar.gz
dart compile exe bin/hfut_relay.dart -o hfut_relay   # 校园中继
```

更多构建、打包和测试细节见 [docs/USAGE.md](docs/USAGE.md) 与 [docs/PORTABILITY.md](docs/PORTABILITY.md)。README 截图由 `integration_test/readme_screenshots_test.dart` 生成：

```powershell
flutter test integration_test/readme_screenshots_test.dart -d windows
```

## 文档

| 文档 | 内容 |
| --- | --- |
| [docs/USAGE.md](docs/USAGE.md) | 隐藏课程、外观、回放同步、直播延时策略、构建与测试 |
| [docs/PORTABILITY.md](docs/PORTABILITY.md) | Android 与 Linux 的功能差异、安装、运行库与构建 |
| [docs/CAMPUS_RELAY.md](docs/CAMPUS_RELAY.md) | 校园中继架构、链路与安全边界 |
| [deploy/relay/README.md](deploy/relay/README.md) | 中继、配对码中转、EasyTier／frp 部署 |
| [docs/CLI.md](docs/CLI.md) | 命令行工具 |
| [docs/IMPLEMENTATION.md](docs/IMPLEMENTATION.md) | 实现细节与验证范围 |

## 隐私与安全

- 学校账号密码、平台会话、API Key 存放在系统凭据库（Windows 凭据管理器、Android Keystore、Linux Secret Service）。无头 Linux 中继没有密钥环时，改存为用中继管理密钥加密的文件。
- 中继按单个校园账号部署，配对设备共享该账号可访问的课堂范围；后台任务与产物按设备隔离。
- 配对码中转服务只保存加密后的连接信息，按次领取，并限制请求频率。

## 声明

本项目是学生自制的非官方工具，与合肥工业大学、超星学习通、雨课堂均无关联。请只访问自己有权访问的课堂与录像，转播和下载范围以学校规定为准。自动签到、自动答题等功能只是辅助，使用前请确认符合课程要求，由此产生的后果由使用者自行承担。

课程助手的平台接口参考了 [course_helper](https://github.com/AneryCoft/course_helper)。第三方组件及许可证见 [packaging/THIRD_PARTY.txt](packaging/THIRD_PARTY.txt) 和应用内「设置 → 开源许可」。
