# 工大课堂 · Flutter Windows 客户端

将合工大课程日历、直播画面、课堂录像、下载和转写整合到一个桌面应用。

## 功能

- 周历、月历与日程视图，包含历史课堂、录像和未来安排，支持课程及关键词筛选。
- 内置 HLS/RTMP/本地视频播放器，支持多画面分屏、独立窗口、回放同步定位和单路声音。
- 直播默认低延时，支持均衡／流畅优先、RTMP／HLS 协议选择、连接失败回退和一键追到最新。
- 按课程筛选回放，导出 MP4、MP3，并按课程和课次归档。
- 整合原 transcriber_app 云端流程，生成全文、时间戳、SRT 和 JSON，支持导入本地媒体。
- 下载与转写队列、进度、取消、重试和持久化记录。
- CAS 验证码输入、SSO Token 交换、会话恢复、校园／外网模式及原版账号迁移。
- 已播放 PPT 的二维码截图识别及可配置的飞书推送。

## 启动

Windows Release 位于 `build\windows\x64\runner\Release\hfut_live.exe`。

如果旧版本正在运行，独立发布的低延时版本位于 `build\windows\x64\runner\LowLatencyRelease\hfut_live.exe`。启动脚本会选择这两个目录中较新的可执行文件。

```powershell
.\tools\run.ps1
# 仅查看界面和示例课程：
.\tools\run.ps1 -Demo
```

在应用右上角“连接账号”登录，可点击“导入原版账号”读取原工具保存的注册表账号。演示模式不会连接学校服务；真实课程需要校园网或 VPN，外网模式需配置可用代理。

转写在设置页填写 DashScope API Key、模型和 API 根地址，并配置 cloudflared。可导入原版转写设置。密码和密钥使用 Windows 凭据管理器保存。云端转写在开始前说明音频传输及服务商计费。

## 直播延时

在直播工作台顶部或「设置 → 直播播放策略」切换策略，保存后会重新连接内置直播；独立窗口可以单独调整。

| 策略 | 自动模式首选 | 前向缓存上限目标 | RTMP 客户端缓冲 |
| --- | --- | --- | --- |
| 低延时（默认） | RTMP | 0.25 秒，不等待补满缓存 | 100 毫秒 |
| 均衡 | RTMP | 2 秒 | 500 毫秒 |
| 流畅优先 | HLS | 8 秒 | 3000 毫秒 |

自动模式遇到首选地址失败或 12 秒内未收到播放进度时，尝试该画面的备用地址。也可选择「仅 RTMP」或「仅 HLS」排查协议与代理问题，这两种模式不会回退。低延时 HLS 从最近一个分片开始，均衡／流畅分别从最近两个／三个分片开始。

暂停或网络卡顿后可点击「全部追到最新」或单路快进图标，重新连接并丢弃累计缓冲。每路画面显示实际协议及前缓冲；前缓冲不是教室到屏幕的端到端延时。服务器编码、关键帧间隔、HLS 分片和代理造成的延时仍然存在，表中数值不保证实际延时；低延时策略在不稳定网络上可能更容易卡顿。回放保持普通播放器配置。

## 开发与构建

使用 Flutter 3.35.5 / Dart 3.9.2 及 Windows C++ 构建工具验证。

```powershell
flutter pub get
flutter analyze
flutter test
flutter build windows --release

# 自动查找本机 SDK，运行检查并构建：
.\tools\build.ps1

# 可选：把本机 FFmpeg、FFprobe、cloudflared 放进发布目录：
.\tools\build.ps1 -BundleTools

# 将较新的 Release 目录打包为高压缩率 7z（需要 7-Zip）：
.\tools\package.ps1
```

便携包位于 `build\packages`，包含播放器、媒体处理工具、VC++ x64 运行库、中文启动说明、第三方许可证、文件清单和压缩包的 SHA256。解压后运行「启动.cmd」或 `hfut_live.exe`。打包脚本支持 `-ReleaseDirectory`、`-OutputDirectory`、`-Name`、`-CrtDirectory` 和 `-Format zip/7z/both`；重复打包时请指定新的包名。

小体积构建使用独立 Dart 符号文件与编译内核图标分析，保留真正使用的图标。`tools/build-compact-media.sh` 在 Ubuntu/WSL 中交叉编译 FFmpeg 8.1.1 与 LAME 3.100，保留原生解复用器、解码器、MP4 封装、网络协议、必要的音频滤镜及 MP3 编码；不包含项目未使用的视频编码器、设备采集与额外滤镜。需要 `gcc-mingw-w64-x86-64-posix make nasm pkg-config libz-mingw-w64-dev`。下载源码并按脚本内固定 SHA256 校验后，将输出目录及下载目录作为两个参数传入。构建工作目录在输出磁盘中，建议使用空间充足的磁盘。

打包定制工具时用 `-MediaToolsDirectory <输出目录>\bin`，脚本同时复制所需 DLL、许可证与构建说明。可运行 `dart run tools/verify_compact_media.dart <定制工具目录> <完整 FFmpeg.exe> <验证输出目录>` 验证探测、转换、原码导出及认证 HTTP/HLS。云端转写仍使用官方签名 cloudflared；不需要首次联网下载工具。

播放无需安装 MPV 或 VLC。导出媒体需要 FFmpeg/FFprobe，转写还需要 cloudflared；应用会优先查找程序目录下 `tools` 子目录，其次使用设置路径或 PATH。发布时保留整个 Release 目录中的 DLL 和 data，不要只复制 EXE。

## 测试

```powershell
flutter test
# 先创建原生播放测试素材：
New-Item -ItemType Directory -Path artifacts -Force
ffmpeg -f lavfi -i testsrc2=size=640x360:rate=24 -f lavfi -i sine=frequency=440:sample_rate=44100 -t 8 -c:v libx264 -c:a aac -y artifacts/player_fixture.mp4
flutter test integration_test/desktop_test.dart -d windows
```

`tools/platform_smoke_test.dart` 是需要校园连接的可选真实接口测试；通过 `HFUT_TEST_USERNAME` 和 `HFUT_TEST_PASSWORD` 进程环境变量提供账号，避免把凭据写入代码或日志。

实现细节与验证边界见 [docs/IMPLEMENTATION.md](docs/IMPLEMENTATION.md)。原平台研究见 [LIVE_PLATFORM_RESEARCH.md](LIVE_PLATFORM_RESEARCH.md)。

## 原文件

原 Python 程序、`transcriber_app`、VLC 库和 `out` 原位保留，已从新仓库排除；Flutter 应用不依赖这些文件。
