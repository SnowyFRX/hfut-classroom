# HFUT Classroom CLI

独立的 Windows / Linux 命令行工具，面向 Agent、脚本和 Skill。无需打开桌面窗口。源码入口为 `bin/hfut.dart`；Windows 构建运行 `tools/build-cli.ps1`，可指定 `-OutputDirectory`、`-MediaToolsDirectory`、`-CloudflaredPath`、`-InstallSkill` 和 `-Archive`（生成并校验 7z）。Linux 运行 `bash tools/build-linux.sh`，包内提供 `./hfut` 和 `./hfut_cli`；下列 Windows 示例中的 `.\hfut_cli.exe` 可替换为 `./hfut`。输出包含逐文件 SHA256 清单。

## 常用命令

```powershell
.\hfut_cli.exe capabilities --json
.\hfut_cli.exe auth status --json
.\hfut_cli.exe sessions list --course "高等数学" --date yesterday --json
.\hfut_cli.exe recordings list --session-id "返回的课程 ID" --json
.\hfut_cli.exe classroom prepare --session-id "课程 ID" --ensure-transcript --wait --json
.\hfut_cli.exe transcript read --job-id "任务 ID" --chunk 1 --json
.\hfut_cli.exe transcript search --job-id "任务 ID" --query "导数" --context 2 --json
.\hfut_cli.exe frames capture --session-id "课程 ID" --channel ppt --at 00:15:30.500,120 --wait --json
.\hfut_cli.exe frames capture --file "D:\录播.mp4" --from 60 --to 180 --every 30 --format jpg --wait --json
.\hfut_cli.exe jobs wait --job-id "任务 ID" --timeout 60 --json
.\hfut_cli.exe summary save --session-id "课程 ID" --input "总结.md" --title "高等数学课堂总结" --json
```

`--at` 使用秒数或 HH:MM:SS.mmm，选择首个不早于目标的解码帧。多个时间以逗号分隔；也可用 `--from/--to/--every` 范围采样。默认最多 100 帧，`--limit` 上限 1000，默认宽度不超过 1600，可指定 `--width 1920`。支持 PNG、JPEG，返回图片路径、请求时间、实测帧时间和 frames.json 索引。

`--channel auto` 的截图优先课件通道，音频优先非课件通道；`ppt`/`teacher` 依通道名称选择。使用 `recordings list` 返回的 `--source-id` 可精确选择。导出遵守课程的下载权限。`--file` 只接受本地文件，用于已有媒体的离线处理。

## 登录和配置

默认复用桌面配置、系统安全存储中的业务会话和 DashScope Key。`--data-dir PATH` 可使用隔离配置与凭据，适合测试/多个配置。Windows 共享目录位于 `%APPDATA%\com.hfut.live\hfut_live\HFUTClassroom`；Linux 位于 `${XDG_DATA_HOME:-$HOME/.local/share}/com.hfut.live/HFUTClassroom`，凭据通过 Secret Service 密钥环保存，需要运行 D-Bus 和已解锁的兼容密钥环。CLI 只写其下的 `agent` 目录和凭据，不操作桌面任务队列。

`auth challenge` 返回 challengeId、验证码图片路径和认证要求。5 分钟内用 `auth login --username NAME --challenge-id ID --captcha CODE --password-stdin` 输入密码；也可通过 `HFUT_USERNAME`、`HFUT_PASSWORD` 提供。挑战的 Cookie 和隐藏字段保存在系统安全凭据库；图片/挑战 ID 可见。短信或学校要求完善账号信息时按官方流程处理。

Token 登录用 `auth token --token-stdin` 或 `HFUT_TOKEN`；不要把凭据放到命令行。`auth asr-key --api-key-stdin` 保存识别密钥，也可设置 `DASHSCOPE_API_KEY`。`auth logout` 清除本地业务会话和 CLI 挑战；不会撤销服务器其他会话。

## 任务与输出约定

所有命令默认输出单个 JSON（`--json` 可显式标记），格式为 `{schemaVersion:1, ok:true, command, data}`；失败为 `ok:false,error:{code,message}`。成功提交任务不表示任务完成，检查 `data.state`。退出码：0 成功或任务排队/运行中，2 参数错误，3 需要认证/用户输入，4 无结果，5 接口错误，6 工具/文件错误，7 任务失败/取消/中断。

媒体任务默认后台运行；`--wait` 最长等待 `--timeout` 秒（默认 300），超时返回当前状态与 `waitTimedOut:true`，任务继续运行。每个配置同时执行一条媒体处理流水线。支持 `jobs list/status/wait/cancel/retry`，任务退出会显示 interrupted。原子写入、进程锁和任务哈希使相同参数复用同一任务；`--request-id` 显式设定幂等键，不同参数复用相同键会报错。结果已被删除时使用 retry。默认输出到 `agent/artifacts/任务ID`，可用 `--output DIR` 指定父目录。

转写会提取音频，经 Cloudflare 临时隧道交给 DashScope，按服务商规则计费。成功后保存全文、逐句 JSON、时间戳文本和 SRT。保留云端 taskId，重试恢复查询；提交结果未知时不会自动再次付费提交，需要核查后显式 `jobs retry --resubmit`。取消只终止本地进程/请求，云端可能继续。CLI 不生成 AI 总结；配套 Skill 指导当前 Agent 使用转写和截图生成内容，再通过 `summary save` 归档。

`transcript read` 分块返回句子，默认每块 80 句，上限 500。无逐句时间戳的导入转写按每块 12000 字读取，标记 timestamped:false。搜索为不区分大小写的文本子串搜索，返回原句及邻近句，默认最多 100 个命中。`summary list --query TEXT` 可检索归档全文。

配套 Skill 在 `skills/hfut-classroom`。可复制到用户的 `.codex/skills`，或构建时传 `-InstallSkill` 自动安装。新会话中可用 `$hfut-classroom`；设置 `HFUT_CLI` 可指定工具路径。
