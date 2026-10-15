# 小体积便携版

2026-10-15 实测，功能流程保留直播、回放、MP4 原码导出、MP3 转换及云转写预处理。

| 指标 | 原包 | 小体积包 |
| --- | ---: | ---: |
| 分发文件 | ZIP 207.17 MiB | 7z 35.98 MiB |
| 相同 7z 格式对照 | 143.44 MiB | 35.98 MiB |
| 解压后的文件总长度 | 566.57 MiB | 149.31 MiB |
| FFmpeg / FFprobe 及共享依赖 | 433.53 MiB | 约 19.54 MiB |
| MaterialIcons 字体 | 1,645,184 字节 | 8,856 字节 |

压缩包体积相较原 ZIP 减少 82.63%，相较先前同内容 7z 减少 74.91%；解压后减少 73.65%。使用 7-Zip 的 LZMA2、128 MiB 字典、固实压缩和最高压缩级别。目录中所有运行文件与第三方许可一并提供，不依赖首次联网下载工具。

## 构建

- `tools/build.ps1` 将 Dart 符号输出到独立目录；调试符号应保留以便后续恢复堆栈，无需随便携包分发。
- `tools/subset-icons.ps1` 调用 Flutter SDK 自带的常量分析器与字体裁剪工具，只保留内核中实际使用的 72 个 MaterialIcons 码位；遇到动态图标构造会拒绝裁剪，避免静默漏字。
- `tools/build-compact-media.sh` 固定 FFmpeg 8.1.1 与 LAME 3.100 源码 SHA256，交叉编译 Windows x64 共享库。保留原生媒体读取和解码能力、必要音频滤镜与 MP3 编码；移除当前流程未使用的视频编码器、采集设备与额外滤镜。
- 复制 zlib 和 MinGW 线程运行库，避免开发机 PATH 隐藏缺失依赖。cloudflared 保留官方签名原文件，播放器和图形兼容库保留。
- `tools/package.ps1 -MediaToolsDirectory <目录>\bin -Format 7z` 生成文件哈希清单及压缩包 SHA256。可通过 `-Format zip/both` 生成兼容格式；打包完成后更新 `build/latest-release.txt` 供启动脚本选择最新成品。

## 验证

- Flutter analyze：无问题；17 项单元与组件测试通过。
- `tools/verify_compact_media.dart`：11 项检查通过，包括 AAC、PCM、FLAC、Opus、Vorbis、MP3、无音轨检测、MP4 原码流哈希一致、HTTP 认证头与 Range、HLS 认证分片、HTTPS/RTMP 协议编入检查。
- 解压后的 155 个清单文件 SHA256 全部匹配。
- 对主目录与 tools 子目录的所有原生二进制检查导入 DLL，无缺失依赖。
- 清理开发工具 PATH 后，解压程序仍可启动并创建响应正常的「工大课堂」窗口。

HTTPS/RTMP 项目验证了协议已编入，认证 HTTP/HLS 使用本地测试服务器；本次没有向付费云转写服务提交任务。云端识别逻辑未修改，付费服务仍需使用者的有效配置。
