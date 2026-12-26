# cshare 使用参考

## 命令总览

```
cshare master [--listen :7979] [--token T] [--name N] [--slots N] [--worker=true|false]
              [--data DIR] [--work DIR] [--discover=true|false] [--discover-token=true|false]
              [--discover-port 7978]
cshare agent  [--master URL] [--token T] [--name N] [--slots N] [--work DIR] [--quiet]
cshare run    [options] -- <command>
cshare status [--watch] [--json]
cshare nodes
cshare jobs   [-n 20]
cshare cancel <job-id>
cshare version
```

- `master` 默认监听 `:7979`，自带 worker（`--worker=true`，槽位=CPU 核数，默认全开），并在 UDP `7978` 应答自动发现。
- 每台机器都可以跑 `cshare master`：UDP `7978` 互相发现并自动选出一个 leader，其余变 follower，
  把集群 API 请求代理到 leader 并把自己的算力（含本机勾选的槽位上限）上报 leader；leader 掉线后自动重选（原 leader 的内存任务会丢，节点重新注册）。
- 任意机器都能直接执行 `cshare run` / `status` / `jobs` / `nodes` / `cancel`，无需指定 `--master`：自动发现或经本机 master 代理到 leader，兜底 `http://127.0.0.1:7979`。
- `cshare agent` 可选：不带 `--master`/`$CSHARE_MASTER` 时每 2s 通过 UDP 发现 leader 并采用发现应答里的 token。
  master 不设 token 即无口令开放模式。
- 环境变量：`CSHARE_MASTER`、`CSHARE_TOKEN`、`CSHARE_DISCOVER_PORT`。

## `cshare run` 选项

| 参数 | 含义 |
|---|---|
| `--master URL` | master 地址（默认 `$CSHARE_MASTER`，否则自动发现） |
| `--token TOKEN` | 集群口令（默认 `$CSHARE_TOKEN`） |
| `--pool P` | `any`（默认）\| `arm64` \| `amd64` \| 精确 `<os>-<arch>`（如 `darwin-arm64`） |
| `--sync DIR` | 打包 DIR 上传为代码 bundle；任务在全新副本里执行 |
| `--dir SUB` | 在 bundle 的子目录里执行任务 |
| `--items FILE` | 每行一个 item；命令中的 `{item}` / `{}` 会被替换并自动 shell 转义 |
| `--artifact GLOB` | 任务结束后按相对工作目录的 GLOB 收集文件（可重复） |
| `--collect DIR` | 下载所有任务产物并合并到本地 DIR（保留相对路径） |
| `--env K=V` | 追加环境变量（可重复） |
| `--env node@22` | 便携环境包：`node`（`@20`/`@22`/`@24`，默认 22.12.0，含 npm）、`python@3.12`（`3.11`–`3.14`，默认 3.12.16）、`zig`。可重复，可与 `K=V` 混用。对应任务协议 `pkgs` |
| `--timeout SEC` | 单任务超时（默认 600） |
| `--name NAME` | 批次显示名 |
| `--label LABEL` | 任务显示名 |
| `--wait=false` | 提交后立即返回，不等待 |
| `--quiet` | 不打印逐任务日志 |

退出码：全部成功 `0`；有失败/超时 `1`（并打印失败任务 stderr 最后 12 行）。
默认等待结束会打印汇总与墙钟耗时。

## 任务生命周期与限制

- 状态：`pending` → `running` → `done` / `failed` / `timeout` / `canceled` / `lost`。
- 调度 FIFO，按匹配池的在线节点空闲槽位派发；每个 agent 槽位一次只跑一个任务。
- 不加 `--sync` 时在空工作目录执行，只适合不依赖项目文件的命令。
- `--sync` bundle 上限 500 MB；排除：`.git .hg .svn .idea .vscode .cshare node_modules .venv venv __pycache__ .DS_Store`。
  bundle 在 master 上按内容哈希缓存。
- 每个任务独立工作目录 `runs/<taskID>`（从 bundle 拷贝），并发任务互不干扰；产物（`--artifact`）不收集即随任务结束丢弃。
- 超时会杀进程树；节点静默 60s 后运行中任务重排一次，再次失联标 `lost`。
- 本机 worker 的启用槽位由看板「本机算力」勾选控制（`POST /api/local/resources`，仅本机请求可改；持久化在 `<data>/local_resources.json`）；`--worker=false` 关闭内嵌 worker。
- 任务/批次带 `submitted_by`（谁提交的：`user@host`，旧客户端回退为请求来源 IP），看板「发起」列、任务详情与日志都会显示。
- Windows 任务由 `cmd.exe /C` 执行，命令内嵌双引号容易被打断，跨平台任务尽量使用脚本文件或单引号。

## 环境管理 / 便携环境包

节点在注册和每次心跳里上报探测到的工具链（C/C++、Go、Node.js、Python、Rust、Git 及版本），看板「环境管理」按节点展示。

- 一键安装 C 工具链：`POST /api/nodes/{id}/env/install`，body `{"toolchain":"c"}`（follower 会自动代理到 leader）。
  请求经心跳下发给节点；节点若无系统编译器则下载 zig（npmmirror `@ryoppippi/zig-<platform>` tgz，失败回退 ziglang.org），
  解压到 `<workdir>/tools/zig`，并在 `<workdir>/tools/bin` 生成 `zig`/`cc`/`gcc`/`clang` 包装；
  所有任务 PATH 前置 `tools/bin`（unix 还会追加 Homebrew、`~/.local/bin`、`~/.cargo/bin`、`~/go/bin`）。
  进度/错误见 `/api/state` 的 `nodes[].toolchains` 与 `env_pending`。
- 便携环境包（任务 `pkgs`）：agent 按自身 os/arch 解析 spec，首次从 npmmirror 下载（官方源回退）并解压到
  `<workdir>/envs/<key>/`（标记文件 `cshare-env.json`），后续任务直接复用；并发任务共享一次下载（single-flight）；
  环境下载时间不计入任务超时；失败可重试。
  PATH 顺序：便携环境 bin（按 `--env` 顺序）→ `tools/bin` → 系统 PATH。
  Windows 布局为 `<env>` 与 `<env>/Scripts`。
  节点上报 `envs` 到注册/心跳 → `/api/state` 的 `nodes[].envs`（key/id/version/installed/installing/progress/error）。
- 示例：`cshare run --sync . --pool any --env node@22 -- 'node build.js {item}'`；
  `--env python@3.12 -- 'python -m pytest'`。

## Web 看板与 HTTP API

- 看板：`http://127.0.0.1:7979/`（局域网 `http://<ip>:7979/`）；follower 的看板代理到 leader。
  包含概览卡、节点卡片（槽位、CPU%、内存、负载、心跳）、环境管理、批次进度卡（含耗时）、任务表（固定高度内滚、发起列）、
  批次/任务详情抽屉、实时日志面板、本机算力勾选。
- `GET /api/health` → `{"ok":true,"version":"..."}`
- `GET /api/state` → 全量状态 JSON（`nodes`、`jobs`、`tasks`、`stats`、`local`、`cluster`、`now`）
- `GET /api/logs?after=<seq>` → `{entries, seq, gen, capacity}`；leader 内存环形缓冲保留最近 2000 条
  （任务发出/结束/失败与节点完成/失败行均带节点名）。
- `DELETE /api/logs` → 清空看板日志记录（`gen` 递增，`seq` 保持单调；不影响磁盘 `app.log`/`master.log`）。
- `POST /api/jobs` body：`{"name": "...", "submitted_by": "user@host", "tasks": [{...TaskSpec}]}`；`cshare run` 自动填充 `submitted_by`。
- `POST /api/nodes/{id}/slots` body `{"limit": N}`：设置节点可用槽位上限。
- `POST /api/local/resources` body `{"units":[true,false,...]}`：勾选本机各槽位（仅本机可调用）。
- `POST /api/nodes/{id}/env/install` body `{"toolchain":"c"}`：下发工具链安装请求。
- master 状态在内存；磁盘缓存位于 `~/.cshare/master`（`bundles/`、`artifacts/`、`local_resources.json`）。
- 日志位置：macOS/Linux `~/.cshare/app.log`、`<data>/master.log` / `agent.log`；Windows `~/.cshare/logs/master.log`。

## 集群部署速查

- 每台机器运行同样的程序：`cshare master --name <名字>`（或打开菜单栏/管理面板 app），无需区分 master/worker；
  需要口令时各机器都加 `--token <secret>`，不加即无口令开放模式。
- 端口：TCP `7979`（HTTP/看板/调度）、UDP `7978`（自动发现）；防火墙只放行 TCP 7979 与 UDP 7978 即可。
- 纯工作节点：`cshare agent`（自动发现 leader，或 `--master URL --token T`）。
- 节点默认属于 `<os>-<arch>` 池。跨架构共享同一目标产物的办法：各节点用同一交叉目标工具链（如 `zig cc -target ...`），
  让不同池节点产出同一种目标文件，再本地合并链接。
- 限制：leader 内存态任务队列/历史在 leader 掉线后丢失；UDP 被隔离的网段会各自选 leader；
  编译产物只保证同 OS 同架构可移植。
