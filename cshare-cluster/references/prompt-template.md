# 给其他 AI 的提示词（复制粘贴用）

> 用法：把下面整段贴给任意 AI（网页版 / Cursor / Codex / 其他 CLI），把 `<项目说明>` 换成你的项目情况。
> Claude Code 里不用贴这段，直接说「用 cshare-cluster 把这个项目放到局域网算力集群上构建/测试」即可。

---

请用局域网里的 **cshare 算力集群** 来执行这个项目的构建/测试，尽量并行、别只在本机干等。

<项目说明>：这是一个 ____（C/C++ / Go / Rust / Node / Python / Java…）项目，构建/测试命令是 ____，
入口目录是 ____，期望产物是 ____（可执行文件 / 测试结果 / 报告…）。

请按下面的流程做（如项目有明确理由可调整，但先说明原因）：

## 1. 预检

先运行 `bash <skill-dir>/scripts/preflight.sh`（若拿不到脚本，直接 `cshare status --json` 或用 `curl -s http://127.0.0.1:7979/api/state`）：

- 读到 `CLI`（要用的 cshare 路径）、`HOST_POOL`（当前机器池，如 `darwin-arm64`）、`CLUSTER_OK`、
  各 `POOL_<os>_<arch>=<slots>` 在线槽位（仅统计 30 秒内有心跳的节点）、`LOCAL_ENABLED_SLOTS`。
- `CLUSTER_OK=0`：回退到本机构建命令，并告诉我集群为什么不可用（`REASON`）。
- 只往输出里存在且大于 0 的池提交任务。

## 2. 提交方式

- 小/中型项目或单条命令：
  `cshare run --sync . --pool <池> --timeout 1800 --name build --artifact '<产物glob>' --collect ./out -- '<构建命令>'`。
- 有多文件/多包/多测试目标时按单元切片（推荐）：
  把每个编译单元或测试包写到 items 文件（一行一个），命令里用 `{item}`（**不要自己加引号**，cshare 会转义），
  例如：
  ```bash
  cshare run --sync . --pool <HOST_POOL> --timeout 1800 \
    --items items.txt --artifact 'build/obj/*.o' --collect ./out \
    -- 'mkdir -p build/obj && cc -O2 -c {item} -o build/obj/$(basename {item} .c).o'
  ```
  `--collect` 回收的产物保留相对路径，后续在本地或下一次 `cshare run` 里链接/汇总。
- **必须声明并回收产物**：任务工作目录 `runs/<taskID>` 在任务结束（成功/失败/超时）后立即删除，
  不加 `--artifact` + `--collect` 就拿不到任何文件，事后也不能从节点取回。`--artifact` 匹配到目录会递归打包（如 `apps/*/dist`）。
  失败任务仍会打包产物；超时任务不打包。产物上限：单文件 ≤ 256 MB、单任务合计 ≤ 512 MB。
- **同步包不要手工复制临时目录**：`--sync` 压缩后 `.tgz` 上限 512 MB；项目里有 `.repos`、`dist`、缓存等大目录时，
  在项目根写 `.cshareignore`（每行一个模式，如 `.repos`、`apps/*/dist`）或加 `--exclude PAT`，再 `--sync .`。
  默认已排除 `.git`、`node_modules`、`.venv`、`__pycache__` 等；不要同步 `.env`/私钥/凭证。
- 池的选择：产物要在当前机器运行 → 用 `HOST_POOL` 这类精确池；结果与架构无关（脚本、文档、纯数据/纯 Go 测试）→ 可 `--pool any`。
- 节点缺工具链或版本不符（如项目要求 Node 26 而节点预装 24）时用便携环境包：
  `--env node@26`（可选 `@20`/`@22`/`@24`/`@26`）、`--env python@3.12`、`--env zig`（可重复，可与 `--env K=V` 混用），
  节点自动下载并缓存，不占任务超时。
- 注意：`node_modules`、`.venv` 等不会随 `--sync` 上传，远程任务需要时在任务里安装（`npm ci` 等）；
  Windows 任务用 `cmd.exe /C`，避免命令内嵌双引号，跨平台命令尽量写成脚本文件。

## 3. 执行、失败处理与交付

- 默认等待；退出码 `0` 才算成功，非 0 视为失败并把失败 stderr 尾部转述给我。构建失败不要自行忽略。
- 失败自动重试并换节点：提交时加 `--retry N`（如 `--retry 2`），任务失败/超时会重新排队，优先分配到另一台节点，次数用尽才最终失败。
- 只重跑失败子任务：`cshare retry <job-id>`（沿用原命令/代码包/环境/产物规则；`--retry N` 可覆盖重试次数）。
- 很长的构建用 `--wait=false` 提交后 `cshare status --json` 轮询；取消排队任务用 `cshare cancel <job-id>`
  （**只取消 pending，运行中的任务会继续跑完**）。
- 完成后校验产物存在，并汇报：提交命令、用的池、任务数、墙钟耗时、回收产物路径，以及和本机构建相比的并行效果。
- 远程失败（缺编译器/版本不符/依赖下载被墙）时：加 `--env` 便携环境包、改投 `HOST_POOL`/本机池，或回退本地构建并说明原因。
