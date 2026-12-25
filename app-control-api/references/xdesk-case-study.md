# XDesk 控制接口实现案例

XDesk 是 Android Kotlin 应用（x.com 专用无头桌面浏览器）。它的控制接口是这套能力最完整的参考实现。

## 文件地图

| 路径 | 内容 |
| --- | --- |
| `app/src/main/java/com/xdesk/browser/net/ControlServer.kt` | HTTP 服务本体（578 行）：`ServerSocket`、`acceptLoop`、`handleConn`、`route`、`ok/err/jsonResp`、`HELP`、`controlPanelHtml()` |
| `app/src/main/java/com/xdesk/browser/MainActivity.kt` | 创建 `ControlServer(engine, scripts, prefs, logs, ctx)`；`Thread { server.start(prefs.apiPort) }`；改端口时 `stop()` + `start(newPort)`；`onScanRequest` 主线程回调 |
| `app/src/main/java/com/xdesk/browser/engine/HeadlessEngine.kt` | 能力层：`evalJsSync(js, timeoutMs, interactive)`（CountDownLatch）、`screenshot(interactive) { bytes -> }`、`loadUrl`、`reload`、`goBack`、`openInteractive`、`scriptsReport` … |
| `app/src/main/assets/control.html` | 单文件网页控制台（535 行），`api(path, method, body)` 封装 fetch，`refreshStatus()` 轮询 `/status`，日志增量 `after=lastSeq` |
| `docs/control-api.md` | 端点表 + curl 示例 + 重装后恢复流程 |

## 启动与生命周期

```kotlin
// MainActivity
server = ControlServer(engine, app.scripts, app.prefs, app.logs, applicationContext)
server.onScanRequest = { startQrScanner() }          // 需要 UI 的动作转主线程
Thread({ server.start(app.prefs.apiPort) }, "xdesk-api-start").start()
```

```kotlin
// ControlServer.start(port)
for (attempt in 0 until 20) {
    try {
        val ss = ServerSocket()
        ss.reuseAddress = true
        ss.bind(InetSocketAddress("0.0.0.0", port))
        server = ss; boundPort = ss.localPort; running = true
        acceptThread = Thread({ acceptLoop(ss) }, "xdesk-http-accept").apply { isDaemon = true; start() }
        return true
    } catch (e: Exception) {
        lastErr = e
        if (e !is java.net.BindException) break
        if (attempt < 19) runCatching { Thread.sleep(150) }   // 覆盖安装/快速重建后旧 socket 未释放
    }
}
```

## 请求管线

```
ServerSocket.accept()
  → pool.execute { handleConn(socket) }        // Executors.newCachedThreadPool()
      → soTimeout = 30s
      → readLine ×N：请求行 + 头 + 按 Content-Length 读 body（上限 8MB）
      → route(method, path, parseQuery(query), body)
      → 异常兜底：500 {"ok":false,"error":"…"} + 日志 "API"
      → 写响应头：Content-Type / Content-Length / Access-Control-Allow-Origin: * /
                  Cache-Control: no-store / Connection: close
      → 输出 body 或 Resp.file 流（输出后删除文件）
```

路由是一串 `when`：

```kotlin
p == "/status" && method == "GET" -> ok(statusJson())
p == "/eval" && method == "POST" -> {
    val j = bodyJson(body) ?: return err(400, "请求体必须是 JSON，例如 {\"js\":\"document.title\"}")
    val js = j.optString("js"); if (js.isEmpty()) return err(400, "缺少 js")
    val interactive = wantInteractive(j)
    if (interactive && !engine.state.interactive) return interactiveClosedErr()
    val timeout = j.optLong("timeout", 20000).coerceIn(1000, 120000)
    val raw = engine.evalJsSync(js, timeout, interactive)
    // 结果本身是原始 JS 值，直接拼进 JSON
    ...
}
p == "/screenshot" && method == "GET" -> {
    val interactive = wantInteractiveQuery(query)
    if (interactive && !engine.state.interactive) return interactiveClosedErr()
    val latch = CountDownLatch(1); var bytes: ByteArray? = null
    engine.screenshot(interactive) { b -> bytes = b; latch.countDown() }
    latch.await(8000, TimeUnit.MILLISECONDS)
    val b = bytes ?: return err(503, "无法截图（引擎未运行或页面尚未渲染）")
    Resp(200, "image/png", b)
}
```

## 统一响应助手

```kotlin
private fun jsonResp(code: Int, obj: JSONObject) =
    Resp(code, "application/json; charset=utf-8", obj.toString().toByteArray(Charsets.UTF_8))
private fun ok(extra: JSONObject = JSONObject()) =
    jsonResp(200, JSONObject().put("ok", true).apply { extra.keys().forEach { k -> put(k, extra.get(k)) } })
private fun err(code: Int, msg: String) =
    jsonResp(code, JSONObject().put("ok", false).put("error", msg))
```

状态码：`200` OK · `400` 参数错 · `403` 不在允许范围 · `404` 未知接口/对象 · `405` 方法不对 · `409` 前置状态不满足 · `500` 异常 · `503` 暂不可用。

## 关键端点（详见 docs/control-api.md）

| 端点 | 说明 |
| --- | --- |
| `GET /` | 网页控制台（`assets/control.html`） |
| `GET /help` | 纯文本接口清单 |
| `GET /status` | running/url/title/progress/loggedIn/interactive/interactiveUrl/userAgent/profile/viewport/apiPort/scriptsEnabled… |
| `POST /start` `/stop` | 启停引擎 |
| `POST /reload` `/back` `/navigate` `/eval` | 通用操作，支持 `interactive` 目标参数（省略时自动） |
| `GET /screenshot?interactive=1` | 手机可见页 PNG（PixelCopy，与 `adb screencap` 一致）；`0` 为无头页 |
| `GET /logs?after=<seq>&limit=<n>` | 增量日志（LogBus 环形缓冲），响应带 `lastSeq` |
| `POST /interactive {"open":true/false}` | 开关前台交互页 |
| `GET/POST /settings` | 桌面指纹、视口、端口、调试源等 |
| `GET/POST /scripts`、`POST /scripts/<id>/enable|disable|run|update`、`DELETE /scripts/<id>` | 油猴脚本管理 |
| `GET /cookies`、`POST /cookies/import`、`/cookies/import-qr`、`/cookies/clear`、`/login`、`/scan` | 登录态管理 |
| `GET /blob/<id>` | 一次性取走 GM 下载缓存文件 |

## 多目标参数（`interactive`）

```kotlin
private fun wantInteractive(j: JSONObject?): Boolean {
    if (j != null && j.has("interactive")) return j.optBoolean("interactive", true)
    return engine.state.interactive   // 省略：前台交互开着 → 手机可见页，否则无头页
}
private fun interactiveClosedErr(): Resp =
    err(409, "手机前台交互窗口未打开：请先在手机上进入浏览器，或 POST /interactive {\"open\":true}")
```

## 网页控制台要点（control.html）

- 单文件、内联 CSS/JS、无外部 CDN；
- `api(path, method, body)` 统一处理 JSON/文本响应与 `ok:false` 抛错；
- `refreshStatus()` 轮询 `/status` 渲染状态胶囊（运行/登录/前台/脚本数）；
- 截图用 `<img src="/screenshot?interactive=1&t=Date.now()">` 防缓存；
- 日志轮询 `/logs?after=lastSeq`，只追加新行；
- 顶部「控制目标」切换：手机可见页 ↔ 无头页，所有操作带上对应 `interactive`。

## 访问方式

```bash
# 本机（adb forward）
adb forward tcp:8765 tcp:8765
curl -s --noproxy '*' http://127.0.0.1:8765/status
# 局域网浏览器直接打开
http://<手机IP>:8765/
```

## 扩展新端点

1. 在 `HeadlessEngine` 或业务模块加能力方法；
2. `ControlServer.route()` 加分支（校验 → 调用 → `ok/err`）；
3. 更新 `HELP`、`control.html`（需要 UI 时）、`docs/control-api.md`；
4. `curl --noproxy '*'` 验证成功与错误路径。
