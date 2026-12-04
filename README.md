<div align="center">

<img src="Resources/OwnClip.png" width="112" height="112" alt="OwnClip Logo">

# OwnClip

**常驻菜单栏的原生 macOS 剪贴板工具。**

找回剪贴板历史，依次粘贴多条内容，在 Finder 中用 `⌘X` 和 `⌘V` 移动文件。

免费使用，源码公开。支持 macOS 14 或更高版本。

![macOS](https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple)
![Swift](https://img.shields.io/badge/Swift-Native-F05138?style=flat-square&logo=swift&logoColor=white)
![Dependencies](https://img.shields.io/badge/Dependencies-0-307A59?style=flat-square)
[![Release](https://img.shields.io/github/v/release/Poole33/own-clip?style=flat-square)](https://github.com/Poole33/own-clip/releases/latest)

[下载最新版本](https://github.com/Poole33/own-clip/releases/latest) · [官网演示](https://poole33.github.io/) · [English](README.en.md)

[安装](#安装) · [功能](#功能) · [设计理念](#设计理念) · [使用指南](docs/usage.md) · [开发指南](docs/development.md)

</div>

## 安装

需要 **macOS 14 或更高版本**。在发布页按 Mac 的芯片类型选择 DMG。Apple Silicon（M 系列）选 `arm64`，Intel 选 `x86_64`。 [GitHub Releases](https://github.com/Poole33/own-clip/releases/latest)

1. 打开 DMG，将 `OwnClip.app` 拖入「应用程序」，再从那里启动。
2. 按 OwnClip 的引导在「系统设置 → 隐私与安全性」授予自动粘贴权限。看到授权成功提示后，选择「立即重启」。
3. 若系统提示访问剪贴板，允许后即可记录历史。使用顺序粘贴时，按提示启用输入监控。

> [!NOTE]
> 当前发布的安装包使用自签名证书，未经 Apple 公证。若 macOS 阻止首次打开，请按系统提示在「隐私与安全性」中确认打开。 [使用指南](docs/usage.md#安装)

### 第一次使用

在备忘录中分别复制两段文字，把光标留在可编辑区域。按 `⌘⇧V` 打开历史，选中最先复制的那段文字，按 `Return` 粘贴回备忘录。

## 功能

### 找回刚才复制的内容

按 `⌘⇧V` 打开剪贴板历史。历史支持文本、富文本、图片和文件等条目，可按文字、文件名或来源应用搜索。按 `Return` 将选中条目粘贴回原应用，按 `⌘Return` 可去掉文字格式。

历史提供屏幕底部长条和浮动列表两种展示方式，可在设置中切换。

### 连续复制，依次粘贴

按 `⌘⇧C` 打开顺序粘贴，再连续复制多条内容。把光标放到目标应用，按 `⌘V` 逐条粘贴，适合填写表单或整理资料。

支持“用后移除”和“循环使用”，也可以反转顺序，或从历史中添加条目。关闭顺序粘贴后，`⌘V` 恢复普通粘贴。

### 在 Finder 中剪切文件

在「设置 → 通用」中开启「Finder 文件剪切」，并按提示授予辅助功能权限。选中文件按 `⌘X`，进入目标文件夹按 `⌘V`，由 Finder 完成移动。这项功能默认关闭。

编辑文字或文件名时，`⌘X` 仍执行系统的剪切操作。

## 常用快捷键

| 操作 | 默认快捷键 | 生效范围 |
| --- | --- | --- |
| 打开剪贴板历史 | `⌘⇧V` | 全局 |
| 打开顺序粘贴 | `⌘⇧C` | 全局 |
| 粘贴选中条目 | `Return` | 历史面板 |
| 粘贴为纯文本 | `⌘Return` | 历史面板 |
| 粘贴当前结果的第 1–10 条 | `⌘1` 至 `⌘0` | 历史面板 |
| 粘贴下一条 | `⌘V` | 顺序粘贴启用时 |
| 关闭当前窗口 | `Esc` / `⌘W` | OwnClip 窗口 |
| 标记文件待移动 / 移动到目标目录 | `⌘X` / `⌘V` | Finder 文件剪切启用时 |

可在「设置 → 快捷键」中改键。`Esc` 和 `⌘W` 保留为标准窗口操作。界面支持简体中文和 English，默认跟随系统。也可在设置中开启登录时自动启动。

## 本地存储

剪贴板历史只保存在这台 Mac 上，无需账号，核心功能可离线使用。OwnClip 会联网访问 GitHub Releases 检查更新，更新请求只获取发布信息，不发送剪贴板内容。

- 历史存放在 `~/Library/Application Support/OwnClip`。
- 默认保留 **1 天**，可在设置中调整为 **1–7 天**，也可手动清空。
- 从 Finder 复制的文件（含视频）保留原文件引用。直接复制的图片和视频数据保存在本机。原文件不可访问时，OwnClip 会提示。

## 设计理念

我做 OwnClip，是因为每天都要找回复制过的内容、把几条信息依次填进表单，或在 Finder 的文件夹之间移动文件。我想用一个常驻菜单栏的小工具，把这三件事做顺手。

OwnClip 使用 Swift、AppKit 和 SwiftUI，零第三方依赖。面板使用系统材质和选中颜色，跟随浅色与深色外观，也支持系统的「降低透明度」设置。

> 如果在使用的某一瞬间，你觉得“这本来就是 macOS 的功能”，OwnClip 就做对了。

## 从源码构建

在 macOS 上安装 Xcode 命令行工具后，在项目根目录运行以下命令。

```bash
./Tools/setup-signing.sh
./build.sh
```

首次运行签名脚本会在当前用户的钥匙串中配置本地代码签名证书和私钥，macOS 可能要求确认。后续构建复用同一签名身份。

构建输出为 `dist/OwnClip.app`、`dist/OwnClip-<版本号>-<架构>.dmg` 和 `dist/OwnClip.app.dSYM`。默认使用当前 Mac 的架构，可通过 `OWNCLIP_ARCH` 指定 `arm64` 或 `x86_64`。只构建应用和调试符号时，运行 `./build.sh --app-only`。

运行回归检查。

```bash
./Tools/smoke-test.sh
```

项目结构、签名迁移和 Developer ID 公证流程见 [开发指南](docs/development.md)。

## 反馈

欢迎报告问题或提出建议。报告问题时，请附上 macOS 版本、OwnClip 版本和复现步骤。提出功能建议时，请描述使用场景和遇到问题的频率。 [GitHub Issues](https://github.com/Poole33/own-clip/issues)
