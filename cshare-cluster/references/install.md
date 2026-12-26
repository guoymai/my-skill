# cshare 安装与部署

仓库：<https://github.com/guoymai/cshare>

## 1. 获取二进制（推荐，节点零依赖）

仓库 `dist/` 里有交叉编译好的单文件二进制，目标机器不需要装 Go/Python/Docker：

| 机器 | 文件 |
|---|---|
| macOS Apple Silicon | `dist/cshare-darwin-arm64` |
| macOS Intel | `dist/cshare-darwin-amd64` |
| Windows x64 | `dist/cshare-windows-amd64.exe`（安装包 `cshare-windows-setup.exe`） |
| Linux x64 | `dist/cshare-linux-amd64` |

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
`~/Applications/cshare-topbar.app/Contents/Resources/cshare` →
`~/Applications/cshare.app/Contents/MacOS/cshare` → `/Applications/cshare.app/Contents/MacOS/cshare`。

## 5. 从源码构建 dist（可选，需要 Go 1.22+）

```bash
export CGO_ENABLED=0
export GOPROXY=https://goproxy.cn,direct   # 国内网络建议
./build.sh                                  # 产出 dist/ 下四平台二进制
```

## 6. 常用验证

```bash
cshare version
cshare status            # 节点、槽位、任务统计
cshare nodes
curl -s http://127.0.0.1:7979/api/health
bash <skill-dir>/scripts/preflight.sh
```
