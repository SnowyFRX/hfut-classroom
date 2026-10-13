# 工大课堂 · Flutter Windows 客户端

将合工大课程日历、直播画面、课堂录像、下载和转写整合到一个桌面应用。

## 功能

- 周历、月历与日程视图，包含历史课堂、录像和未来安排，支持课程及关键词筛选。
- 内置 HLS/RTMP/本地视频播放器，支持多画面分屏、独立窗口、回放同步定位和单路声音。
- 按课程筛选回放，导出 MP4、MP3，并按课程和课次归档。
- 整合原 transcriber_app 云端流程，生成全文、时间戳、SRT 和 JSON，支持导入本地媒体。
- 下载与转写队列、进度、取消、重试和持久化记录。
- CAS 验证码输入、SSO Token 交换、会话恢复、校园／外网模式及原版账号迁移。
- 已播放 PPT 的二维码截图识别及可配置的飞书推送。

## 启动

Windows Release 位于 `build\windows\x64\runner\Release\hfut_live.exe`。

```powershell
.\tools\run.ps1
# 仅查看界面和示例课程：
.\tools\run.ps1 -Demo
```

在应用右上角“连接账号”登录，可点击“导入原版账号”读取原工具保存的注册表账号。演示模式不会连接学校服务；真实课程需要校园网或 VPN，外网模式需配置可用代理。

转写在设置页填写 DashScope API Key、模型和 API 根地址，并配置 cloudflared。可导入原版转写设置。密码和密钥使用 Windows 凭据管理器保存。云端转写在开始前说明音频传输及服务商计费。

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
```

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
