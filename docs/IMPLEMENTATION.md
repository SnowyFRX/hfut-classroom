# 实现与验证

## 原生应用结构

`lib/models` 定义课程、教务课、画面、任务和转写数据；`lib/services` 处理登录、平台接口、凭据、播放器、任务队列、FFmpeg、ASR 和二维码；`lib/ui` 包含日历、工作台、回放库、任务与设置界面。Windows runner 为每个子窗口注册插件。

应用以 Flutter/Dart 运行，不调用原 Python 程序或外置 MPV/VLC。内置播放使用 media_kit 原生视频库。FFmpeg/FFprobe 用于媒体导出，cloudflared 用于向原转写工具使用的 ASR 服务传输音频。

## 学校平台数据

登录复现当前 CAS 网页的初始化参数、AES-ECB/PKCS7 密码处理、账号预检查、表单提交和 SSO 跳转。最终通过 `/api/login` 交换业务 Token；HTTP 会话携带 Cookie，业务请求头仅发送给配置的业务源。遇到验证码可人工输入；短信认证或学校要求更改账号信息时提示使用官方页面处理。

课程日历合并 `/api/c/live/list` 与教务课 `/api/c/live/course/list`、`/api/c/resource/list`。通过排课 ID 和日期关联历史课堂与录像，保留未来课堂；1970 年等异常时间不会进入日期格。缓存可离线查看。

直播保留 `playUrl`、`url`、`httpUrl` 全部有效地址，去重并分别进行代理映射。低延时／均衡优先 RTMP，流畅优先 HLS；自动模式在连接失败或首个播放进度超时后尝试备用地址，强制协议模式不回退。教务课录像通过 `/api/c/resource/detail` 的 `fileList.httpPath` 读取；普通已结束直播的 RTMP 地址不作为录像。未发布录像、服务权限拒绝和媒体没有声音均显示明确提示。

## 播放与窗口

每路画面持有独立 Player/VideoController，可设置 1/2/3 列、暂停／播放、单路全屏、音频选择及回放同步定位。默认在工作台仅启用一路音频。通过 desktop_multi_window 创建真正的原生独立窗口，子窗口注册原生播放器插件。关闭画面、子窗口或主窗口会释放播放器和后台进程。

播放器创建后主动请求 Flutter 帧，解决 VideoController 等待 post-frame 初始化造成的停顿。

Windows 构建使用 `windows/media_kit_patch` 中的最小上游补丁，修复 media_kit_video 2.0.1 在创建子窗口后将主窗口消息误路由到子窗口的问题。窗口回调按 HWND 分配；只替换插件的一个 C++ 文件，保留上游许可，不修改全局 Pub 缓存。升级依赖时 CMake 版本检查要求重新审查补丁。

直播通过 libmpv 属性限制前向缓存、取消磁盘及后向缓存，按策略设置 cache-pause、音频缓冲和解码线程；RTMP 额外设置 rtmp_live、rtmp_buffer、tcp_nodelay，HLS 设置 live_start_index。协议白名单显式包含 RTMP／RTMPS。所有选项在打开媒体前设置，策略切换及追到最新通过串行重新连接处理，仍保留单路音频选择及每个地址的认证头。窗口参数携带全部备选地址、策略和按地址限定的认证头。回放不应用直播参数。

## 下载与转写

任务队列同时处理最多两个任务，支持进度、取消、失败重试和跨启动历史记录。中断任务标记为失败，避免错误显示仍在运行。输出按课程归档，并加入课次日期、画面名称和唯一编号；处理期间使用 `.part` 文件，成功后再改为正式文件。

转写先提取单声道 MP3，然后只将该音频通过随机路径提供给临时隧道。单文件 HTTP 服务支持 GET、HEAD 和 Range，不提供目录浏览。通过 DashScope 异步 REST API 提交、轮询并下载结果，同时检查子任务状态。结果地址请求不携带 ASR API Key。任务结束、失败或取消后关闭隧道和本地服务。已提交的云端任务可能继续处理，取消本地等待不能保证停止服务商计费。

输出包含 MP3、全文 TXT、带时间戳 TXT、SRT 及 JSON。可在应用内查看三种文字视图，也能导出副本。本次开发没有向付费 ASR 服务上传课堂音频。

## 凭据与原项目

账号、可选记住的密码、业务 Token、ASR Key 和飞书 Secret 保存在当前用户的 Windows 凭据管理器。普通设置与缓存位于应用支持目录。可通过界面导入原注册表账号及 `.video_transcriber/config.json`；导入后仍由用户点击保存或登录。

原 Python 源码、VLC 库和旧打包产物原位保留，通过 `.gitignore` 排除，不进入新 Flutter 仓库。当前新代码没有硬编码账户密码或飞书 Secret。

## 验证范围

- 单元与组件测试：CAS 加密向量、SSO Token 交换、分页、错误状态、日历关联、跨日课堂、异常时间、回放解析、代理地址、字幕时间戳、ASR 请求和取消、Range 服务及最小桌面尺寸。
- 真实学校接口测试：登录、直播列表、教务课和录像详情；测试凭据只通过进程环境传递。
- Windows 集成测试：凭据加密读写、两路原生解码、实际视频帧、独立窗口创建、FFmpeg 音频导出、本地 HLS 播放、RTMP 失败回退、播放器属性读取验证、策略切换及重新连接。
- Windows Release 构建。

真实云端识别、飞书推送和外网代理链路未进行远端操作测试，需要使用者自己的配置与网络条件。

## 上游文档

- [media_kit](https://pub.dev/packages/media_kit)
- [mpv 缓存与低延时选项](https://mpv.io/manual/stable/)
- [FFmpeg RTMP 参数](https://ffmpeg.org/ffmpeg-protocols.html#rtmp)
- [FFmpeg HLS 起始分片参数](https://ffmpeg.org/ffmpeg-formats.html#hls)
- [desktop_multi_window](https://pub.dev/packages/desktop_multi_window)
- [阿里云文件转写 REST API](https://help.aliyun.com/zh/model-studio/fun-asr-recorded-speech-recognition-http-api)
- [Flutter Windows 开发](https://docs.flutter.dev/platform-integration/windows/setup)
