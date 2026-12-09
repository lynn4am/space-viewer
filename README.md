# SpaceViewer

English | [简体中文](docs/README-zh.md)

A minimal, native macOS Quick Look extension for instant, head-only previews of large `.jsonl` files.

Select any `.jsonl` file in Finder and press **Space** to view cleanly formatted records in native Apple typography—without waiting for huge files to load and without changing your default Open With app (such as Sublime Text).

## Features

* **Bounded head-only streaming**: Reads only the beginning of a file, capped by both `max_lines` and `max_size_kb` (plus a built-in per-line safety limit), so multi-GB `.jsonl` files open instantaneously without triggering Quick Look memory limits.
* **Apple-native minimalism**: Pretty-printed with 4-space indentation, original key order preserved, Unicode escapes (`\uXXXX` including CJK and emoji) decoded naturally, `/` left unescaped, and monochrome Apple system text colors that adapt automatically to Light and Dark Mode. Malformed or truncated lines degrade gracefully with subtle footnotes.
* **Preserves existing file associations**: Never hijacks `.jsonl` default open-with apps or file icons—your existing editor binding (e.g. Sublime Text) stays intact.
* **Minimal settings window**: Open `/Applications/SpaceViewer.app` to toggle `.jsonl` Quick Look previews on or off and adjust `max_lines` and `max_size_kb`. Changes take effect on the very next Spacebar preview.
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
1. Select any `.jsonl` file in Finder and press **Space** to preview.
2. Open `/Applications/SpaceViewer.app` to toggle the preview extension or adjust limits.

## Configuration

Settings are stored in `~/.config/space-viewer/config.json` (synced live with the settings window; manual edits also take effect on the next preview):

```json
{
  "max_lines": 100,
  "max_size_kb": 512
}
```

* `max_lines`: Maximum number of JSONL records to preview (default `100`, range `1–10000`).
* `max_size_kb`: Maximum bytes to read from the head of the file in KB (default `512`, range `4–16384`). Hand-edited configs also accept `"max_size": "256KB"`, `"1MB"`, or an integer byte count.

## Project Structure

```text
space-viewer/
├── Package.swift                                  # SwiftPM targets (SpaceViewerCore, SpaceViewerApp, SpaceViewerTests)
├── Sources/
│   ├── SpaceViewerCore/                           # Shared extension-safe core (config, streaming reader, JSONL formatter, HTML renderer)
│   ├── JSONLPreviewExtension/                     # Sandboxed QLPreviewProvider (.appex)
│   └── SpaceViewerApp/                            # Minimal SwiftUI settings app & pluginkit manager
├── Resources/
│   ├── App/                                       # Host app Info.plist and AppIcon.icns
│   └── JSONLPreview/                              # Extension Info.plist and sandbox Entitlements.plist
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

# Refresh Quick Look daemon and cache
qlmanage -r && qlmanage -r cache

# Preview via CLI and inspect extension logs
qlmanage -p /path/to/sample.jsonl
/usr/bin/log show --last 30s --predicate 'subsystem BEGINSWITH "com.spaceviewer.app"' --style compact
```

## Uninstall

```bash
./scripts/uninstall.sh
```

This disables and unregisters the Quick Look extension, removes `/Applications/SpaceViewer.app`, and resets the Quick Look cache. Your config file at `~/.config/space-viewer/config.json` is left untouched (remove it manually if desired).
