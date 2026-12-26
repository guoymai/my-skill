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
cshare retry  <job-id> [--retry N] [--name NAME] [--wait=false] [--quiet]
cshare upgrade [--check] [--from-dir DIR] [--publish-only] [--node NAME|ID]... [--pool P]
               [--force] [--wait=true|false] [--timeout DUR] [--master URL] [--token T]
cshare version
```

- `master` 默认监听 `:7979`，自带 worker（`--worker=true`，槽位=CPU 核数，默认全开），并在 UDP `7978` 应答自动发现。
- 每台机器都可以跑 `cshare master`：UDP `7978` 互相发现并自动选出一个 leader，其余变 follower，
  把集群 API 请求代理到 leader 并把自己的算力（含本机勾选的槽位上限）上报 leader；leader 掉线后自动重选（原 leader 的内存任务会丢，节点重新注册）。
- 任意机器都能直接执行 `cshare run` / `status` / `jobs` / `nodes` / `cancel` / `retry`，无需指定 `--master`：自动发现或经本机 master 代理到 leader，兜底 `http://127.0.0.1:7979`。
- `cshare agent` 可选：不带 `--master`/`$CSHARE_MASTER` 时每 2s 通过 UDP 发现 leader 并采用发现应答里的 token。
  master 不设 token 即无口令开放模式。
- 环境变量：`CSHARE_MASTER`、`CSHARE_TOKEN`、`CSHARE_DISCOVER_PORT`。

## `cshare run` 选项

| 参数 | 含义 |
|---|---|
| `--master URL` | master 地址（默认 `$CSHARE_MASTER`，否则自动发现） |
| `--token TOKEN` | 集群口令（默认 `$CSHARE_TOKEN`） |
| `--pool P` | `any`（默认）\| `arm64` \| `amd64` \| 精确 `<os>-<arch>`（如 `darwin-arm64`） |
| `--sync DIR` | 打包 DIR 上传为代码 bundle（gzip 后 **≤ 512 MB**）；任务在全新副本里执行 |
| `--exclude PAT` | 打包 `--sync` 时额外排除（可重复）。不带 `/` 匹配任意层级名称（`.repos`、`*.log`）；带 `/` 匹配相对路径（`apps/*/dist`）；`**` 匹配多级目录（`docs/build/**`）。也可在 DIR 根放 `.cshareignore`（每行一个模式，`#` 注释，文件自身不上传） |
| `--dir SUB` | 在 bundle 的子目录里执行任务 |
| `--items FILE` | 每行一个 item；命令中的 `{item}` / `{}` 会被替换并自动 shell 转义（不要再手动加引号） |
| `--artifact GLOB` | 任务结束后按相对工作目录的 GLOB 收集文件（可重复，支持 `* ? []`；目录会递归）。**任务目录结束即删，产物务必用它声明；超时任务不打包产物** |
| `--collect DIR` | 下载所有任务产物并合并到本地 DIR（保留相对路径） |
| `--env K=V` | 追加环境变量（可重复） |
| `--env node@22` | 便携环境包：`node`（`@20`/`@22`/`@24`/`@26`，默认 22.12.0，含 npm）、`python@3.12`（`3.11`–`3.14`，默认 3.12.16）、`zig`。可重复，可与 `K=V` 混用。对应任务协议 `pkgs` |
| `--timeout SEC` | 单任务超时（默认 600） |
| `--retry N` | 任务失败（非 0 退出或超时）时自动重试次数（0–20）；每次重试重新排队并优先分配到其他节点 |
| `--name NAME` | 批次显示名 |
| `--label LABEL` | 任务显示名 |
| `--wait=false` | 提交后立即返回，不等待 |
| `--quiet` | 不打印逐任务日志 |

退出码：全部成功 `0`；有失败/超时 `1`（并打印失败任务 stderr 最后 12 行）。
默认等待结束会打印汇总与墙钟耗时；`--collect` 时还会打印回收的文件数与大小。

## 任务生命周期与限制

- 状态：`pending` → `running` → `done` / `failed` / `timeout` / `canceled` / `lost`。
  带 `--retry` 时失败/超时的任务会先回到 `pending`（看板显示「重试中」），重试次数用尽后才进入 `failed` / `timeout`。
- 调度 FIFO，按匹配池的在线节点空闲槽位派发；每个 agent 槽位一次只跑一个任务。
  Pull 是节点主动拉取；v0.8.6 起 `Pull` 按 `运行数/槽位` 做负载均衡（`shouldDeferLocked`）：若另一个在线（心跳 ≤10s）、池匹配、有空槽、未在升级且本次任务未被 `failedOnNode` 跳过的节点利用率更低（或相等且 `Name+ID` 更小），本节点先跳过该任务并等待广播唤醒，避免一台机器抢走整批任务。
  **单任务仍是单节点原子执行**——跨机并行靠 `--items` 切片或多批次并发；`--pool` 写成精确 `os-arch` 时其它池节点不会参与。
- **任务工作目录 `runs/<taskID>` 在任务结束（成功/失败/超时/取消）后立即删除**；要拿回产物，必须在提交时写 `--artifact`，并在本地加 `--collect`。
  节点上的 `~/.cshare/agent/runs/` 事后查不到已完成任务的产物；看板/接口里能看到产物文件名列表，但文件本体只在回收时下载。
- 产物上限：单文件 ≤ 256 MB、单任务合计 ≤ 512 MB、master 单产物 zip ≤ 512 MB。超限会报 `artifacts exceed ...` 并带在任务错误里。
  失败（`failed`）任务仍按 `--artifact` 打包产物；**超时（`timeout`）任务不打包产物**。
- 单个任务 stdout / stderr 各截断 1 MB（超出有提示）。
- `--sync` bundle 上限按**压缩后的 `.tgz`** 判定 512 MB（与 master 一致），原始目录 4 GB 仅作保护性中止。
  默认排除：`.git .hg .svn .idea .vscode .cshare node_modules .venv venv __pycache__ .DS_Store`；
  另有 `--exclude PAT` 与根目录 `.cshareignore`。超限报错会列出占用最大的前 5 个顶层目录。
  bundle 在 master 按内容哈希（sha256 前 12 位）缓存，相同目录重复提交不会重复上传。
- 排除的 `node_modules`/`.venv` 等不会上传，远程任务需要时在任务内安装依赖，或投本机池/本地执行。
- 大仓（pnpm 单仓等）多机依赖：`runs/<taskID>` 结束即删，先在每台节点准备持久工作区（如 `~/.cshare/agent/<proj>-ws`）安装依赖；构建任务用随包同步的跨平台 runner 脚本 `chdir` 进去构建，仅把 `dist` 拷回任务 cwd 供 `--artifact` 回收。
  - Windows：同步包内软链会自动解引用为副本（v0.8.8+）；`pnpm` 不能建 symlink 时在 `pnpm-workspace.yaml` 设 `nodeLinker: hoisted` + `packageImportMethod: hardlink`；首次全仓安装可能很慢，`--timeout` 给 3600~5400s。
  - `registry.npmmirror.com` 缺包时换 `https://registry.npmjs.org`；`--env node@26` 的便携环境内可 `npm install -g pnpm@<版本>` 持久安装 pnpm。
- 超时会杀掉进程树；节点静默 60s 后，运行中任务默认重新入队一次（带 `--retry N` 时总尝试次数上限 `1 + N`），再次失联标 `lost`。
- `cshare cancel <job-id>` 只取消仍处于 `pending` 的子任务；**正在 `running` 的任务会继续跑完**（可等其结束或靠 `--timeout` 杀进程树）。
- 本机 worker 的启用槽位由看板「本机算力」勾选控制（`POST /api/local/resources`，仅本机请求可改；持久化在 `<data>/local_resources.json`）；`--worker=false` 关闭内嵌 worker。
- 任务/批次带 `submitted_by`（谁提交的：`user@host`，旧客户端回退为请求来源 IP），看板「发起」列、任务详情与日志都会显示。
- Windows 任务由 `cmd.exe /C` 执行，命令内嵌双引号容易被打断，跨平台任务尽量使用脚本文件或单引号。

## 失败处理与自动重试（重新分配）

| 情况 | 系统行为 |
|---|---|
| 命令退出码非 0 | 任务记 `failed`（带 exit code、stdout/stderr 尾部、错误原因）；设了 `--retry N` 且还有次数 → 重新入队并优先换节点；否则终态失败，同批次其他任务继续跑 |
| 超过 `--timeout` | agent 杀进程树并上报 `timeout`（`timeout after Ns`，exit code -1）；设了 `--retry` 同样重试；**不打包产物** |
| 节点失联 / 宕机 | master 60s 后把运行中任务重新入队（默认 1 次，设 `--retry N` 时为 `N + 1` 次），第二次仍失联记 `lost` |
| 结果上报超时 | 超过任务超时 + 120s 仍未收到结果，master 标 `failed`（`no result reported by agent after timeout+120s`） |
| 同步包 / 环境下载 / 产物失败 | 任务记 `failed`，Error 里写原因（如缺工具链、下载失败、产物超限） |

- **`--retry N` 语义**：每次失败后任务回到 `pending`，记录失败过的节点 `FailedNodes`；只要还有另一个匹配池、在线且有空槽的节点，就不再派给刚失败的节点；没有其他可用节点时允许原节点重试（单节点集群也能用）。总尝试次数 `1 + N`，N 上限 20。
  重试会清空上一次的 stdout/stderr/产物再重跑整个命令，所以任务必须可重复执行（注意外部副作用）。
- 日志：`任务重试: t-xxx 第 1/3 次尝试在节点 node-a 失败（failed）→ 重新入队，优先分配给其他节点`；重试耗尽后按最后一次结果记终态并打印 `任务结束: t-xxx → failed ...`。
- 看板：排队重试的任务显示「重试中」，任务详情有「尝试 N 次」；每个任务保留最后一次尝试的输出与产物。
- **`cshare retry <job-id>`**：只把该批次中 `failed` / `timeout` / `lost` 的子任务按原 TaskSpec（命令、池、代码包、环境、超时、产物规则、重试次数）重新提交为新批次；默认名称「重试 <原批次名>」，`--retry N` 覆盖自动重试次数，`--wait=false` 只提交不等。已完成/已取消的子任务不重复提交；没有失败任务时提示无需重试。
- 取回失败任务的产物：提交时声明 `--artifact` 即可（非超时失败仍打包），用于保留半成品或排查日志。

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
  可选版本：`node` @20/@22/@24/@26（默认 22.12.0），`python` @3.11–@3.14（默认 3.12.16），`zig`。
  PATH 顺序：便携环境 bin（按 `--env` 顺序）→ `tools/bin` → 系统 PATH。
  Windows 布局为 `<env>` 与 `<env>/Scripts`。
  节点上报 `envs` 到注册/心跳 → `/api/state` 的 `nodes[].envs`（key/id/version/installed/installing/progress/error）。
- 示例：`cshare run --sync . --pool any --env node@26 -- 'node build.js {item}'`；
  `--env python@3.12 -- 'python -m pytest'`。

## Web 看板与 HTTP API

- 看板：`http://127.0.0.1:7979/`（局域网 `http://<ip>:7979/`）；follower 的看板代理到 leader。
  包含概览卡、节点卡片（槽位、CPU%、内存、负载、心跳、版本/升级状态）、环境管理、批次进度卡（含耗时）、任务表（固定高度内滚、发起列）、
  批次/任务详情抽屉、实时日志面板、本机算力勾选。
- 认证：设置 token 时请求头 `X-CShare-Token: <token>`（或 `?token=`）；不加即开放模式。
- `GET /api/health` → `{"ok":true,"version":"..."}`
- `GET /api/state` → 全量状态 JSON：`nodes`（含 `version`、`upgrade`、`envs`、`toolchains`）、`jobs`、`tasks`、`stats`（`online_nodes`/`total_slots`/`running`/`pending`...）、`local`（`node_name`/`pool`/`enabled_slots`/`editable`）、`cluster`（`role`/`leader_name`/`leader_url`）、`upgrade`（已发布清单信息）、`version`、`now`
- `GET /api/logs?after=<seq>` → `{entries, seq, gen, capacity}`；leader 内存环形缓冲保留最近 2000 条
  （任务发出/结束/重试/失败与节点完成/失败行均带节点名）。
- `DELETE /api/logs` → 清空看板日志记录（`gen` 递增，`seq` 保持单调；不影响磁盘 `app.log`/`master.log`）。
- `POST /api/jobs` body：`{"name": "...", "submitted_by": "user@host", "tasks": [{...TaskSpec}]}`；`cshare run` 自动填充 `submitted_by`。
  任务失败重试相关字段：`TaskSpec.retries`（`json:"retries"`）。
- `GET /api/jobs/{id}`、`POST /api/jobs/{id}/cancel`（仅取消 pending 子任务）、`GET /api/task/{id}`。
- `POST /api/nodes/{id}/slots` body `{"limit": N}`：设置节点可用槽位上限。
- `POST /api/local/resources` body `{"units":[true,false,...]}`：勾选本机各槽位（仅本机可调用）。
- `POST /api/nodes/{id}/env/install` body `{"toolchain":"c"}`：下发工具链安装请求。
- 升级：`PUT /api/upgrades/manifest`、`GET /api/upgrades/latest`、`PUT|GET /api/upgrades/{version}/{os}/{arch}/bin`、`POST /api/upgrade/start`（body `{nodes?, pool?, force?}`）；状态在 `/api/state` 的 `upgrade` 与 `nodes[].upgrade`。
- master 状态在内存；磁盘缓存位于 `~/.cshare/master`（`bundles/`、`artifacts/`、`local_resources.json`、`upgrades/current.json` 与 `upgrades/<version>/`）。
- 日志位置：macOS/Linux `~/.cshare/app.log`、`<data>/master.log` / `agent.log`；Windows `~/.cshare/logs/master.log`。

## 多平台自升级

`build.sh` 用 ldflags 注入 `Version`/`Commit`/`BuildTime`（`CSHARE_VERSION`，默认见 `build.sh`）并生成 `dist/manifest.json`（version、commit、build_time、各平台 sha256/size/name）。

```bash
cshare upgrade --check                 # 列出已发布版本、已缓存二进制、各节点当前版本与升级状态
cshare upgrade --from-dir dist         # 发布 dist 到当前 leader 并升级全部在线节点（默认 --wait，最多等 3m）
cshare upgrade --from-dir dist --node DESKTOP-CEFTFI2   # 只升指定节点（可重复）
cshare upgrade --from-dir dist --pool windows-amd64     # 只升指定池
cshare upgrade --from-dir dist --publish-only           # 只发布不下发
cshare upgrade --from-dir dist --force --wait           # 版本相同/上次失败也强制重发
```

1. `PUT /api/upgrades/manifest`，再逐平台 `PUT /api/upgrades/{version}/{os}/{arch}/bin`（流式；leader 校验 sha256 并缓存到 `<data>/upgrades/<version>/`）。
2. `POST /api/upgrade/start` 给目标节点下发 `UpgradeCmd`（version、单调递增的 `attempt`、sha256、size、下载 URL），经心跳响应下发；
   `attempt` 基于时间戳，agent 忽略陈旧/重复 attempt；master 在节点报告 active 状态后不重复下发，完成/失败后停止。
3. agent 下载到 `<workdir>/upgrade/cshare.new[.exe]` 并校验 sha256，停止拉取新任务，等 `running == 0`（不打断运行中任务）后替换自身：
   - Unix：备份旧二进制到 `<workdir>/upgrade/cshare.bak*`，原子重命名覆盖，重新签名所在 `.app`（若在 app 包内），然后 `syscall.Exec`（PID 不变）。
   - Windows：`cshare-cli.exe` → `.bak`、新文件重命名到位；若由面板启动（`CSHARE_PANEL=1`），写 `<exe>.upgrade` 标记后退出，面板自动重启 CLI（面板 PID 不变）。
4. 新进程注册后执行清理：删除 `.bak`、临时文件与 `<workdir>/upgrade/pending.json`，日志 `升级成功: vA → vB，已清理旧版本备份`；若版本不匹配则保留备份并记录未完成升级。
5. 状态：`pending|downloading|verifying|waiting|applying|failed|done`，进度在 `/api/state` 的 `nodes[].upgrade` 与看板节点卡片；失败的节点会出现「重试」按钮（`force` 重发）。

调度与保护：
- **leader 自己最后升级**：一轮升级里 leader 的本机节点需等其他目标节点完成/失败（或等待超过 60s）后才收到升级指令，避免 leader 先重启丢失内存中的升级队列。
- **不隐式降级**：节点当前版本高于 leader 上已发布的版本（例如 leader 切换后新 leader 磁盘上还是旧清单）时，`StartUpgrade` 跳过该节点，`--check`/看板不提示「可升级」；确需降级用 `--force`。
- 升级清单只存在接收发布的 leader 磁盘；leader 切换后若提示已发布版本偏旧，重新执行 `cshare upgrade --from-dir dist`（或 `--publish-only`）即可。

## 集群部署速查

- 每台机器运行同样的程序：`cshare master --name <名字>`（或打开菜单栏/管理面板 app），无需区分 master/worker；
  需要口令时各机器都加 `--token <secret>`，不加即无口令开放模式。
- 端口：TCP `7979`（HTTP/看板/调度）、UDP `7978`（自动发现）；防火墙只放行 TCP 7979 与 UDP 7978 即可。
- 纯工作节点：`cshare agent`（自动发现 leader，或 `--master URL --token T`）。
- 节点默认属于 `<os>-<arch>` 池。跨架构共享同一目标产物的办法：各节点用同一交叉目标工具链（如 `zig cc -target ...`），
  让不同池节点产出同一种目标文件，再本地合并链接。
- 限制：leader 内存态任务队列/历史在 leader 掉线后丢失；UDP 被隔离的网段会各自选 leader；
  编译产物只保证同 OS 同架构可移植；单任务 stdout/stderr 各 1MB、产物 zip 512MB、单文件 256MB、合计 512MB；bundle 压缩后 512MB。
