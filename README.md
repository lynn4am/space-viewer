# SpaceViewer

English | [简体中文](docs/README-zh.md)

A minimal, native macOS Quick Look extension suite for instant previews of `.jsonl`, Markdown (`.md`), and archive (`.zip`, `.7z`, `.tar`, `.tar.gz`, `.tar.bz2`, `.tar.xz`) files.

Select any `.jsonl`, `.md`, or supported archive in Finder and press **Space** to view cleanly rendered output in native Apple typography—without waiting for huge files to load and without changing your default Open With app (such as Sublime Text or Typora).

## Features

* **Bounded head-only streaming**: Reads only the beginning of a file, capped by `max_size_kb` (plus `max_lines` for `.jsonl` and compressed `.csv`/`.tsv`, and a built-in per-line safety limit for `.jsonl`), so huge files open instantaneously without triggering Quick Look memory limits.
* **Clean `.jsonl` formatting**: Pretty-printed with 4-space indentation, original key order preserved, Unicode escapes (`\uXXXX` including CJK and emoji) decoded naturally, and `/` left unescaped. Malformed or truncated lines degrade gracefully with subtle footnotes.
* **Editorial Markdown rendering**: Pure-Swift CommonMark + GFM rendering powered by macOS `Foundation` (`AttributedString` AST → semantic HTML) with YAML frontmatter cards, aligned GFM tables, monochrome task lists, GitHub/Obsidian callouts, quiet fenced code language labels, and graceful monochrome placeholder cards for sandboxed local/remote images (while inline `data:image/...` URIs render directly).
* **Minimalist archive tree & direct `.jsonl`/`.csv` archive preview**: Powered by macOS's built-in `libarchive.2.dylib` with zero third-party dependencies. Supports `.zip`, `.7z`, `.tar`, `.tar.gz`/`.tgz`, `.tar.bz2`/`.tbz2`, and `.tar.xz`/`.txz` via a clean monochrome `<details>` static HTML directory tree with hairline guides, automatic Windows Chinese (GB18030) filename fallback, Finder noise filtering (`__MACOSX/`, `.DS_Store`, `._*`), muted gray rendering for encrypted items, and bounded compressed-stream scanning. When an unencrypted archive (after filtering Finder noise) contains a single `.jsonl`, `.csv`, or `.tsv` file (e.g. `data.jsonl.zip`, `report.csv.zip`, or single-file `.jsonl.gz` / `.csv.gz` streams), SpaceViewer stream-extracts only its head and renders the formatted JSONL or monochrome CSV table directly.
* **Apple-native minimalism & dynamic window sizing**: Monochrome Apple system typography (`#111111` light / `#f5f5f7` dark, antialiased) that adapts automatically to Light and Dark Mode—no top toolbar, no colored badges, no IDE rainbow clutter, understated English footnotes only when truncated or falling back, and content-hugging Quick Look window dimensions that minimize wasted horizontal space while opening tall for long files.
* **Preserves existing file associations**: Never hijacks `.jsonl`, `.md`, or archive default open-with apps or file icons—your existing editor and archiver bindings stay intact.
* **Independent per-format toggles**: Open `/Applications/SpaceViewer.app` to toggle `.jsonl`, `.md`, and archive previews independently and adjust `max_lines` and `max_size_kb`. Disabling a format cleanly restores macOS's native Quick Look behavior.
* **Pure Swift, zero Xcode IDE required**: No third-party dependencies. Builds, ad-hoc signs, and installs cleanly using only Apple Command Line Tools.

## Requirements

* macOS 13.0+ (tested on Apple Silicon / macOS 27)
* Apple Command Line Tools (`xcode-select --install`)

## Quick Install

```bash
git clone https://github.com/lynn4am/space-viewer.git
cd space-viewer
chmod +x scripts/*.sh
./scripts/install.sh
```

After installation:
1. Select any `.jsonl`, `.md`, or archive (`.zip`, `.7z`, `.tar`, `.tar.gz`, etc.) file in Finder and press **Space** to preview.
2. Open `/Applications/SpaceViewer.app` to toggle each preview extension or adjust limits.

## Configuration

Settings are stored in `~/.config/space-viewer/config.json` (synced live with the settings window; manual edits also take effect on the next preview):

```json
{
  "max_lines": 100,
  "max_size_kb": 512
}
```

* `max_lines`: Maximum number of `.jsonl` records or compressed `.csv`/`.tsv` rows to preview (default `100`, range `1–10000`).
* `max_size_kb`: Maximum bytes to read from the head of a `.jsonl`, `.md`, or compressed `.jsonl`/`.csv`/`.tsv` preview in KB (default `512`, range `4–16384`). Hand-edited configs also accept `"max_size": "256KB"`, `"1MB"`, or an integer byte count.

## Project Structure

```text
space-viewer/
├── Package.swift                                  # SwiftPM targets (SpaceViewerCore, SpaceViewerAppCore, SpaceViewerApp, SpaceViewerTests)
├── Sources/
│   ├── SpaceViewerCore/                           # Shared extension-safe core (config, streaming reader, JSONL / CSV / Markdown / Archive formatters, dynamic size estimator, HTML renderer)
│   ├── JSONLPreviewExtension/                     # Sandboxed QLPreviewProvider for .jsonl (.appex)
│   ├── MarkdownPreviewExtension/                  # Sandboxed QLPreviewProvider for .md (.appex)
│   ├── ArchivePreviewExtension/                   # Sandboxed QLPreviewProvider for .zip/.7z/.tar* (.appex)
│   ├── SpaceViewerApp/                            # Minimal SwiftUI settings app & async pluginkit manager (SpaceViewerAppCore)
│   └── SpaceViewerAppMain/                        # Host app executable entry point
├── Resources/
│   ├── App/                                       # Host app Info.plist and AppIcon.icns
│   ├── JSONLPreview/                              # JSONL extension Info.plist and sandbox Entitlements.plist
│   ├── MarkdownPreview/                           # Markdown extension Info.plist and sandbox Entitlements.plist
│   └── ArchivePreview/                            # Archive extension Info.plist and sandbox Entitlements.plist
├── Tests/SpaceViewerTests/                        # Standalone unit test suite (CommandLineTools-safe)
├── scripts/                                       # build.sh, install.sh, uninstall.sh
└── docs/
    └── README-zh.md                               # Chinese documentation
```

## Development & Diagnostics

```bash
# Run unit tests
swift run SpaceViewerTests

# Build release app bundle into ./build/SpaceViewer.app
./scripts/build.sh

# Check extension registration and enabled state ('+' = enabled, '-' = disabled)
pluginkit -m -v -i com.spaceviewer.app.jsonl-preview
pluginkit -m -v -i com.spaceviewer.app.markdown-preview
pluginkit -m -v -i com.spaceviewer.app.archive-preview

# Refresh Quick Look daemon and cache
qlmanage -r && qlmanage -r cache

# Preview via CLI and inspect extension logs
qlmanage -p /path/to/sample.jsonl
qlmanage -p /path/to/README.md
qlmanage -p /path/to/archive.zip
/usr/bin/log show --last 30s --predicate 'subsystem BEGINSWITH "com.spaceviewer.app"' --style compact
```

## Uninstall

```bash
./scripts/uninstall.sh
```

This disables and unregisters all SpaceViewer Quick Look extensions, removes `/Applications/SpaceViewer.app`, and resets the Quick Look cache. Your config file at `~/.config/space-viewer/config.json` is left untouched (remove it manually if desired).
