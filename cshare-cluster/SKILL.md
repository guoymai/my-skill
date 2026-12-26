---
name: cshare-cluster
description: 用局域网内的 cshare 算力集群（多台 Mac/Windows/Linux 的 CPU 池）来编译、构建、跑测试或批量任务。当用户提到 cshare、算力集群、分布式编译、多机编译、局域网算力、把构建/测试分到其他机器、或项目的编译/测试/打包耗时想用多台机器并行加速时使用。自动发现本机 master；集群不可用时回退本机构建。
---

# cshare-cluster：用局域网算力集群执行构建与批量任务

把一台机器上的工作（编译、测试、打包、数据批处理）通过 `cshare run` 提交给局域网里跑着 `cshare master` 的其他机器，
按 CPU 核数切槽位并行执行，产物自动回收。默认本机通常已运行菜单栏应用 `cshare-topbar.app`（含 master + 本机 worker），
端口 `7979`，UDP `7978` 自动发现；每台机器都跑 master，自动选举一个 leader，其余 follower 代理集群 API，
所以访问任意一台可达的本机 master 都行。**先跑预检，能连上集群就用集群，连不上就老实用本机工具链并在回复里说明原因。**

> **两个最容易踩的坑**
> 1. **任务工作目录 `runs/<taskID>` 在任务结束（成功/失败/超时）后立即删除**。构建产物必须在提交时就写 `--artifact 'glob' --collect DIR` 才能取回；事后再去节点 `~/.cshare/agent/runs/t-xxx` 找是找不到的。
> 2. **`.repos`、`dist`、缓存等大目录别硬塞进 `--sync`**：同步包按 gzip 后 `.tgz` 限制 **512 MB**。用项目根目录的 `.cshareignore` 或 `--exclude PAT` 排除，**不要手工复制一份临时目录再同步**。

## 工作流程

### 1. 预检（每次先做）

```bash
bash <skill-dir>/scripts/preflight.sh
```

读取 `key=value` 输出（路径用输出里的值，不要猜）：

- `CLI`：要调用的 cshare 二进制路径；`CLI_VERSION` 是它的版本。
- `HOST_POOL`：当前机器的池，如 `darwin-arm64`。
- `CLUSTER_OK=1`、`ONLINE_NODES`、`TOTAL_SLOTS`、`RUNNING`、`PENDING`、`POOL_<os>_<arch>=<slots>`：各池的在线槽位
  （只统计 30 秒内有心跳的节点；`VERSION` 是集群 master 版本）。
  只往输出里存在且大于 0 的池提交；没列出的池不要投。
- `LOCAL_ENABLED_SLOTS`：看板「本机算力」勾选的本地槽位数（0 表示本机 worker 不接任务）。

`CLUSTER_OK=0` 时：

- 回退到项目原本的本机构建命令，并简短告知用户集群不可用（附 `REASON`）。
- 如果用户预期集群在线：检查 `~/Applications/cshare-topbar.app`（`open ~/Applications/cshare-topbar.app`），
  或用 `"$CLI" master --name <hostname>` 在后台起一个 master；构建结束不需要时不要留下常驻进程。

### 2. 选一种提交方式

**A. 单命令（小中型构建 / 自包含项目）**

```bash
"$CLI" run --sync . --pool <HOST_POOL 或明确池> --timeout 1800 \
  --name build --artifact 'dist/**' --collect ./out \
  -- '<构建命令>'
```

- `--sync .` 把项目按内容寻址打包上传（自动排除 `.git`、`node_modules`、`.venv`、`__pycache__` 等），
  任务在节点上的全新副本里执行。不加 `--sync` 任务在空工作目录里跑，只适合不需要项目文件的命令（`go version`、`cc --version`）。
- 构建根在子目录时用 `--dir sub`，不要在命令里写 `cd`。
- 项目里有大缓存/离线镜像/构建输出（`.repos`、`vendor`、`target`、`dist`、`.next` 等）时，先写 `.cshareignore`（每行一个模式）或加 `--exclude`，
  例如项目根放 `.cshareignore` 写 `.repos`、`apps/*/dist`；详见下方「同步与排除」。
- `--timeout` 默认 600s；大构建调大（如 1800–3600）。

**B. 按编译单元 / 包 / 测试目标切片（推荐，能真正吃满多机多核）**

生成 items 文件（每行一项，空行与 `#` 注释忽略），命令里用 `{item}`（或 `{}`）；cshare 会自动 shell 转义，
**不要再给 `{item}` 手动加引号**：

```bash
# C/C++：每个翻译单元一个任务
find src -name '*.c' | sort > .cshare/items.txt
"$CLI" run --sync . --pool <HOST_POOL> --timeout 1800 \
  --items .cshare/items.txt --artifact 'build/obj/*.o' --collect ./out \
  -- 'mkdir -p build/obj && cc -O2 -c {item} -o build/obj/$(basename {item} .c).o'
# 回收为 out/build/obj/*.o（保留相对路径），再本地链接：
cc out/build/obj/*.o -o out/app
```

```bash
# Go：每个包一个任务
go list ./... > .cshare/items.txt
"$CLI" run --sync . --pool any --timeout 1800 --items .cshare/items.txt -- 'go test {item}'
```

- `--artifact GLOB`（可重复）按相对任务工作目录的匹配收集产物，支持 `* ? []`；**匹配到目录会递归打包整个目录**，
  如 `--artifact 'apps/*/dist'`。`--collect DIR` 下载并合并所有任务产物到本地 `DIR`（保留相对路径）。
- **不声明 `--artifact`（或没配 `--collect`）就不会回收产物**，任务结束 `runs/<taskID>` 整目录删除，事后无法从节点取回。
- 失败（非 0 退出）的任务仍会按 `--artifact` 打包产物（用于排查/保留半成品）；**超时任务不打包产物**。
- 产物上限：单个任务产物 zip ≤ 512 MB，单文件 ≤ 256 MB，单任务合计 ≤ 512 MB；别把 `node_modules` 之类打进产物。
- 多阶段构建按阶段顺序跑（编译 → 收集 → 链接），后一阶段消费前一阶段回收的文件。

**C. 池选择规则**

- **一次 `cshare run` 单任务 = 单节点原子执行**：不会把一条 `pnpm build`/`make` 自动拆到多台机器。想用上多台算力，必须用 `--items` 把工作切成多个子任务（或并发提交多个批次），且 `--pool` 要覆盖那些机器（`any` / `arm64` 等；写成 `darwin-arm64` 精确池时只有该池节点会接活，其它池一律空闲）。排查“根本没用到其它算力”先看 `status --json`/任务记录里的 `pool` 和别的节点是否 `online`。
- 从 v0.8.6 起，同一池多台空闲节点按 `运行数/槽位` 自动分摊排队任务（不会一台抢光整批）；`--pool any` 且各节点都已装依赖/工具链时，`--items` 批次会按槽位比例落到各机器。
- 编译出的二进制只在**同 OS + 同 CPU 架构**之间通用。产物要本机运行，用精确池（`darwin-arm64`、`darwin-amd64`、`linux-amd64`、`windows-amd64`，通常就是 `HOST_POOL`）。
- `--pool any` 只用于与架构无关的结果（脚本、文档、纯 Go 测试且结果不当二进制发布、数据处理），或每个在线节点都有需要的工具链。
- `--pool arm64` 匹配任意系统的 arm64；需要特定 OS 时不要用。
- 每个 worker 必须已有对应工具链（`go`、`cc`、`cargo`、`node`、`python3` 等）；本机 master 的 worker 在本机，工具链必然可用，其他机器可能缺，**版本也可能偏旧**。
- **便携环境包**可免装工具链：`--env node@26`、`--env node@22`、`--env python@3.12`、`--env zig`（可重复、可与 `K=V` 环境变量混用）。
  节点首次收到时自动下载并缓存在 `<workdir>/envs/<key>/` 并前置到任务 PATH；下载时间不计入任务超时；`zig` 在 Windows 节点还能提供 `cc`/`gcc`/`clang` 包装。
  - `node` 可选 `@20` / `@22` / `@24` / `@26`（默认 22.12.0，含 npm）；`python` 可选 `@3.11`–`@3.14`（默认 3.12.16）；`zig`。
  - 项目 `engines`/`volta` 等要求较新 Node（如 26.x）而节点预装是 24.x 时，直接加 `--env node@26`，不要手工在任务里装 Node。
  - 任务协议字段为 `TaskSpec.Pkgs`（json `pkgs`）。详见 `references/cshare-usage.md`。

**C2. 大仓（pnpm 单仓等）跨机准备要点**

- 任务目录 `runs/<taskID>` 结束即删、`node_modules` 默认不同步且代码包压缩上限 512 MB：大仓依赖**不能装在任务目录里**。做法：每台节点准备一个持久工作区（例：`~/.cshare/agent/t4-ws`），每个节点跑一次任务把同步包拷进去并 `pnpm install --frozen-lockfile --ignore-scripts`；之后构建任务用一个小 runner 脚本（随任务同步）`chdir` 到持久目录 `pnpm --filter ./apps/x run build`，只把 `dist` 拷回任务 cwd，再用 `--artifact` + `--collect` 回收。
- 便携环境 `--env node@26` 首次任务会自动下载缓存 node/npm；pnpm 需自己装进该便携环境（任务里 `npm install -g pnpm@<packageManager版本> --registry=https://registry.npmmirror.com`），装在 `<workdir>/envs/node-26.15.1` 里可持久复用。
- **Windows 节点**（实测 v0.8.8）：`os.Symlink` 报 `The handle is invalid`，同步包里的软链已自动解引用拷贝；`pnpm install` 报 `Failed to create symlink ... 句柄无效` 时在持久工作区的 `pnpm-workspace.yaml` 加 `nodeLinker: hoisted`（`.npmrc` 不生效）+ 可加 `packageImportMethod: hardlink`（同盘时快很多）。首次装 2200+ 包/4~5GB 可能很慢（实测十几到几十分钟，`--timeout` 给足如 3600~5400s，`--wait=false`，别中途 kill 重来）。
- registry：国内节点 `registry.npmmirror.com` 明显快但可能缺包（实测 `gt-12.0.0.tgz` 404），失败就换 `https://registry.npmjs.org`；已下载内容在 pnpm store 里重跑 `downloaded 0`。
- 切片粒度按包脚本：如 T4 只有 `apps/web`（vp build）与 `apps/docs`（blume build）有 `build` 脚本，`--items` 两项就能让两台机器并行（web ~25-30s / docs ~110s，docs 慢在等 fonts.google.com 超时）。

**D. 同步与排除（`--sync` 打包规则）**

- 默认排除：`.git .hg .svn .idea .vscode .cshare node_modules .venv venv __pycache__ .DS_Store`。
- 额外排除两种方式（可同时用）：
  - 同步根目录放 `.cshareignore`：每行一个模式，`#` 开头为注释（如写 `.repos`、`*.log`、`apps/*/dist`）；该文件本身不会上传。
  - 命令行 `--exclude PAT`（可重复）。
- 模式规则：**不带 `/`** 匹配任意层级的文件/目录名（`.repos`、`*.log`）；**带 `/`** 匹配相对同步根的路径（`apps/*/dist`）；`**` 匹配任意多级目录（`docs/build/**`、`**/foo.txt`）。
- 上限：**压缩后 `.tgz` ≤ 512 MB**（与 master 上限一致；原始目录 > 4 GB 仅作保护性中止）。超限报错会列出占用最大的前 5 个顶层目录，按提示排除即可，**不要手工复制临时目录再同步**。
  例：完整仓库 558 MB（其中 `.repos` 222 MB）→ 根目录写 `.cshareignore` 排除 `.repos` 与构建输出，直接 `--sync .`。
- 无论是 `.cshareignore` 还是 `--exclude`，被排除的目录不会上传到节点：任务内需要它们时要在任务里重新生成/下载，或改投本机池/本地执行。

**E. 项目依赖注意**

- `node_modules`、`.venv`、`venv`、`.cache` 不会被打包上传；远程任务需要依赖时在任务内安装（`npm ci`、`pip install -r ...`），
  或改投本机节点 / 本地执行。
- Go module 与 Cargo 缓存在节点上跨任务保留，首次可能下载依赖，之后命中缓存。
- `--sync` 会把工作区文件上传到 master 的 bundle 缓存（`~/.cshare/master/bundles`）；**不要同步密钥**（`.env`、私钥、凭证），
  不确定时改在本地构建或只用 `.cshareignore` 排除敏感文件后同步。
- 平台差异：Windows 任务用 `cmd.exe /C` 执行且工作目录布局与 unix 不同；命令内嵌双引号容易被打断，跨平台命令尽量写成可移植脚本（如 JS/Python 脚本文件），避免依赖 shell 特有语法。

### 3. 执行、失败处理与校验

- `cshare run` 默认等待：全部成功退出码 `0`；有失败/超时退出码 `1` 并打印失败任务的 stderr 尾部。**非 0 一律视为构建失败**，不要自行忽略。
- 很长的构建用 `--wait=false` 先提交，再轮询 `"$CLI" status --json`（或看看板 `http://127.0.0.1:7979/`）。
- 取消排队任务：`"$CLI" cancel <job-id>`。**只取消还在 `pending` 的任务；已经在 `running` 的任务会继续跑完**，要等它结束或由 `--timeout` 杀掉进程树。
- **失败自动重试并换节点**：提交时加 `--retry N`（0–20）。任务非 0 退出（`failed`）或超时（`timeout`）且还有重试次数时，master 把它重新放回 `pending`，
  优先派给**另一个**在线、空闲、匹配池的节点；只有没有别的可用节点时才在原节点重试。看板状态显示「重试中」。总尝试次数 = `1 + N`，用尽后才记为失败。
  日志会打印 `任务重试: t-xxx 第 1/3 次尝试在节点 node-a 失败（failed）→ 重新入队，优先分配给其他节点`。重试会清空上一次的输出/产物后重跑整个命令（任务要可重复执行）。
- **只重跑失败子任务**：`"$CLI" retry <job-id> [--retry N] [--name 新批次名] [--wait=false]` 把该批次里 `failed/timeout/lost` 的子任务按原命令、池、代码包、环境、超时、产物规则重新提交为新批次；已完成/已取消的不会重复提交。
- **节点失联**：节点 60s 无心跳后，运行中的任务默认重新入队一次（带 `--retry N` 时上限为 `1 + N` 次），第二次仍失联记 `lost`。
- 跨阶段/多阶段构建按顺序执行，确保后一阶段拿到已回收产物。
- 校验最终产物存在，并汇报：提交的命令、所用池、任务数、墙钟耗时、回收的产物路径。用了其他池的产物时用 `file <binary>` 确认架构符合预期。
- 远程任务因环境原因失败（缺编译器、Node/Python 版本不符、依赖下载被墙）时：加对应 `--env` 便携环境包（如 `--env node@26`）、改投 `HOST_POOL`/本机池、或用 `cshare retry` 重跑，仍不行就本地构建并解释原因。

### 4. 集群运维（升级，按需）

- 查看版本与升级状态：`"$CLI" upgrade --check`（表格列出节点/池/当前版本/升级状态/已发布版本）。
- 发布并升级全部节点：`"$CLI" upgrade --from-dir dist`（`--node NAME` / `--pool P` 只升部分节点，`--force` 强制重装/重试，`--wait` 默认等待，`--timeout 3m`）。
- 升级是自动的：节点空闲（`running==0`）后才替换二进制并重启；升级成功后自动删除旧 `.bak`；leader 自己最后升级；节点版本高于已发布清单时不会误降级（需 `--force`）。
- 升级后的节点重启不影响已提交任务（运行中任务跑完才升级；失联任务由 master 重排）。

## 常用命令速查

| 目的 | 命令 |
|---|---|
| 探测集群 | `bash <skill-dir>/scripts/preflight.sh` |
| 列出节点 | `"$CLI" nodes` |
| 单命令构建 + 回收产物 | `"$CLI" run --sync . --pool <pool> --name build --artifact 'dist/**' --collect ./out -- 'make -j4'` |
| 切片并行 | `"$CLI" run --sync . --pool <pool> --items items.txt --artifact 'out/*' --collect ./out -- 'cc -c {item} -o out/{item}.o'` |
| 排除大目录 | 根目录 `.cshareignore`（每行一个模式）或 `--exclude '.repos' --exclude 'apps/*/dist'` |
| 失败自动重试（换节点） | `"$CLI" run --retry 2 -- ...` |
| 只重跑失败子任务 | `"$CLI" retry <job-id> [--retry N] [--name 新批次名]` |
| 平台无关测试 | `"$CLI" run --sync . --pool any --items pkgs.txt -- 'go test {item}'` |
| 临时 node 环境 | `"$CLI" run --sync . --pool any --env node@26 -- 'node build.js'` |
| 查看状态 | `"$CLI" status --json` / `"$CLI" jobs -n 20` |
| 取消排队 | `"$CLI" cancel <job-id>` |
| 查看升级状态 | `"$CLI" upgrade --check` |
| 发布并升级节点 | `"$CLI" upgrade --from-dir dist` |

详细参数、退出码、HTTP API、失败重试、自升级与限制：`references/cshare-usage.md`。
给不支持 skill 的 AI 直接复制用的提示词：`references/prompt-template.md`。
安装与部署（从源码或 dist 二进制、菜单栏应用）：`references/install.md` 或上游仓库 <https://github.com/guoymai/cshare>。
