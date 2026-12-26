---
name: cshare-cluster
description: 用局域网内的 cshare 算力集群（多台 Mac/Windows/Linux 的 CPU 池）来编译、构建、跑测试或批量任务。当用户提到 cshare、算力集群、分布式编译、多机编译、局域网算力、把构建/测试分到其他机器、或项目的编译/测试/打包耗时想用多台机器并行加速时使用。自动发现本机 master；集群不可用时回退本机构建。
---

# cshare-cluster：用局域网算力集群执行构建与批量任务

把一台机器上的工作（编译、测试、打包、数据批处理）通过 `cshare run` 提交给局域网里跑着 `cshare master` 的其他机器，
按 CPU 核数切槽位并行执行，产物自动回收。默认本机通常已运行菜单栏应用 `cshare-topbar.app`（含 master + 本机 worker），
端口 `7979`，UDP `7978` 自动发现；每台机器都跑 master，自动选举一个 leader，其余 follower 代理集群 API，
所以访问任意一台可达的本机 master 都行。**先跑预检，能连上集群就用集群，连不上就老实用本机工具链并在回复里说明原因。**

## 工作流程

### 1. 预检（每次先做）

```bash
bash <skill-dir>/scripts/preflight.sh
```

读取 `key=value` 输出（路径用输出里的值，不要猜）：

- `CLI`：要调用的 cshare 二进制路径。
- `HOST_POOL`：当前机器的池，如 `darwin-arm64`。
- `CLUSTER_OK=1`、`ONLINE_NODES`、`TOTAL_SLOTS`、`RUNNING`、`PENDING`、`POOL_<os>_<arch>=<slots>`：各池的在线槽位。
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
  --name build -- '<构建命令>'
```

- `--sync .` 把项目按内容寻址打包上传（自动排除 `.git`、`node_modules`、`.venv`、`__pycache__` 等），
  任务在节点上的全新副本里执行。不加 `--sync` 任务在空工作目录里跑，只适合不需要项目文件的命令（`go version`、`cc --version`）。
- 构建根在子目录时用 `--dir sub`，不要在命令里写 `cd`。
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

- `--artifact GLOB`（可重复）按相对任务工作目录的匹配收集产物文件；`--collect DIR` 下载并合并所有任务产物到本地 `DIR`，保留相对路径。
  不加 `--artifact`/`--collect` 时产物留在节点上，任务结束即丢弃。
- 多阶段构建按阶段顺序跑（编译 → 收集 → 链接），后一阶段消费前一阶段回收的文件。

**C. 池选择规则**

- 编译出的二进制只在**同 OS + 同 CPU 架构**之间通用。产物要本机运行，用精确池（`darwin-arm64`、`darwin-amd64`、`linux-amd64`、`windows-amd64`，通常就是 `HOST_POOL`）。
- `--pool any` 只用于与架构无关的结果（脚本、文档、纯 Go 测试且结果不当二进制发布、数据处理），或每个在线节点都有需要的工具链。
- `--pool arm64` 匹配任意系统的 arm64；需要特定 OS 时不要用。
- 每个 worker 必须已有对应工具链（`go`、`cc`、`cargo`、`node`、`python3` 等）；本机 master 的 worker 在本机，工具链必然可用，其他机器可能缺。
- **便携环境包**可免装工具链：`--env node@22`、`--env python@3.12`、`--env zig`（可重复、可与 `K=V` 环境变量混用）。
  节点首次收到时自动下载并缓存在 `<workdir>/envs/<key>/` 并前置到任务 PATH；`zig` 在 Windows 节点还能提供 `cc`/`gcc`/`clang` 包装。
  任务协议字段为 `TaskSpec.Pkgs`（json `pkgs`）。详见 `references/cshare-usage.md`。

**D. 项目依赖注意**

- `node_modules`、`.venv`、`venv`、`.cache` 不会被打包上传；远程任务需要依赖时在任务内安装（`npm ci`、`pip install -r ...`），
  或改投本机节点 / 本地执行。
- Go module 与 Cargo 缓存在节点上跨任务保留，首次可能下载依赖，之后命中缓存。
- bundle 上限 500 MB，别把构建产物目录同步上去（构建到独立目录或先清理）。
- `--sync` 会把工作区文件上传到 master 的 bundle 缓存（`~/.cshare/master/bundles`）；**不要同步密钥**（`.env`、私钥、凭证），
  不确定时改在本地构建或只同步脱敏后的临时目录。
- 平台差异：Windows 任务用 `cmd.exe /C` 执行且工作目录布局与 unix 不同；跨平台命令尽量写成可移植脚本（如 JS/Python 脚本文件），
  避免依赖 shell 特有语法。

### 3. 执行与校验

- `cshare run` 默认等待：全部成功退出码 `0`；有失败/超时退出码 `1` 并打印失败任务的 stderr 尾部。**非 0 一律视为构建失败**，不要自行忽略。
- 很长的构建用 `--wait=false` 先提交，再轮询 `"$CLI" status --json`（或看看板 `http://127.0.0.1:7979/`）。
  取消排队任务：`"$CLI" cancel <job-id>`。
- 跨阶段/多阶段构建按顺序执行，确保后一阶段拿到已回收产物。
- 校验最终产物存在，并汇报：提交的命令、所用池、任务数、墙钟耗时、回收的产物。用了其他池的产物时用 `file <binary>` 确认架构符合预期。
- 远程任务因环境原因失败（缺编译器、依赖下载被墙）时：改投 `HOST_POOL`/本机节点、或加对应 `--env` 便携环境包、或本地构建并解释原因。
- 看板 / API 使用（`/api/state`、环境管理一键装 zig、`/api/logs` 日志增量与清空、本机算力勾选）见 `references/cshare-usage.md`。

## 常用命令速查

| 目的 | 命令 |
|---|---|
| 探测集群 | `bash <skill-dir>/scripts/preflight.sh` |
| 列出节点 | `"$CLI" nodes` |
| 单命令构建 | `"$CLI" run --sync . --pool <pool> --name build -- 'make -j4'` |
| 切片并行 | `"$CLI" run --sync . --pool <pool> --items items.txt --artifact 'out/*' --collect ./out -- 'cc -c {item} -o out/{item}.o'` |
| 平台无关测试 | `"$CLI" run --sync . --pool any --items pkgs.txt -- 'go test {item}'` |
| 临时 node 环境 | `"$CLI" run --sync . --pool any --env node@22 -- 'node build.js'` |
| 查看状态 | `"$CLI" status --json` / `"$CLI" jobs -n 20` |
| 取消排队 | `"$CLI" cancel <job-id>` |

详细参数、退出码、HTTP API、端口协议与限制：`references/cshare-usage.md`。
给不支持 skill 的 AI 直接复制用的提示词：`references/prompt-template.md`。
安装与部署（从源码或 dist 二进制、菜单栏应用）：`references/install.md` 或上游仓库 <https://github.com/guoymai/cshare>。
