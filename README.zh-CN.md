# Tern 插件商店

[English](README.md) | 简体中文

浏览 [Awesome Tern](https://github.com/theblazehen/awesome-tern)，查看插件的截图和详情，无需离开 [Tern](https://github.com/stencil-hq/tern) 即可安装、更新或移除插件。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/store-dark.webp">
  <img src="images/store-light.webp" alt="Tern 中的插件商店：左侧是插件列表，右侧是详情、操作和截图" width="1280">
</picture>

## 安装

从本仓库的检出目录安装：

```sh
tern plugin link .
```

或者安装已发布的副本：

```sh
tern plugin install github.com/J4ck1e2000/tern-plugin-store
```

在 Tern 的命令面板中执行 **Open Plugin Store**（打开插件商店），或在 macOS 上按 **⌥⇧⌘P**，在 Windows 和 Linux 上按 **Ctrl+Alt+Shift+P**。再次打开时会聚焦已存在的商店标签页。

Tern 通过 `TERN_EXE` 找到自身的 CLI。安装和更新时，宿主还需要 `git` 以及访问 GitHub 的网络连接。

## 浏览与安装

- **发现**（Discover）列出 Awesome Tern 中可安装的插件，显示其描述、分类、星标数和最近推送时间。行内显示与当前排序匹配的星标数或最近推送距今时间。
- **搜索**会在输入时匹配名称、描述、仓库和分类，高亮命中文本，并优先显示名称匹配的插件。按 `/` 跳转到搜索框。发现和已安装各自保留独立的查询；当搜索或分类筛选生效时，副标题会显示结果数量。按 `Esc` 退出搜索并保留查询；再按一次 `Esc` 清空查询。
- **分类**将目录筛选为 Agents、Workspace、Development、Media and fun 或 Building for Tern。**排序**在星标、最近推送和名称之间切换。
- **详情**显示插件的完整描述、GitHub 仓库、分类、星标、最近推送、安装来源，以及目录中列出时显示的截图。截图加载时显示占位符，加载失败时可重试，并可在浏览器中以原始尺寸打开。已安装插件还会显示其链接或复制的版本与提交。详情中的按钮可复制安装来源、提交、检出路径或插件文件夹。
- **已安装**（Installed）列出 Tern 插件文件夹中的所有插件，包括不在社区目录中的插件，以及通过 `tern plugin link` 链接的本地检出。默认将有更新的插件排在前面，也可在排序菜单中切换为按名称排序。
- **更新检查**将每个已安装副本记录的提交与 GitHub 上仓库的最新提交进行比较。**Installed** 标签会显示可用更新数量，检查进行中时工具栏会给出提示，检查失败时提供 **Retry**（重试），不会误报所有插件都已是最新。过期的插件显示 **Update available**（有可用更新），**Update all**（全部更新）或 `Shift+U` 会依次更新所有过期副本。已是最新的副本提供 **Reinstall**（重新安装）。
- **已安装副本**即使不在目录中，也仍可从安装时记录的 origin 更新。**Remove**（移除）会要求行内确认（`y` / `n` 也可用）。
- **商店更新**最多每天检查一次本仓库的清单。有新版本时，列表上方会显示提示条：**Update now**（立即更新）会安装新版本并重新加载插件，链接的检出显示 **Copy git pull**，改为复制 `git pull --ff-only`；**Dismiss**（忽略）会隐藏该版本的提示。
- **链接的检出**显示 **Linked**（已链接，当 git origin 匹配目录条目时在发现中也会显示）、其路径，以及 **Unlink**（取消链接）操作，取消链接会将检出保留在磁盘上。
- 商店会隐藏自身的 **Remove** 和针对单个插件的 **Update** 操作；自身更新通过列表上方的更新提示条完成。
- 操作进度会持续显示在窗格上方，包含已用时间和 **Cancel**（取消）按钮。安装、更新或移除失败时提供 **Retry**（重试）、复制错误详情以及展开完整命令输出。
- 按 `?` 或 **Shortcuts**（快捷键）打开键盘快捷键对话框；对话框打开时按键不会作用到后面的商店。

插件变更通过官方的 `tern plugin` 命令执行。已安装副本在 `.tern-origin.json` 中记录来源，因此即使 Tern 重启，商店仍能跟踪它安装过的内容。目录缓存在插件的键值存储中：重新打开商店会立即显示缓存的列表，并在后台刷新。离线时，上次的目录仍可浏览。

## 键盘快捷键

| 按键 | 操作 |
| --- | --- |
| `↑` / `↓` 或 `k` / `j` | 移动选中项 |
| `Page Up` / `Page Down` | 上下跳转八行 |
| `Home` / `End` 或 `g` / `G` | 跳转到第一个或最后一个结果 |
| `Enter` | 在窄窗格中打开详情，或确认待执行的操作 |
| `i` | 安装选中的目录插件（尚未安装时） |
| `u` | 更新或重新安装选中的已安装副本 |
| `Shift+U` | 更新所有过期的已安装副本 |
| `x` | 移除或取消链接选中的已安装副本（会要求确认） |
| `o` | 在 GitHub 上打开选中插件的仓库 |
| `f` | 打开选中插件的文件夹 |
| `y` / `n` | 确认或取消待执行的移除或取消链接 |
| `/` | 搜索插件 |
| `Tab` / `Shift+Tab` | 在发现和已安装之间切换 |
| `r` | 刷新目录和已安装插件 |
| `?` | 显示或隐藏键盘快捷键 |
| `Esc` | 关闭快捷键或确认框、从详情返回、退出搜索或清空查询 |

点击一行会选中它；在紧凑窗格中，再次点击（双击）或按 **Enter** 会打开其详情视图，**Plugins** 则返回列表。

## 数据与隐私

目录从 GitHub 上 Awesome Tern 的 `list.yml` 和 `metadata.json` 获取。不会发送任何与你账户相关的信息。插件安装会克隆你选择的公开 GitHub 仓库。检查更新时，商店还会向 GitHub 查询每个已安装插件所记录 origin 的最新提交（`git ls-remote`）。商店仅读取 Tern 的插件文件夹，以显示链接和来源信息。商店每天最多还会从 `raw.githubusercontent.com` 获取一次本仓库的 `plugin.toml` 以检查新版本；设置 `PLUGIN_STORE_UPDATE_URL=off` 可禁用该检查，也可将其指向其他清单地址。

Awesome Tern 是一个独立的社区项目。目录条目、描述和截图归其作者所有。

## 开发

该包由四个文件组成：

- `host.luau` — 状态、目录刷新、插件操作和块视图。
- `catalog.luau` — Awesome Tern 目录的解析器以及来源/日期格式化。
- `window.luau` — **Open Plugin Store** 命令和快捷键。
- `store.css` — 响应式浅色/深色界面。

在 Tern 中使用 **Reload plugins**（重新加载插件）或以下命令重新加载：

```sh
tern plugin reload plugin-store
```

运行场景测试：`./tests/run.sh`（脚本会设置 `PLUGIN_STORE_UPDATE_URL=off`，使更新检查保持离线）。

## 许可证

[MIT](LICENSE)。保留原始 Tern 版权声明。
