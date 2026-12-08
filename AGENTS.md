# AGENTS.md

Engineering guidelines and macOS Quick Look architecture notes for `space-viewer` (SpaceViewer).

## Product Scope & Design Principles

SpaceViewer is a lightweight, native macOS Quick Look Preview Extension focused exclusively on fast, head-only previews of large `.jsonl` files.

Keep these core product invariants intact when making changes:

1. **Apple-native minimalism**
   - Preview output uses monochrome Apple system text colors (`#1d1d1f` light / `#f5f5f7` dark) on clean system backgrounds—no top summary toolbar, no colored badges, and no multi-color IDE syntax highlighting.
   - Only show subtle secondary-gray footnotes when a file is actually truncated or a line is malformed JSON.
   - Keep the SwiftUI host settings window compact and uncluttered: expose only the `.jsonl` preview toggle, `max_lines`, `max_size_kb`, and reset-to-defaults. Keep internal safety defaults (4-space indentation, `128 KB` single-line cap, `13 px` font) out of the UI unless explicitly requested.
2. **Never hijack default file associations**
   - `Resources/App/Info.plist` must **not** declare `CFBundleDocumentTypes` claiming Editor/Viewer roles for `.jsonl`.
   - Preserve any pre-existing user default open-with app (e.g. Sublime Text) across dynamic → declared UTI registration (handled in `scripts/install.sh`).
3. **Bounded head-only I/O (Quick Look OOM safety)**
   - macOS Quick Look extensions run under strict memory budgets (~100 MB Jetsam ceiling). Never load whole files into memory.
   - Always stream sequentially via `FileHandle` bounded by `max_lines`, `max_size_kb`, and per-line `maxLineBytes`, trimming incomplete trailing UTF-8 bytes on cut boundaries.
4. **Pure Swift, zero third-party dependencies, no Xcode IDE required**
   - Must build and test cleanly using only Apple Command Line Tools (`swift`, `swiftc`, `codesign`, `pluginkit`).

## Repository Structure

```text
space-viewer/
├── Package.swift                                  # SpaceViewerCore, SpaceViewerApp, SpaceViewerTests
├── Sources/
│   ├── SpaceViewerCore/                           # Extension-safe pure-Swift library (no Process / AppKit)
│   │   ├── Config.swift                           # ~/.config/space-viewer/config.json model & real-home loader
│   │   ├── StreamReader.swift                     # Bounded FileHandle line reader + UTF-8 tail sanitizer
│   │   ├── JSONLFormatter.swift                   # Single-pass JSON formatter (preserves key order & numbers)
│   │   └── HTMLRenderer.swift                     # Monochrome Apple-style light/dark HTML generator
│   ├── JSONLPreviewExtension/
│   │   └── PreviewProvider.swift                  # Sandboxed QLPreviewProvider (.appex entry point)
│   └── SpaceViewerApp/
│       ├── SpaceViewerApp.swift                   # Minimal SwiftUI settings window
│       └── PluginManager.swift                    # pluginkit / qlmanage orchestration (host app only)
├── Resources/
│   ├── App/
│   │   ├── Info.plist                             # Host app bundle + com.spaceviewer.jsonl UTI declaration
│   │   └── AppIcon.icns                           # 1024x1024 macOS app icon
│   └── JSONLPreview/
│       ├── Info.plist                             # com.apple.quicklook.preview (QLIsDataBasedPreview = true)
│       └── Entitlements.plist                     # App Sandbox + /.config/space-viewer/ read-only exception
├── Tests/
│   └── SpaceViewerTests/main.swift                # Standalone Swift test executable (CommandLineTools-safe)
└── scripts/
    ├── build.sh                                   # Builds SpaceViewer.app + JSONLPreview.appex + ad-hoc signs
    ├── install.sh                                 # Installs to /Applications, registers pluginkit, preserves handler
    └── uninstall.sh                               # Unregisters extension and removes /Applications/SpaceViewer.app
```

## Build, Test, and Debug Commands

```bash
# Run unit tests (do NOT use `swift test` on CLT-only machines; XCTest/TestingMacros require Xcode.app)
swift run SpaceViewerTests

# Build release bundle into ./build/SpaceViewer.app
./scripts/build.sh

# Build, install to /Applications/SpaceViewer.app, register extension, preserve .jsonl default app
./scripts/install.sh

# Clean uninstall
./scripts/uninstall.sh
```

### Quick Look Diagnostics

```bash
# Check extension registration and enabled state ('+' = enabled, '-' = disabled)
pluginkit -m -v -i com.spaceviewer.app.jsonl-preview

# Refresh Quick Look daemon & cache
qlmanage -r && qlmanage -r cache

# Inspect live extension logs (use /usr/bin/log explicitly; zsh has a builtin `log`)
/usr/bin/log show --last 30s --predicate 'subsystem BEGINSWITH "com.spaceviewer.app"' --style compact

# Preview a file via CLI
qlmanage -p /path/to/file.jsonl
```

## Critical macOS Implementation Gotchas

1. **Extension-safe separation (`SpaceViewerCore` vs `SpaceViewerApp`)**
   - `JSONLPreview.appex` is compiled with `-application-extension -Xlinker -e -Xlinker _NSExtensionMain`.
   - Keep `Process` (`pluginkit`/`qlmanage`) and `NSApplication` UI code strictly inside `Sources/SpaceViewerApp/`. Do not import `AppKit` or use `Process` inside `Sources/SpaceViewerCore/`.
2. **Reading `~/.config/space-viewer/config.json` inside App Sandbox**
   - Inside a sandboxed `.appex`, `NSHomeDirectory()` points to `~/Library/Containers/<bundle-id>/Data`, not `/Users/<user>`.
   - `ConfigStore.realHomeDirectory()` uses POSIX `getpwuid(getuid())` paired with the `com.apple.security.temporary-exception.files.home-relative-path.read-only` entitlement (`/.config/space-viewer/`).
3. **Preserving original `.jsonl` default open-with app**
   - Before SpaceViewer is installed, `.jsonl` typically has a dynamic UTI (`dyn.*`) and any user-chosen editor (e.g. Sublime Text) is stored as an extension-level `handlerpref`.
   - Once `com.spaceviewer.jsonl` is declared, Launch Services stops consulting the extension-only `handlerpref` and looks up `com.spaceviewer.jsonl` instead. `scripts/install.sh` reads the prior `handlerpref` from `lsregister -dump` and mirrors it onto `com.spaceviewer.jsonl` via `NSWorkspace.shared.setDefaultApplication`.
4. **Ad-hoc code signing order**
   - Always sign nested bundles **inside-out**: sign `JSONLPreview.appex` (with `Entitlements.plist`) first, then sign the outer `SpaceViewer.app`, then verify with `codesign -vv --deep --strict`.
   - Unregister old extensions (`pluginkit -r`) before overwriting `/Applications/SpaceViewer.app` so `pkd` does not retain stale UUIDs.
5. **Custom JSON formatter vs `JSONSerialization`**
   - `JSONLFormatter.swift` intentionally implements a single-pass recursive-descent formatter rather than using `JSONSerialization`, because `NSDictionary` scrambles key order, `JSONSerialization` can alter large 64-bit integers/floats, and we want `/` unescaped plus readable Chinese/emoji decoded from `\uXXXX` (including UTF-16 surrogate pairs).
6. **Future format additions**
   - If supporting additional formats later, give each format family its own thin `.appex` inside `SpaceViewer.app/Contents/PlugIns/` so toggling a format off via `pluginkit -e ignore` cleanly restores macOS native preview behavior.
   - Note that Apple's SIP-protected `/System/Library/QuickLook/Office.qlgenerator` takes hard precedence over third-party `.appex` extensions for `public.comma-separated-values-text` (`.csv`) on macOS 15+/27+.
