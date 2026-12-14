# Android 与 Linux

支持 Windows、Android 7.0/API 24 及以上、Linux x86_64。Android 安装包按 ABI 分包，普通手机选择 arm64-v8a。Linux 当前构建及原生验证环境为 Ubuntu 24.04 x86_64；其他发行版应安装对应系统库，较旧的 glibc 系统建议在目标发行版重新构建。

## 功能与平台差异

| 功能 | Android | Linux |
| --- | --- | --- |
| CAS 登录、自动续接、课程隐藏、历史记录 | 支持 | 支持 |
| 日历、回放筛选、亮暗主题、自定义背景 | 手机独立日程与聚焦播放布局，平板保留大屏课表；底部导航 | 桌面布局 |
| RTMP/HLS、分屏、回放同步、低延时策略 | 应用内分屏及全屏 | 内部分屏及独立窗口 |
| 视频/音频导出、转写、指定帧处理 | 内置 JNI 媒体库；系统文件选择器导出 | FFmpeg/FFprobe；支持 Agent CLI |
| 课程助手内嵌学习通和雨课堂 | Android 系统 WebView | WebKitGTK 4.1 |
| 安全凭据 | Android Keystore + AES-GCM | Secret Service 桌面密钥环 |
| 原 Windows 注册表账号迁移 | 不提供 | 不提供 |

各设备首次使用需登录，Windows 的加密凭据不跨系统复制。真实课堂仍需校园网、VPN 或配置好的外网代理。手机端保存到应用内的文件可从任务菜单导出；卸载应用会清理尚未导出的文件。

Android 有进行中的下载/转写时使用带通知的前台任务服务。系统可能要求通知权限；强制停止应用或系统终止进程会中断本地任务，历史仍会保存。Android 不创建桌面独立窗口，使用工作台分屏和视频全屏。

Android 以及未指定 cloudflared 的 Linux 使用阿里云官方临时上传接口传输音频，再提交原有异步识别任务。音频仅上传到签名指定的私有存储位置，ASR API Key 不发给对象存储；上传与提交均支持取消，任务 ID 保存后可继续轮询。识别仍按用户配置的服务计费。参考：[阿里云临时文件上传](https://help.aliyun.com/zh/model-studio/get-temporary-file-url)。

## 安装 Linux 包

Ubuntu 24.04 可安装 `.deb`，包管理器会解析运行库：

```bash
sudo apt install ./HFUTClassroom-1.1.0-Linux-x64.deb
hfut capabilities --json
```

使用 `.tar.gz` 时先安装运行依赖，再解压运行 `./start.sh`；`./start.sh --demo` 使用示例课程。Agent 使用同目录 `./hfut` 或 `./hfut_cli`。

```bash
sudo apt install libgtk-3-0t64 libwebkit2gtk-4.1-0 libmpv2 libsecret-tools gnome-keyring ffmpeg xdg-utils fonts-noto-cjk
tar -xzf HFUTClassroom-1.1.0-Linux-x64.tar.gz
cd HFUTClassroom-1.1.0-Linux-x64
./start.sh
```

自动登录需要已运行且已解锁的 Secret Service 密钥环。GNOME 桌面通常已具备；KDE 可使用兼容 Secret Service 的 KWallet。无图形会话的 CLI 也需要可用的 D-Bus 与密钥环，不会退回明文存储。

Linux 配置目录为 `${XDG_DATA_HOME:-$HOME/.local/share}/com.hfut.live/HFUTClassroom`，GUI 与 CLI 共享会话；CLI 的材料和任务位于其中的 `agent` 子目录。`--data-dir` 仍可创建独立配置。

## 构建

使用 Flutter 3.35.5 / Dart 3.9.2 验证。Android 需要 JDK 17、SDK 36、Build Tools 35 和 NDK 27.0.12077973；SDK 的已接受许可证允许 Gradle安装缺失的组件。Android 媒体库使用 `com.antonkarpenko:ffmpeg-kit-full:2.2.3`，播放器使用 `media_kit_libs_android_video`。应用内「设置 → 开源许可」提供相关许可和源码链接。

```bash
# Android，默认只生成 arm64 安装包；APK 位于 build/app/outputs/flutter-apk
bash tools/build-android.sh
# 可选增加其他 ABI，支持的设备分别安装对应包：
HFUT_ANDROID_PLATFORMS=android-arm64,android-arm,android-x64 bash tools/build-android.sh

# Linux 开发依赖（运行依赖另见上文）：
sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev libwebkit2gtk-4.1-dev libmpv-dev
bash tools/build-linux.sh
```

当前 Android 便于本地安装的 Release 构建使用开发签名；正式分发前应配置并长期保存自己的发布签名。不要把私钥、密码、`android/local.properties` 或个人配置提交到仓库。

## 验证

共享测试覆盖登录协议、持久化、上传取消、页面过渡及手机小屏/键盘布局。`integration_test/portable_test.dart` 使用隔离配置和本地测试视频，验证原生安全存储、媒体探测、MP3、帧截图、双路播放与播放器截图；Linux 另验证独立窗口。Android 在 API 33 x86_64 模拟器验证，ARM64 安装包需在实际手机确认硬件解码、网络与系统后台策略。未用真实课堂音频调用付费识别。

原生验证命令：

```bash
flutter drive --profile --target integration_test/portable_test.dart --driver integration_test/driver.dart -d linux
# Android 模拟器从宿主的 38683 端口读取 artifacts/player_fixture.mp4：
python3 -m http.server 38683 --bind 127.0.0.1 --directory artifacts
flutter drive --profile --target integration_test/portable_test.dart --driver integration_test/driver.dart -d emulator-5580
```

Linux 头部窗口使用 `window_manager`，独立窗口由 `desktop_multi_window` 创建，并在每个引擎注册播放器插件。Android 的入口跳过桌面插件初始化；文件导出使用 Storage Access Framework，凭据与媒体操作通过平台通道连接系统实现。
