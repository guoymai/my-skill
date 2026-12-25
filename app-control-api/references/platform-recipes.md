# 各平台实现骨架

所有骨架遵循同一契约：`GET /status`、`POST /eval|/exec`、`GET /screenshot|/state`、`GET /logs?after=`、`GET /`、`GET /help`；
成功 `{"ok":true,...}`、失败 `{"ok":false,"error":"..."}` + 语义化状态码；默认只绑 `127.0.0.1`。

## 1. Android App（Kotlin，标准库 ServerSocket，XDesk 同款）

```kotlin
class ControlServer(private val app: AppState, private val port: Int = 8765) {
    @Volatile private var server: ServerSocket? = null
    @Volatile var running = false; private set
    private val pool = Executors.newCachedThreadPool()

    fun start(): Boolean {
        for (attempt in 0 until 20) {
            try {
                val ss = ServerSocket().apply { reuseAddress = true; bind(InetSocketAddress("127.0.0.1", port)) }
                server = ss; running = true
                Thread({ while (running) { val s = runCatching { ss.accept() }.getOrNull() ?: break
                    pool.execute { runCatching { handle(s) } } } }, "control-http").apply { isDaemon = true; start() }
                return true
            } catch (e: java.net.BindException) { if (attempt < 19) Thread.sleep(150) }
        }
        return false
    }
    fun stop() { running = false; runCatching { server?.close() } }

    private fun handle(s: Socket) = s.use {
        it.soTimeout = 30000
        val input = BufferedInputStream(it.getInputStream()); val out = BufferedOutputStream(it.getOutputStream())
        val reqLine = readLine(input) ?: return
        val (method, target) = reqLine.split(" ").let { it[0].uppercase() to it[1] }
        val headers = HashMap<String, String>()
        while (true) { val l = readLine(input) ?: break; if (l.isEmpty()) break
            val i = l.indexOf(':'); if (i > 0) headers[l.substring(0, i).trim().lowercase()] = l.substring(i + 1).trim() }
        val len = headers["content-length"]?.toIntOrNull() ?: 0
        val body = if (len > 0) String(input.readNBytes(minOf(len, 8 * 1024 * 1024)), Charsets.UTF_8) else ""
        val path = target.substringBefore('?'); val query = target.substringAfter('?', "")
        val (code, ct, bytes) = try { route(method, path, query, body) }
            catch (t: Throwable) { 500 to "application/json" to """{"ok":false,"error":"${t.message ?: "internal"}"}""".toByteArray() }
        out.write(("HTTP/1.1 $code OK\r\nContent-Type: $ct\r\nContent-Length: ${bytes.size}\r\n" +
            "Cache-Control: no-store\r\nConnection: close\r\n\r\n").toByteArray()); out.write(bytes); out.flush()
    }

    private fun route(method: String, path: String, query: String, body: String): Triple<Int, String, ByteArray> {
        val p = path.trimEnd('/').ifEmpty { "/" }
        return when {
            p == "/" && method == "GET" -> 200 to "text/html; charset=utf-8" to panelHtml().toByteArray()
            p == "/help" && method == "GET" -> 200 to "text/plain; charset=utf-8" to HELP.toByteArray()
            p == "/status" && method == "GET" -> json(200, JSONObject().put("ok", true).put("running", app.running).put("url", app.url))
            p == "/eval" && method == "POST" -> {
                val js = runCatching { JSONObject(body).optString("js") }.getOrDefault("")
                if (js.isEmpty()) return json(400, JSONObject().put("ok", false).put("error", "缺少 js"))
                // UI/WebView 操作必须回主线程并同步等待
                val latch = CountDownLatch(1); var raw: String? = null
                mainHandler.post { app.evalJs(js) { r -> raw = r; latch.countDown() } }
                if (!latch.await(15, TimeUnit.SECONDS)) return json(504, JSONObject().put("ok", false).put("error", "执行超时"))
                Triple(200, "application/json; charset=utf-8", "{\"ok\":true,\"result\":${raw ?: "null"}}".toByteArray())
            }
            p == "/logs" && method == "GET" -> { /* after/limit → JSONArray */ }
            p == "/screenshot" && method == "GET" -> { /* PixelCopy / draw(Canvas) → 200 image/png */ }
            else -> json(404, JSONObject().put("ok", false).put("error", "未知接口: $method $p"))
        }
    }
    private fun json(code: Int, o: JSONObject) = Triple(code, "application/json; charset=utf-8", o.toString().toByteArray())
    private fun readLine(input: InputStream): String? { /* 逐字节读到 \n，去 \r，上限 16KB */ }
}
```

访问：`adb forward tcp:8765 tcp:8765`；需要局域网网页控制台时把 bind 地址改为 `0.0.0.0` 并加警告/开关。
AndroidManifest 不需要额外权限（本地 socket）；若用局域网监听加 `INTERNET`（WebView 应用已有）。

## 2. Node.js / Electron / Tauri（Node 侧）

```js
import http from 'node:http';
import { EventEmitter } from 'node:events';

export function startControl({ port = 8765, host = '127.0.0.1', app, log = () => {} }) {
  const server = http.createServer(async (req, res) => {
    const url = new URL(req.url, 'http://x');
    let body = '';
    for await (const chunk of req) body += chunk;
    const send = (code, obj) => {
      res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' });
      res.end(JSON.stringify(obj));
    };
    try {
      if (req.method === 'GET' && url.pathname === '/status') return send(200, { ok: true, ...app.status() });
      if (req.method === 'POST' && url.pathname === '/eval') {
        const { js } = JSON.parse(body || '{}');
        if (!js) return send(400, { ok: false, error: '缺少 js' });
        const result = await app.evalJs(js);           // Electron: win.webContents.executeJavaScript(js)
        return send(200, { ok: true, result });
      }
      if (req.method === 'GET' && url.pathname === '/screenshot') {
        const png = await app.screenshot();             // Electron: (await win.webContents.capturePage()).toPNG()
        res.writeHead(200, { 'Content-Type': 'image/png', 'Cache-Control': 'no-store' }); return res.end(png);
      }
      if (req.method === 'GET' && url.pathname === '/logs') {
        const after = Number(url.searchParams.get('after') || 0);
        const list = app.logsSince(after, Number(url.searchParams.get('limit') || 200));
        return send(200, { ok: true, logs: list, lastSeq: list.at(-1)?.seq ?? after });
      }
      send(404, { ok: false, error: `未知接口: ${req.method} ${url.pathname}` });
    } catch (e) { send(500, { ok: false, error: String(e?.message || e) }); }
  });
  server.on('error', (e) => { if (e.code === 'EADDRINUSE') setTimeout(() => server.listen(port, host), 150); else log(e); });
  server.listen(port, host, () => log(`控制接口: http://${host}:${port}`));
  return { close: () => server.close() };
}
```

日志：维护 `{ seq, time, level, msg }` 环形数组；`app.logsSince(after, limit)` 返回 `seq > after` 的条目。
控制台：`GET /` 返回单文件 `control.html`（`fs.readFileSync`），页面用 `fetch('/status')` 等。

## 3. Python（标准库 http.server 或 FastAPI）

标准库版（零依赖，适合 CLI / daemon / 桌面小工具）：

```python
import json, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

class Control:
    def __init__(self, app): self.app = app; self.logs = []; self._seq = 0; self._lock = threading.Lock()
    def log(self, level, msg):
        with self._lock:
            self._seq += 1; self.logs.append({"seq": self._seq, "time": time.time(), "level": level, "msg": msg})
            self.logs = self.logs[-2000:]

def make_handler(ctl):
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a): pass
        def send_json(self, code, obj):
            b = json.dumps(obj, ensure_ascii=False).encode()
            self.send_response(code); self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(b))); self.send_header("Cache-Control", "no-store")
            self.end_headers(); self.wfile.write(b)
        def do_GET(self):
            p = self.path.split("?")[0].rstrip("/") or "/"
            if p == "/status": return self.send_json(200, {"ok": True, **ctl.app.status()})
            if p == "/logs":
                q = dict(x.split("=", 1) for x in self.path.split("?", 1)[-1].split("&") if "=" in x)
                after = int(q.get("after", 0)); rows = [l for l in ctl.logs if l["seq"] > after][:200]
                return self.send_json(200, {"ok": True, "logs": rows, "lastSeq": rows[-1]["seq"] if rows else after})
            if p == "/screenshot":  # 可选
                b = ctl.app.screenshot()
                self.send_response(200); self.send_header("Content-Type", "image/png"); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b); return
            return self.send_json(404, {"ok": False, "error": f"未知接口: GET {p}"})
        def do_POST(self):
            p = self.path.split("?")[0].rstrip("/") or "/"
            n = int(self.headers.get("Content-Length") or 0); raw = self.rfile.read(min(n, 8 << 20)).decode("utf-8", "replace")
            try: j = json.loads(raw or "{}")
            except Exception: return self.send_json(400, {"ok": False, "error": "请求体必须是 JSON"})
            if p == "/eval":
                js = (j.get("js") or "").strip()
                if not js: return self.send_json(400, {"ok": False, "error": "缺少 js"})
                return self.send_json(200, {"ok": True, "result": ctl.app.eval_js(js)})
            if p == "/exec":
                cmd = (j.get("cmd") or "").strip()
                if cmd not in ctl.app.allowed_commands: return self.send_json(403, {"ok": False, "error": "命令不在白名单"})
                return self.send_json(200, {"ok": True, **ctl.app.exec_cmd(cmd, j.get("args") or [])})
            return self.send_json(404, {"ok": False, "error": f"未知接口: POST {p}"})
    return H

def start_control(ctl, port=8765, host="127.0.0.1"):
    srv = ThreadingHTTPServer((host, port), make_handler(ctl))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv
```

FastAPI 版同理：`@app.get("/status")` / `@app.post("/eval")`，加 `CORSMiddleware` 仅当需要跨源；注意 uvicorn 默认日志与异常格式统一成 `{"ok":false,"error":...}`（自定义 exception handler）。

## 4. Web 应用 / SPA（仅开发期）

只在 dev server 挂控制路由，不进生产构建：

```js
// vite.config.js —— 开发服务器中间件示例
export default defineConfig({
  plugins: [{
    name: 'control-api',
    configureServer(server) {
      server.middlewares.use('/__control', async (req, res) => {
        const send = (code, obj) => { res.statusCode = code; res.setHeader('Content-Type', 'application/json'); res.end(JSON.stringify(obj)); };
        if (req.url === '/status') return send(200, { ok: true, url: server.config.root });
        if (req.url === '/reload') { server.ws.send({ type: 'full-reload' }); return send(200, { ok: true }); }
        send(404, { ok: false, error: '未知接口' });
      });
    },
  }],
});
```

页面内动作：`window.__appControl = { state: () => store.getState(), act: (name, arg) => actions[name]?.(arg) }`，
AI 可通过 Playwright `page.evaluate('__appControl.state()')` 调用；再把 Playwright 包成上面的 HTTP 契约就是统一形态。

## 5. CLI / daemon / 服务端

- 入口加 `--control-port <port>`（或配置 `control.port`），仅当指定时才起 HTTP 服务；默认 `127.0.0.1`。
- 端点：`GET /status`（pid、版本、运行时长、当前任务、队列长度）、`POST /exec`（**命令白名单**，不要任意 shell）、
  `GET /logs?after=`、`GET /config`、`POST /config`（校验后热更新）、`POST /reload`。
- 若不想开 TCP：UNIX domain socket（`/tmp/<app>.sock`）+ 同一套 JSON 协议，本机 curl 用 `--unix-socket`。
- 启动日志打印：`控制接口: http://127.0.0.1:<port>（--control-port 指定，0 为关闭）`。

## 6. 无头浏览器封装（Playwright / Puppeteer）

把已有 API 包成统一契约，供 AI 通过 HTTP 驱动：

```js
// POST /eval {js}          → page.evaluate(js)
// GET  /screenshot         → page.screenshot({type:'png'})
// POST /navigate {url}     → page.goto(url)（带域名白名单）
// GET  /status             → { url: page.url(), title: await page.title(), running }
// GET  /logs?after=        → 控制台/页面日志环形缓冲
```

## 网页控制台最小模板

```html
<!doctype html><meta charset="utf-8"><title>控制台</title>
<style>body{font:14px system-ui;background:#0b0f14;color:#e8eef6;padding:16px}textarea{width:100%;height:90px}
button{padding:6px 12px;margin:4px 4px 4px 0}pre{background:#131a22;padding:10px;border-radius:8px;white-space:pre-wrap}</style>
<h2>状态</h2><pre id="status">…</pre>
<h2>执行 JS</h2><textarea id="js">document.title</textarea><button onclick="run()">执行</button><pre id="out"></pre>
<h2>截图</h2><button onclick="shot()">刷新</button><br><img id="img" style="max-width:100%">
<h2>日志</h2><pre id="log"></pre>
<script>
const $ = (s) => document.querySelector(s);
let lastSeq = 0;
async function api(p, method = 'GET', body) {
  const r = await fetch(p, { method, headers: body ? { 'Content-Type': 'application/json' } : {}, body: body ? JSON.stringify(body) : undefined });
  const j = await r.json(); if (!r.ok || j.ok === false) throw new Error(j.error || ('HTTP ' + r.status)); return j;
}
async function refresh() { try { $('#status').textContent = JSON.stringify(await api('/status'), null, 2); } catch (e) { $('#status').textContent = e.message; } }
async function run() { try { $('#out').textContent = JSON.stringify(await api('/eval', 'POST', { js: $('#js').value }), null, 2); } catch (e) { $('#out').textContent = e.message; } }
function shot() { $('#img').src = '/screenshot?t=' + Date.now(); }
async function logs() { try { const j = await api('/logs?after=' + lastSeq + '&limit=200'); lastSeq = j.lastSeq || lastSeq;
  $('#log').textContent += j.logs.map(l => `[${l.seq}] ${l.level} ${l.msg}`).join('\n') + (j.logs.length ? '\n' : ''); } catch (e) {} }
setInterval(() => { refresh(); logs(); }, 1500); refresh(); logs();
</script>
```
