---
name: app-control-api
description: 给任意项目加一套「控制接口」——本机 HTTP 控制 API + 网页控制台，让外部脚本或 AI 能查询状态、执行动作、截图、读增量日志并拿回结果。当用户说「给这个项目加控制接口 / 控制 API / 反控 / 暴露本机 HTTP 接口 / 加网页控制台 / 让 AI 能操作这个 App / 照着 XDesk 的控制接口做」时使用。
---

# app-control-api：给项目加控制接口能力

把一个项目变成「可被外部驱动、可被 AI 闭环验证」的应用：应用内起一个本机 HTTP 服务，
暴露统一的 JSON 接口 + 一个浏览器直接打开的网页控制台。

## 什么时候用

- 用户要求「给这个项目加上控制接口 / 控制 API / 让 AI 能控制它 / 加个网页控制台」；
- 用户想复用 XDesk 的 `ControlServer` 做法到 Android / 桌面 / Web / CLI / 服务项目；
- 项目已经有 UI 或长驻进程，但外部脚本只能盲操作、拿不到状态和结果。

## 先看参考（按需读，不必全读）

- XDesk 真实实现拆解：`references/xdesk-case-study.md`
- 各平台代码骨架：`references/platform-recipes.md`
- 给不支持 skill 的 AI 用的提示词：`references/prompt-template.md`
- 用户文档：`<XDesk>/docs/control-interface-guide.md`（若可访问）

## 核心契约（照这个做，除非项目有明确理由偏离）

1. **传输**：应用内本地 HTTP 服务，默认端口固定可配（如 8765），启动日志打印实际端口。
   - 默认只绑 `127.0.0.1`；需要局域网/手机浏览器访问时才绑 `0.0.0.0`，并显式开关 + 警告。
2. **响应**：成功 `{"ok":true, ...}`；失败 `{"ok":false,"error":"可读原因"}` + 语义化状态码：
   `400` 参数错 · `403` 动作不在白名单 · `404` 未知接口/对象 · `405` 方法不对 · `409` 前置状态不满足 · `500` 异常 · `503` 暂不可用。
   响应头带 `Content-Type`、`Content-Length`、`Cache-Control: no-store`；仅跨源需要时加 CORS。
3. **请求**：`POST` JSON body（解析失败 400）；`GET` query。body 有上限（如 8MB）。
4. **MVP 五件套**（缺一不可）：
   - `GET /status` —— 是否运行、当前状态/页面、版本、端口、可用能力/目标；
   - `POST /eval` 或 `/exec` —— 执行一条表达式/命令/内部方法并**同步**返回结果（按项目语义定义）；
   - `GET /screenshot`（GUI/移动端）或 `GET /state`（纯服务）—— 当前画面 PNG / 结构化快照；
   - `GET /logs?after=<seq>&limit=<n>` —— 增量日志，响应带 `lastSeq`；
   - `GET /` 网页控制台 + `GET /help` 纯文本接口清单。
5. **业务接口按需加**：`/navigate`、`/reload`、`/back`、`/open`、`/config`（GET/POST）、`/items`（CRUD）……
6. **多目标应用**（如「后台无头页 vs 前台可见页」）：用显式参数（如 `interactive`）指定目标；
   省略时自动选默认目标；响应**回显实际目标**；目标不可用返回 `409` 并给出开启方式。
7. **同步等待 + 超时上限**：每个操作有超时（8–20s），超时返回明确错误，不挂住连接；服务端 socket 设 `soTimeout`。
8. **线程安全**：UI/主线程操作必须回主线程执行并用 `CountDownLatch`/future 同步等结果；HTTP 连接用线程池，
   不要阻塞 accept 线程。
9. **健壮性**：`reuseAddress`；绑定失败短重试（如 150ms × 20 次）；守护线程；`stop()` 可关闭；
   路由异常统一兜底 500 JSON；启动日志打印访问方式。
10. **零/少依赖**：能用标准库手写就用标准库（参考 XDesk 的 `ServerSocket` 实现），不引重框架。

## 工作流程（接到任务后按顺序做）

1. **摸底**：读项目 README / 入口 / 技术栈，确定：
   - 运行时（Android App / Electron·Tauri·Qt / Web dev server / CLI·daemon / 无头浏览器）；
   - 「状态」是什么、「动作」有哪些、「结果」怎么拿（eval JS？调用内部方法？执行白名单命令？）、「画面/快照」怎么取；
   - 是否已有日志系统、配置系统、启停生命周期。
2. **定接口**：列出本项目要暴露的端点表（方法、路径、参数、返回），先写进文档再实现。
   必含五件套 + 业务动作；把「能做什么」收进白名单（参考 XDesk 只允许 x.com 域名的 `isAllowedNav`）。
3. **实现服务**：单独一个模块/文件（如 `control_server.*` / `control/server.*`），
   按 `references/platform-recipes.md` 选对应平台骨架；控制层只做「校验 → 调能力 → 包装」，
   能力留在业务层，供 UI 与控制接口共用。
4. **接生命周期**：应用启动时起服务（独立线程）；退出/重建时 `stop()`；端口可配置（设置项 / `--control-port` / 环境变量）。
5. **网页控制台**：单文件静态 HTML（`GET /` 返回），纯前端 fetch 调接口：状态胶囊、启停/操作按钮、eval 输入框、截图预览、日志增量轮询（`after=lastSeq`）。
   不要引外部 CDN；顶部显示当前接口地址和安全提示（若绑 0.0.0.0）。
6. **自描述**：`GET /help` 纯文本列全部端点与示例；`/status` 带端口、版本、能力列表。
7. **文档**：新增/更新 `docs/control-api.md`（端点表 + curl 示例 + 访问方式 + 安全边界 + 重装/重启恢复流程），
   并在 README 文档表里加一行。
8. **验证（必须真跑）**：写 `tools/smoke-control.sh`（或 `.py`）并执行，覆盖：
   - `GET /status` → `ok:true`；
   - `POST /eval`（或 `/exec`）→ 同步返回预期结果；
   - `GET /screenshot` → 合法 PNG（或 `GET /state` 有结构）；
   - `GET /logs?after=0` 有日志，`after=lastSeq` 增量；
   - 错误路径：400 缺参数、404 未知路径、409 前置状态不满足（若适用）、403 白名单拦截（若适用）；
   - 重启应用/进程后接口自动恢复。
   本机 curl 若环境有代理，加 `--noproxy '*'`；Python 用 `urllib.request.build_opener(ProxyHandler({}))`。

## 安全规则（必须遵守）

- 默认只绑 loopback；绑 `0.0.0.0` 必须由用户显式开启，并在启动日志、文档、控制台警告「公共 Wi-Fi 不要用」。
- 建议给非 loopback 监听加 token（`X-Control-Token` 头或 `?token=`），并在启动时打印/配置里设置。
- 任意执行类接口（`/eval`、`/exec`）限制在本机；`/exec` 用命令白名单；文件/路径/URL 用白名单校验。
- 日志与错误信息不回显密码、Cookie、token 明文；限制 body 大小、并发与超时。
- 不把控制接口暴露到公网。

## 常见坑

- 应用快速重启后端口仍被旧 socket 占用 → `BindException` 短重试 + `reuseAddress`。
- WebView / UI 操作在非主线程调用崩溃或静默失败 → 主线程执行 + latch 等结果。
- 控制接口响应里 `eval` 结果直接字符串拼 JSON 时要注意转义（原始 JS 值可直接拼，异常值要兜底）。
- 截图/状态接口被浏览器缓存 → `Cache-Control: no-store`。
- 只做 `/status` + `/eval` 不够：没有 `/logs` 增量与截图，AI 很难确认动作是否生效。
- 把业务逻辑写进 HTTP 路由导致 UI 与接口行为不一致 → 能力下沉到业务层，路由只做薄封装。
