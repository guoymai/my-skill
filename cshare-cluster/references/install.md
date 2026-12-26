# cshare 安装与部署

仓库：<https://github.com/guoymai/cshare>

## 1. 获取二进制（推荐，节点零依赖）

仓库 `dist/` 里有交叉编译好的单文件二进制，目标机器不需要装 Go/Python/Docker：

| 机器 | 文件 |
|---|---|
| macOS Apple Silicon | `dist/cshare-darwin-arm64` |
| macOS Intel | `dist/cshare-darwin-amd64` |
| Windows x64 | `dist/cshare-windows-amd64.exe`（安装包 `cshare-windows-setup.exe`） |
| Linux x64 / arm64 | `dist/cshare-linux-amd64` / `dist/cshare-linux-arm64` |

`dist/manifest.json` 记录版本、commit、构建时间与每个平台的 sha256/大小，供自升级使用。

```bash
git clone https://github.com/guoymai/cshare.git
cd cshare
```

也可以直接从 GitHub 仓库下载 `dist/` 下对应文件（或 macOS 的 `dist/cshare-macos.dmg`、Windows 的 `dist/cshare-windows-setup.exe`）。

## 2. 每台机器启动 master

```bash
# macOS / Linux
./cshare-linux-amd64 master --name my-node      # 或 ./cshare-darwin-arm64 master --name mac-mini
# Windows
cshare-windows-amd64.exe master --name win-pc
```

- 默认监听 `:7979`，自带 worker（槽位=CPU 核数），UDP `7978` 自动发现并选举 leader。
- 无口令开放模式（局域网共享用）；需要口令时每台都加 `--token <secret>`。
- 首次监听时系统防火墙弹窗要允许（TCP 7979、UDP 7978）。

## 3. 可选：桌面应用

- macOS 菜单栏应用：`macapp/`，构建 `./macapp/build.sh`（需要 Xcode 命令行工具）生成
  `macapp/build/cshare-topbar.app` 与 `dist/cshare-macos.dmg`；安装后拖进 `/Applications` 或 `~/Applications`，
  自动拉起内置 master，菜单里可打开看板、启停 master、看角色与节点。
- Windows 管理面板：`winapp/`，构建 `.\winapp\build.ps1`（需要 Go 1.22+ 与 Inno Setup 6；加 `-SkipInstaller` 只出 exe）；
  安装包默认按当前用户安装，自动启动管理面板与内置 `cshare master`。

## 4. 让 `cshare` 在 PATH 里（方便脚本调用）

```bash
mkdir -p ~/.local/bin
cp dist/cshare-darwin-arm64 ~/.local/bin/cshare   # 按平台选对应文件
chmod +x ~/.local/bin/cshare
cshare version
```

预检脚本会依次查找：`$CSHARE_BIN` → `PATH` 中的 `cshare` → `~/.local/bin/cshare` →
`~/Applications/cshare-topbar.app/Contents/Resources/cshare` → `~/Applications/cshare.app/Contents/MacOS/cshare` →
`/Applications/cshare-topbar.app/Contents/Resources/cshare` → `/Applications/cshare.app/Contents/MacOS/cshare`。

## 5. 从源码构建 dist（可选，需要 Go 1.22+）

```bash
export CGO_ENABLED=0
export GOPROXY=https://goproxy.cn,direct   # 国内网络建议
./build.sh                                  # 产出 dist/ 下五平台二进制 + dist/manifest.json
cp dist/cshare-windows-amd64.exe dist/cshare-cli.exe   # Windows 节点/面板使用的文件名
./macapp/build.sh                           # macOS 菜单栏 app（需要 Xcode 命令行工具）
# Windows 管理面板/安装包需在 Windows 上执行：.\winapp\build.ps1
```

版本号由 `CSHARE_VERSION` 注入（默认见 `build.sh`），同时 `internal/proto/proto.go` 的 `Version` 默认值要一起改；
`build.sh` 通过 ldflags 注入 `Version`/`Commit`/`BuildTime` 并生成 `dist/manifest.json`。

## 6. 多平台自升级（升级后自动清理旧备份）

```bash
cshare upgrade --check                    # 查看已发布版本、缓存二进制、各节点版本与升级状态
cshare upgrade --from-dir dist            # 发布 dist 并升级所有在线节点（默认等 3 分钟）
cshare upgrade --from-dir dist --node <节点名> --force --wait   # 只升/重试指定节点
cshare upgrade --from-dir dist --publish-only                   # 只发布不下发
```

- 节点在 `running == 0`（没有运行中的任务）时才应用升级：Unix 原子替换并 `syscall.Exec`（PID 不变，app 包内会重新签名）；
  Windows 由管理面板（`CSHARE_PANEL=1` + `<exe>.upgrade` 标记）在 CLI 退出后自动重启。
- 升级成功后新进程会删除 `<workdir>/upgrade` 下的旧 `.bak`/临时文件/`pending.json` 并记录日志；leader 自己最后升级；
  节点版本高于 leader 上缓存的旧清单时不会误降级（确需降级用 `--force`）。
- 升级清单只存在接收发布的 leader 磁盘上；leader 切换后如果 `--check` 显示已发布版本偏旧，重新执行 `cshare upgrade --from-dir dist --publish-only` 同步即可。
- 新装机器的 Windows 安装包可能不是最新版本，首次启动后执行一次 `cshare upgrade --from-dir dist`（或等已有节点升级时同步升级）即可。

## 7. 常用验证

```bash
cshare version
cshare status            # 节点、槽位、任务统计
cshare nodes
cshare upgrade --check   # 节点版本与升级状态
curl -s http://127.0.0.1:7979/api/health
bash <skill-dir>/scripts/preflight.sh
```
