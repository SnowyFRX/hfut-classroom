# 合肥工业大学直播平台研究

研究日期：2026-10-13（Asia/Taipei）
入口：http://172.31.241.28:8443/live

本报告依据实际页面、部署中的前端 JavaScript，以及使用本机已保存账号进行的接口读取。统计描述本次请求中该账号可见的数据，不代表全校课程总量。未进行签到、预约、聊天、上传或管理操作。

## 1. 页面是什么

这是“合肥工业大学开放式教学平台”的直播中心。页面采用 Vue 单页应用，HTML 中只有 `#app` 挂载点，内容由 JavaScript 和接口返回的数据生成。页面标题、导航及权限配置在运行时加载。

未登录浏览器访问 `/live`，实际跳转至 `/login?redirect=%2Flive`。直接 HTTP 请求 `/live` 则返回状态 200 的前端 HTML；拿到 HTML 不代表已经获得业务权限。

部署中的主要脚本：

- `/js/index-Cv7dd8Mv.js`：主入口、路由、状态管理、公共接口封装。
- `/js/mooc-live-list-BNXW7czY.js`：直播列表。
- `/js/mooc-live-detail-JDYBK59H.js`：直播详情及课堂互动。
- `/js/login-auto-gP_Cu8Vz.js`：SSO 落地和业务登录。
- `/static/config/global.js`：功能开关、SSO 和站点配置。

这些文件名带构建哈希，更新部署后可能变化。

## 2. 当前账号有哪些入口

授权导航接口 `/api/l/base/user/module/list` 本次返回的主要入口包括：

| 功能 | 路径 |
|---|---|
| 首页 | `/portal` |
| 直播中心 | `/live` |
| 教务课 | `/resource` |
| 个人中心 | `/user` |
| 我学的课 | `/user/my-course` |
| 我的资源 | `/user/resource` |
| 我的课表 | `/user/timetable` |
| 关注与收藏 | `/user/collect` |
| 我预约的直播 | `/user/reservation-live` |
| 个人信息 | `/user/personal-information` |
| 工具下载 | `/user/software-download` |
| 我的作业 | `/user/task` |

主入口脚本还包含课程、活动、校园 TV、巡课、督导、统计、AI 分析和后台管理等模块的路由。模块存在于前端包，不等于当前账号具有对应权限；本次没有请求后台管理数据。

## 3. `/live` 列表提供什么

从直播列表组件和状态管理代码确认：

- 组织／学院导航及筛选。
- 状态筛选：全部、正在直播、未开始、已结束、准备中。
- 按名称进行关键词检索。
- 资源卡片模式与列表模式切换。
- 观看人数显示开关。
- 分页，页面可选择每页 12、30、60、120 条；初始每页 30 条。
- 直播预告、预约／取消预约、链接分享和海报。
- 进入直播间；已结束记录有 `resourceId` 时进入回放。

默认状态是“正在直播”，因此网页默认展示的数量与项目当前不指定状态的列表请求不同。

前端对未开始的直播检查开始时间，通常允许在开始前 30 分钟内进入；还检查观看人数上限及访客是否需要登录。这些是前端行为，后端仍可能进行额外校验。

## 4. 本次实际获取的记录

列表请求：

```http
POST /api/c/live/list
Content-Type: application/json
Token: <业务Token>
```

```json
{
  "pageNo": 1,
  "pageSize": 200,
  "name": "",
  "organizationId": "",
  "error": false
}
```

本次返回 `success: true`，`data.count: 113`，`data.list` 长度也是 113。

| 状态 | 数量 |
|---|---:|
| 进行中（2） | 2 |
| 未开始（1） | 5 |
| 已结束（3） | 106 |

进行中的两条记录：

| 课程 | 教室 | 接口返回时间 |
|---|---|---|
| 程序设计基础 | 翠一教101 | 2026-10-13 15:49:00 至 17:33:00 |
| 马克思主义基本原理 | 翠七教106 | 2026-10-13 15:49:00 至 17:33:00 |

时间是接口原始字符串，响应没有标注时区。

未开始记录包括跨文化交际英语、信号与系统、复变函数与积分变换、程序设计基础和模拟电子线路。

列表常用字段：

| 字段 | 含义 |
|---|---|
| `id` | 直播记录 ID，用于详情接口 |
| `name` | 记录名称，可能包含课程、教师、教室和课次 |
| `status` / `statusName` | 状态编号／显示名称 |
| `startTime` / `endTime` | 计划或记录时间 |
| `classroomId` / `classroomName` | 教室 |
| `organizationId` / `organizationName` | 组织／学院 |
| `courseId` / `scheduleId` | 关联课程／排课 |
| `moocWebPath` | 直播详情页面地址 |
| `resourceId` | 关联回放资源；没有该值不保证可回放 |
| `onLineCount` | 在线人数字段 |
| `itemList` | 通道数据；抽查详情接口确认具体地址字段 |
| `signed` | 抽查详情中的签到状态字段 |

另有可见性、公开性、可用性、收藏、分享和访问统计等字段。部分历史记录包含异常时间，例如抽查的一条“大学物理”记录开始时间为 1970 年；开发时需要对时间进行校验，不能一概按正常排课解释。

## 5. 直播详情与视频地址

```http
POST /api/c/live/detail
```

```json
{"id": "<直播ID>", "code": null}
```

本次抽查了进行中、未开始和已结束三种状态的详情，均返回 `success: true`。

进行中的“程序设计基础”返回两路高清通道：PPT 和老师。未开始的“跨文化交际英语”返回 PPT、学生、老师三路通道。已结束的“大学物理”返回 PGM、学生、电脑、老师四路标清通道，但该抽查结果没有回放资源。

通道字段：

| 字段 | 本次观察 |
|---|---|
| `name` | PPT、老师、学生、电脑、PGM 等 |
| `stream` | `HD` 或 `SD`，网页分为高清／标清 |
| `url` | RTMP 地址 |
| `httpUrl` | 抽查中同样是 RTMP 地址，不能仅凭名字认为它是 HTTP |
| `playUrl` | HTTP HLS 地址，以 `.m3u8` 结尾 |
| `liveId` | 对应直播记录 ID |
| `isInternal` / `isVisible` / `isVisiable` | 访问范围及可见性相关字段，精确语义需结合更多业务证据 |

地址结构示例（省略实际通道标识）：

```text
url:     rtmp://172.31.241.177/live/<通道标识>
httpUrl: rtmp://172.31.241.177/live/<通道标识>
playUrl: http://172.31.241.177:81/live/<通道标识>.m3u8
```

网页详情组件直接使用 `playUrl`，按 `stream` 分组。项目 `rtmp_gui.py` 优先使用 `url`，因此当前网页主要走 HLS，而外部 MPV 播放主要走 RTMP。

对进行中课程的 PPT `playUrl` 做了播放清单读取：HTTP 200，类型 `application/vnd.apple.mpegurl`，内容以 `#EXTM3U` 开头，包含 6 个分片条目。这证明该地址在读取时提供有效 HLS 清单；本次没有对完整音视频解码进行测试。

未开始和已结束记录仍可返回流地址。地址存在并不证明此刻有信号，也不证明有回放。回放需要另查 `resourceId` 以及详情中的 `resource.fileList`。

## 6. 直播间还有哪些功能

详情组件包含以下功能和对应的交互逻辑：

- 多通道画面、高清／标清及全屏。
- 公告、在线人数、分享链接和手机扫码。
- 弹幕、在线聊天、点赞、收藏。
- 签到入口和签到状态。
- 课堂问答、选项作答及统计。
- 资料分享、资源预览、语音识别相关界面。
- 访客／观看记录；部分角色可见导出入口。
- 直播设置，例如禁言、弹幕控制及开启签到，受角色和配置控制。

聊天、问题和课堂状态变化使用 WebSocket。前端还包含直播访问码校验弹窗；该访问码与 CAS 登录图片验证码属于不同业务。

以上属于前端实现层面的功能发现，不表示它们对当前账号全部启用。本次没有提交课堂互动，也没有修改直播配置。

## 7. 与本项目相关的主要接口

| 接口 | 方法 | 用途 | 本次是否调用 |
|---|---|---|---|
| `/api/login` | POST | 将 SSO Token 转为业务登录状态，返回用户信息和 Token | 是 |
| `/api/login/info` | POST | 查询业务登录状态 | 否，前端源码确认 |
| `/api/l/base/user/module/list` | POST | 当前账号的授权导航模块 | 是 |
| `/api/c/live/list` | POST | 直播检索、筛选、分页和预告 | 是 |
| `/api/c/live/detail` | POST | 直播详情、通道地址及回放资源 | 是 |
| `/api/kv/org/list` | POST | 组织／学院导航数据 | 否，前端源码确认 |
| `/api/c/cms/chat/list` | POST | 聊天历史 | 否，前端源码确认 |
| `/api/l/live/sign/user/add` | POST | 提交直播签到 | 否 |
| `/api/l/live/collect/add` | POST | 收藏／预约相关操作 | 否 |
| `/api/l/live/collect/cancel` | POST | 取消收藏／预约相关操作 | 否 |

接口前缀不是权限保证；应依据具体接口用途及返回值使用。

## 8. 实际登录链路及项目差异

本次实际观察的链路：

```text
CAS 登录
→ /somooc/api/hgd/sso/login（8080）
→ /login-auto?token=...（8443）
→ 写入 Token 与 JSESSIONID
→ POST /api/login
→ 使用返回的业务 Token
→ 获取授权导航、课程列表及详情
```

SSO 落地页是 `/login-auto`。其前端脚本设置 Token 和 JSESSIONID，然后调用业务登录，再加载账号及基础数据并跳转。

本次 `/api/login` 返回 `success: true`，数据包含 `userInfo` 和 `token`。当前项目登录逻辑只 GET `/live`，没有完整复现该页面的业务登录步骤；完善登录时应以真实链路为依据。

项目后续值得完善的事项：

1. 补全 CAS 的 AES 密码处理及业务 `/api/login` 步骤。
2. 为列表提供状态、学院、关键词筛选，并按照 `count` 实现分页。
3. 分别处理 RTMP `url` 与 HLS `playUrl`，不要假设 `httpUrl` 一定使用 HTTP。
4. 区分“存在地址”“正在推流”“有回放资源”三种情况。
5. 将课程详情网络请求移出 UI 主线程。

## 9. 研究边界

本次确认了账号可见列表、授权导航、三个详情样本及一个 HLS 清单。没有逐条检查 113 条记录，没有确认全部历史记录的可回放性，也没有验证所有互动功能。统计和流状态可能随课程安排及设备状态变化。

配套的 `LIVE_PLATFORM_SNAPSHOT.json` 保存本次摘取的接口结构与样本，未保存账号密码、CAS ticket 或业务 Token。
