# SpaceViewer

[English](../README.md) | 简体中文

极简的 macOS 原生 Quick Look（空格预览）插件，专为大体积 `.jsonl` 文件设计。

在 Finder 中选中 `.jsonl` 按空格，即可瞬间以 Apple 原生风格查看文件头部的格式化内容，不再只看到一个空白图标，同时完全保留你原有的默认打开方式（如 Sublime Text）。

## 核心特性

* **流式头部读取**：仅按字节流读取文件开头，受 `max_lines`（最大预览行数）与 `max_size_kb`（最大读取大小）双重限制，内置单行字节保护，几百 MB / GB 级大文件也能秒开不卡顿。
* **Apple 原生纯净风格**：逐条 4 空格缩进、完整保留原始字段顺序、中文及 Emoji 原样展示（自动解码 `\uXXXX`、不转义 `/`）、统一 Apple 默认字体颜色并自动适配系统深/浅色模式；遇到坏行或截断时优雅降级提示。
* **不更改原有打开方式**：不抢占文件关联，安装时自动保留系统里原有的 `.jsonl` 默认打开应用与图标。
* **极简设置界面**：打开 `/Applications/SpaceViewer.app` 可一键开关预览托管、调整 `max_lines` 和 `max_size_kb`，修改后下次按空格立即生效。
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
1. 在 Finder 中选中任意 `.jsonl` 文件，按 **空格键** 即可预览。
2. 打开 `/Applications/SpaceViewer.app` 可切换预览托管开关或修改限制参数。

## 配置文件

配置文件路径：`~/.config/space-viewer/config.json`（与设置界面实时同步，修改后下次按空格立即生效）：

```json
{
  "max_lines": 100,
  "max_size_kb": 512
}
```

* `max_lines`：最多预览的记录条数（默认 `100`，范围 `1 ~ 10000`）。
* `max_size_kb`：最多从文件头读取的字节大小，单位 KB（默认 `512`，范围 `4 ~ 16384`）。手动编辑配置时也兼容 `"max_size": "256KB"` / `"1MB"` 或字节整数写法。

## 项目结构

```text
space-viewer/
├── Package.swift                                  # SwiftPM 工程定义
├── Sources/
│   ├── SpaceViewerCore/                           # 共享核心库（配置、流式读取、JSONL 格式化、HTML 渲染）
│   ├── JSONLPreviewExtension/                     # 沙盒化的 Quick Look Preview Extension (.appex)
│   └── SpaceViewerApp/                            # 极简 SwiftUI 设置宿主应用 + pluginkit 开关管理
├── Resources/
│   ├── App/                                       # 宿主 App Info.plist 与 AppIcon.icns
│   └── JSONLPreview/                              # 扩展 Info.plist 与沙盒 Entitlements.plist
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

# 手动刷新 Quick Look 缓存
qlmanage -r && qlmanage -r cache

# 命令行测试预览并查看扩展日志
qlmanage -p /path/to/sample.jsonl
/usr/bin/log show --last 30s --predicate 'subsystem BEGINSWITH "com.spaceviewer.app"' --style compact
```

## 卸载

```bash
./scripts/uninstall.sh
```

卸载会停用并注销 Quick Look 扩展、删除 `/Applications/SpaceViewer.app` 并刷新缓存；`~/.config/space-viewer/config.json` 会保留，如需彻底清理可手动删除。
