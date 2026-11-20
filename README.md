# 工大课堂直播姬 · Flutter 客户端

支持 Windows、Android 和 Linux，将合工大课程日历、直播画面、课堂录像、下载和转写整合到一个应用。

Android 使用底部导航和内部分屏，Linux 保留桌面独立窗口并支持 Agent CLI。安装、运行库、分包构建和验证范围见 [Android 与 Linux 说明](docs/PORTABILITY.md)。

「课程助手 → 平台课程」在客户端内打开学习通和雨课堂。平台右侧菜单可添加或切换独立的账号会话。登录后点页顶的「读取平台课程」，客户端通过当前会话读取课程列表。读取格式参考 [course_helper](https://github.com/AneryCoft/course_helper)，登录验证和课堂活动由平台处理。Windows 需要 Microsoft Edge WebView2。Android 的独立账号会话取决于系统 WebView 的多配置文件支持。

## 功能

- 周历、月历与日程视图，包含历史课堂、录像和未来安排，支持课程及关键词筛选。
- 隐藏不属于自己的整门课程或单次课堂；支持隐藏管理、临时查看及恢复，重启和同步后保留设置。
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

转写在设置页填写 DashScope API Key、模型和 API 根地址。Windows 使用 cloudflared；Android 及默认的 Linux 使用官方临时上传接口。Windows 可导入原版转写设置。密码和密钥分别由 Windows 凭据管理器、Android Keystore 或 Linux 桌面密钥环保护。云端转写在开始前说明音频传输及服务商计费。

## 隐藏不属于自己的课程

在周历中右键课堂，或在课堂详情、日程卡片、回放卡片的「⋯」菜单中，选择「隐藏整门课程（同名同教师）」或「仅隐藏本次课」。整门课程按名称、教师及学院匹配；教师缺失时再按教室区分。隐藏同时影响日历、回放列表和正在进行的课堂推荐，原始课程缓存、下载及转写记录会保留。

日历和回放列表的「隐藏管理」可以临时显示已隐藏记录、单独恢复或全部恢复；即使同步后该课程不在当前列表，仍可以移除隐藏设置。隐藏设置保存在本机，演示模式与真实课程分开保存。临时显示开关只在本次运行有效。

## 外观与操作

「设置 → 外观」提供亮色、暗色、跟随系统三种模式，支持预设配色、自定义 RGB／HEX 主题色和背景色。本地背景图片覆盖整个客户端，上层面板默认半透明，可调节不透明度及背景图片强度。课程菜单可以单独设置同名同教师课程的颜色。外观选择立即保存，视频区域保持深色。

窗口标题为「工大课堂直播姬」，已移除侧边品牌块和系统白色标题栏，改用统一的主题拖动栏；支持双击最大化、最小化、还原和关闭。页面按需创建并保留状态，隐藏页不再参与布局；课表缓存时间与重叠布局，网格由一次绘制完成，播放和任务进度不会使后台课表重复构建。

日历标题可打开日期选择；日程视图前后移动一天，周历移动一周，月历移动一个月。月历中的课程可直接打开，搜索支持一键清除。日历与回放分别保留搜索和课程筛选，切换页面互不影响。回放使用按时间排列的列表；下载与转写支持搜索和状态筛选，文字窗口支持复制当前页。Alt+1～5 切换主要页面，Ctrl+R 同步课程。

## 回放同步与历史恢复

播放工作台底部默认开启「回放同步」，分屏和独立回放窗口的播放、暂停、拖动进度与倍速会联动。可选择基准画面、「立即对齐」、从头播放，并通过「时间校准」设置各路相对录制起点（前后 600 秒）。关闭同步后各路独立控制。播放中定期检查偏差，超过 350 毫秒时校正，并限制校正频率；画面缓冲时共同等待。直播不加入回放同步。

登录框和设置中可以启用自动登录，密码加密保存在系统凭据库。重启优先恢复业务会话和 Cookie，过期后使用保存的密码重新登录；临时断网保留凭据。验证码允许留空提交，服务端返回验证码要求时才提示补填；短信认证仍需按学校要求完成。明确退出登录会关闭下次自动连接。下载与转写历史按条保存，带原子写入和备份；旧记录会迁移，下载目录内的完整转写文件也会补回缺失记录。关闭窗口立即隐藏界面，并行清理播放器及任务，清理设有等待上限。

## 直播延时

在直播工作台顶部或「设置 → 直播播放策略」切换策略，保存后会重新连接内置直播；独立窗口可以单独调整。

| 策略 | 自动模式首选 | 前向缓存上限目标 | RTMP 客户端缓冲 |
| --- | --- | --- | --- |
| 低延时（默认） | RTMP | 0.75 秒，不等待补满缓存 | 250 毫秒 |
| 均衡 | RTMP | 2 秒 | 500 毫秒 |
| 流畅优先 | HLS | 8 秒 | 3000 毫秒 |

自动模式遇到首选地址连接失败或超时未收到有效媒体数据时，尝试该画面的备用地址。开播前进入会显示等待状态并自动重试，仍可切换页面或关闭画面。也可选择「仅 RTMP」或「仅 HLS」排查协议与代理问题，这两种模式不会回退。低延时 HLS 从最近一个分片开始，均衡／流畅分别从最近两个／三个分片开始。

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

## Agent 与命令行

`tools/build-cli.ps1` 构建独立的 `hfut_cli.exe`，支持课程查询、录播下载、音频提取、后台转写、转写检索、总结归档以及指定时间的录播截图。截图可通过 `--at 00:15:30.500,120` 选取时间点，或通过 `--from 60 --to 180 --every 30` 批量采样，输出 PNG/JPEG 和包含时间戳的索引。JSON 输出、后台任务与幂等请求适合 Agent 调用。

详细命令见 [CLI 使用说明](docs/CLI.md)，配套 Skill 为 [hfut-classroom](skills/hfut-classroom/SKILL.md)。`-InstallSkill` 安装到当前用户的 Codex skills 目录。媒体工具的精简构建现增加 PNG/JPEG 编码、缩放与帧时间信息，仅为截图增加所需功能。

## 测试

```powershell
flutter test
# 先创建原生播放测试素材：
New-Item -ItemType Directory -Path artifacts -Force
ffmpeg -f lavfi -i testsrc2=size=640x360:rate=24 -f lavfi -i sine=frequency=440:sample_rate=44100 -t 8 -c:v libx264 -c:a aac -y artifacts/player_fixture.mp4
flutter drive --profile --target integration_test/desktop_test.dart --driver integration_test/driver.dart -d windows
# 专门验证回放分屏、独立窗口、倍速/定位、校准和关闭：
flutter drive --profile --target integration_test/replay_sync_test.dart --driver integration_test/driver.dart -d windows
```

`tools/platform_smoke_test.dart` 是需要校园连接的可选真实接口测试；通过 `HFUT_TEST_USERNAME` 和 `HFUT_TEST_PASSWORD` 进程环境变量提供账号，避免把凭据写入代码或日志。

多窗口集成测试使用上述 Profile 入口，保证子窗口运行真正的应用入口；Debug 模式的 media_kit 热重启引用清理不支持多个引擎共用一个进程。回放同步的原生测试已覆盖三路本地/独立窗口、偏差校正及退出，测试环境中清理约 0.5 秒；实际耗时取决于网络和设备。

实现细节与验证边界见 [docs/IMPLEMENTATION.md](docs/IMPLEMENTATION.md)。原平台研究见 [LIVE_PLATFORM_RESEARCH.md](LIVE_PLATFORM_RESEARCH.md)。

## 原文件

原 Python 程序、`transcriber_app`、VLC 库和 `out` 原位保留，已从新仓库排除；Flutter 应用不依赖这些文件。
