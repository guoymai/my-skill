# my-skill

个人可复用 AI skill 合集。每个 skill 一个文件夹，内含 `SKILL.md`（主指令）与 `references/`（参考资料）。

## Skill 列表

| Skill | 说明 |
| --- | --- |
| [app-control-api](app-control-api/SKILL.md) | 给任意项目加一套「控制接口」——本机 HTTP 控制 API + 网页控制台，让外部脚本或 AI 能查询状态、执行动作、截图、读增量日志并拿回结果。含 XDesk 实现案例、各平台代码骨架（Android / Electron / Python / Web / CLI / Playwright）与给其他 AI 的提示词模板 |
| [cshare-cluster](cshare-cluster/SKILL.md) | 用局域网内的 cshare 算力集群（多台 Mac/Windows/Linux 的 CPU 池）来编译、构建、跑测试或批量任务：自动发现集群、按编译单元/测试包切片并行、同步排除（`.cshareignore`/`--exclude`）与产物回收、便携环境包（node@20–26/python/zig）、失败自动重试换节点（`--retry`/`cshare retry`）、多平台自升级（`cshare upgrade`）、看板与 HTTP API。含预检脚本、参数/协议参考、安装部署与给其他 AI 的提示词模板 |

## 安装

### 方式一：复制到用户级 skills 目录（所有项目可用）

```bash
cp -R app-control-api ~/.claude/skills/
```

或建软链接（`git pull` 后自动生效）：

```bash
ln -s "$(pwd)/app-control-api" ~/.claude/skills/app-control-api
```

### 方式二：只给某个项目用

把 `app-control-api/` 复制到该项目的 `.claude/skills/` 目录：

```bash
cp -R app-control-api <你的项目>/.claude/skills/
```

安装后在 Claude Code 里直接说：

> 用 app-control-api 给这个项目加上控制接口能力

### 其他 AI（网页版 / Cursor / Codex 等）

把 [app-control-api/references/prompt-template.md](app-control-api/references/prompt-template.md) 整段复制过去，填上项目类型与入口即可。

## 目录约定

```
my-skill/
├── app-control-api/
│   ├── SKILL.md
│   └── references/
│       ├── xdesk-case-study.md      # XDesk 控制接口实现拆解
│       ├── platform-recipes.md      # 各平台实现骨架 + 网页控制台最小模板
│       └── prompt-template.md       # 给不支持 skill 的 AI 的提示词
└── cshare-cluster/
    ├── SKILL.md
    ├── scripts/
    │   └── preflight.sh             # 预检：定位 cshare CLI、探测集群、报告各池槽位
    └── references/
        ├── cshare-usage.md          # 命令/参数/任务生命周期/看板 HTTP API/环境管理
        ├── install.md               # 获取二进制、master 部署、桌面应用、从源码构建
        └── prompt-template.md       # 给不支持 skill 的 AI 的提示词
```
