# SpaceViewer

[English](../README.md) | 简体中文

极简的 macOS 原生 Quick Look（空格预览）插件，专为 `.jsonl`、Markdown（`.md`）与常见压缩包（`.zip` / `.7z` / `.tar` / `.tar.gz` / `.tar.bz2` / `.tar.xz`）设计。

在 Finder 中选中 `.jsonl`、`.md` 或压缩包按空格，即可瞬间以 Apple 原生单色排版查看预览，不卡大文件，也完全保留你原有的默认打开方式（如 Sublime Text、Typora、归档实用工具等）。

## 核心特性

* **流式头部读取**：仅按字节流读取文件开头，受 `max_size_kb` 上限保护（`.jsonl` 与压缩包内 `.csv`/`.tsv` 同时受 `max_lines` 保护，`.jsonl` 另有内置单行字节上限），几百 MB / GB 级大文件也能秒开且不触发 Quick Look 内存上限。
* **清晰的 `.jsonl` 格式化**：逐条 4 空格缩进、完整保留原始字段顺序、中文及 Emoji 原样展示（自动解码 `\uXXXX`、不转义 `/`）；遇到坏行或截断时以极简灰字提示。
* **阅读器级 Markdown 排版**：纯 Swift 零依赖，基于 macOS `Foundation` 原生解析转译为语义化 HTML，完整支持 YAML Frontmatter 元信息卡、GFM 表格对齐、单色任务复选框、GitHub/Obsidian 风格单色提示块（Callout）与代码块静默语言标签；受沙盒限制无法加载的本地/远程图片会自动降级为精致的单色占位卡片或行内胶囊（`data:image/...` 内联图片则直接渲染），杜绝破图框。
* **极简压缩包目录树 + 单文件 `.jsonl`/`.csv` 直通预览**：直接复用系统自带 `libarchive.2.dylib`（零第三方依赖），支持 `.zip`、`.7z`、`.tar` 及 `.tar.gz`/`.tgz`、`.tar.bz2`/`.tbz2`、`.tar.xz`/`.txz`。多文件包通过原生 `<details>` 折叠树与极淡竖向引导线展示结构；自动修复 Windows 中文（GB18030）文件名乱码；默认过滤 `__MACOSX/`、`.DS_Store`、`._*` 系统噪音；加密条目整行置灰（加密目录头展示居中提示）；对顺序压缩流设置条目数、扫描字节数与耗时硬上限。当未加密压缩包（过滤系统噪音后）仅包含单个 `.jsonl` / `.csv` / `.tsv` 文件（如 `data.jsonl.zip`、`report.csv.zip`，包括单层包装目录，以及 `.jsonl.gz` / `.csv.gz` 等单文件压缩流）时，会直接流式解压头部并渲染格式化 JSONL 或极简单色表格。
* **Apple 原生纯净风格与贴合内容动态窗口**：统一高对比轻盈抗锯齿单色排版（浅色 `#111111` / 深色 `#f5f5f7`）与自动深/浅色适配，无多余工具栏与花哨高亮；仅在截断或回退时展示极简英文尾部提示，并按内容自动估算预览窗口宽高（减少右侧空白、长内容自动拉高纵向视野）。
* **不更改原有打开方式**：不抢占文件关联，安装时自动保留系统里原有的 `.jsonl`、`.md` 与压缩包默认打开应用及图标。
* **按格式独立开关**：打开 `/Applications/SpaceViewer.app` 可分别开关 `.jsonl`、`.md` 与压缩包预览托管并调整读取上限，关闭某格式后即刻恢复系统原生预览行为。
* **零 Xcode IDE 依赖**：纯原生 Swift 实现、无第三方依赖，只需 macOS Command Line Tools 即可一键编译安装。

## 环境要求

* macOS 13.0+（已在 macOS 27 / Apple Silicon 实测通过）
* Apple Command Line Tools（`xcode-select --install`）

## 快速安装

```bash
git clone https://github.com/lynn4am/space-viewer.git
cd space-viewer
chmod +x scripts/*.sh
./scripts/install.sh
```

安装完成后：
1. 在 Finder 中选中任意 `.jsonl`、`.md` 或压缩包（`.zip` / `.7z` / `.tar` / `.tar.gz` 等）文件，按 **空格键** 即可预览。
2. 打开 `/Applications/SpaceViewer.app` 可分别切换 `.jsonl` / `.md` / 压缩包预览开关或修改限制参数。

## 配置文件

配置文件路径：`~/.config/space-viewer/config.json`（与设置界面实时同步，修改后下次按空格立即生效）：

```json
{
  "max_lines": 100,
  "max_size_kb": 512
}
```

* `max_lines`：`.jsonl` 记录条数或压缩包内 `.csv`/`.tsv` 数据行数的最大预览上限（默认 `100`，范围 `1 ~ 10000`）。
* `max_size_kb`：`.jsonl`、`.md` 以及压缩包内直通预览的 `.jsonl`/`.csv`/`.tsv` 从头部读取的最大字节上限，单位 KB（默认 `512`，范围 `4 ~ 16384`）。手动编辑配置时也兼容 `"max_size": "256KB"` / `"1MB"` 或字节整数写法。

## 项目结构

```text
space-viewer/
├── Package.swift                                  # SwiftPM 工程定义
├── Sources/
│   ├── SpaceViewerCore/                           # 共享核心库（配置、流式读取、JSONL / CSV / Markdown / 压缩包解析、动态尺寸估算、HTML 渲染）
│   ├── JSONLPreviewExtension/                     # 沙盒化的 .jsonl Quick Look Preview Extension (.appex)
│   ├── MarkdownPreviewExtension/                  # 沙盒化的 .md Quick Look Preview Extension (.appex)
│   ├── ArchivePreviewExtension/                   # 沙盒化的压缩包 Quick Look Preview Extension (.appex)
│   ├── SpaceViewerApp/                            # 极简 SwiftUI 设置宿主应用 + 异步 pluginkit 开关管理（SpaceViewerAppCore）
│   └── SpaceViewerAppMain/                        # 宿主 App 可执行入口
├── Resources/
│   ├── App/                                       # 宿主 App Info.plist 与 AppIcon.icns
│   ├── JSONLPreview/                              # JSONL 扩展 Info.plist 与沙盒 Entitlements.plist
│   ├── MarkdownPreview/                           # Markdown 扩展 Info.plist 与沙盒 Entitlements.plist
│   └── ArchivePreview/                            # 压缩包扩展 Info.plist 与沙盒 Entitlements.plist
├── Tests/SpaceViewerTests/                        # 核心模块单元测试
├── scripts/                                       # build.sh / install.sh / uninstall.sh
└── docs/
    └── README-zh.md                               # 中文文档
```

## 开发与调试

```bash
# 运行核心单元测试
swift run SpaceViewerTests

# 仅编译打包到 ./build/SpaceViewer.app
./scripts/build.sh

# 查看扩展注册与启用状态（+ 表示已启用，- 表示已停用）
pluginkit -m -v -i com.spaceviewer.app.jsonl-preview
pluginkit -m -v -i com.spaceviewer.app.markdown-preview
pluginkit -m -v -i com.spaceviewer.app.archive-preview

# 手动刷新 Quick Look 缓存
qlmanage -r && qlmanage -r cache

# 命令行测试预览并查看扩展日志
qlmanage -p /path/to/sample.jsonl
qlmanage -p /path/to/README.md
qlmanage -p /path/to/archive.zip
/usr/bin/log show --last 30s --predicate 'subsystem BEGINSWITH "com.spaceviewer.app"' --style compact
```

## 卸载

```bash
./scripts/uninstall.sh
```

卸载会停用并注销所有 Quick Look 扩展、删除 `/Applications/SpaceViewer.app` 并刷新缓存；`~/.config/space-viewer/config.json` 会保留，如需彻底清理可手动删除。
