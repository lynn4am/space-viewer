# AGENTS.md

Engineering guidelines and macOS Quick Look architecture notes for `space-viewer` (SpaceViewer).

## Product Scope & Design Principles

SpaceViewer is a lightweight, native macOS Quick Look Preview Extension suite focused on fast, bounded previews of `.jsonl`, Markdown (`.md`), and archive (`.zip`, `.7z`, `.tar`, `.tar.gz`, `.tar.bz2`, `.tar.xz`) files.

Keep these core product invariants intact when making changes:

1. **Apple-native minimalism**
   - Preview output uses monochrome Apple system text colors (`#111111` light / `#f5f5f7` dark with `-webkit-font-smoothing: antialiased`) on clean system backgrounds—no top summary toolbar, no colored badges, and no multi-color IDE syntax highlighting—with dynamic content-hugging `QLPreviewReply.contentSize` (`PreviewSizeEstimator`).
   - Only show subtle secondary-gray English footnotes/notices when a file is actually truncated, originates from an archive/stream, or falls back from malformed input.
   - Keep the SwiftUI host settings window compact and uncluttered: expose only the per-format preview toggles (`.jsonl`, `.md`, archive), `max_lines`, `max_size_kb`, and reset-to-defaults. Keep internal safety defaults (4-space indentation, `128 KB` single-line cap, `13 px` base font sizing yielding `12 px` JSONL / `11 px` CSV, `50` CSV max columns / `200`-char cell truncation, `1000` archive entry cap, `16 MB` / `0.8 s` compressed archive scan budget) out of the UI unless explicitly requested.
2. **Never hijack default file associations**
   - `Resources/App/Info.plist` must **not** declare `CFBundleDocumentTypes` claiming Editor/Viewer roles for `.jsonl` or `.md`.
   - Preserve any pre-existing user default open-with app for `.jsonl` (e.g. Sublime Text) across dynamic → declared UTI registration (handled in `scripts/install.sh`).
   - Do **not** declare a custom UTI for Markdown; bind `MarkdownPreview.appex` directly to macOS's built-in `net.daringfireball.markdown` (plus common aliases `public.markdown`, `net.ia.markdown`, `io.typora.markdown`).
3. **Bounded head-only I/O (Quick Look OOM safety)**
   - macOS Quick Look extensions run under strict memory budgets (~100 MB Jetsam ceiling). Never load whole files into memory.
   - Always stream sequentially via `FileHandle`: `StreamReader.readHeadLines` for `.jsonl` (bounded by `max_lines`, `max_size_kb`, and `maxLineBytes`), `StreamReader.readHeadText` for `.md` (bounded by `max_size_kb`, preserving blank lines and backing up to a safe newline boundary), and `ArchiveReader.load` for archives (via system `/usr/lib/libarchive.2.dylib` with custom bounded `read`/`seek`/`skip` callbacks capping entry count, scanned compressed bytes, and wall-clock scan duration), trimming incomplete trailing UTF-8 bytes on cut boundaries.
4. **Pure Swift, zero third-party dependencies, no Xcode IDE required**
   - Must build and test cleanly using only Apple Command Line Tools (`swift`, `swiftc`, `codesign`, `pluginkit`).

## Repository Structure

```text
space-viewer/
├── Package.swift                                  # SpaceViewerCore, SpaceViewerAppCore, SpaceViewerApp, SpaceViewerTests
├── Sources/
│   ├── SpaceViewerCore/                           # Extension-safe pure-Swift library (no Process / AppKit)
│   │   ├── Config.swift                           # ~/.config/space-viewer/config.json model & real-home loader
│   │   ├── StreamReader.swift                     # Bounded FileHandle line/text readers + UTF-8 tail sanitizer
│   │   ├── JSONLFormatter.swift                   # Single-pass JSON formatter (preserves key order & numbers)
│   │   ├── CSVParser.swift                        # Bounded RFC 4180 CSV/TSV parser with UTF-8 BOM / GB18030 fallback (for compressed archives)
│   │   ├── MarkdownFormatter.swift                # Foundation AttributedString AST -> semantic HTML + frontmatter & placeholders
│   │   ├── ArchiveReader.swift                    # System libarchive.2.dylib bounded reader, GBK fallback, noise filter, tree builder & single-file JSONL/CSV direct preview
│   │   ├── PreviewSizeEstimator.swift             # Shared dynamic content-hugging window size estimator (JSONL, Markdown, Archive & CSV)
│   │   └── HTMLRenderer.swift                     # Monochrome Apple-style light/dark HTML generator (JSONL, Markdown, Archive & Archive CSV)
│   ├── JSONLPreviewExtension/
│   │   └── PreviewProvider.swift                  # Sandboxed QLPreviewProvider for .jsonl (.appex entry point)
│   ├── MarkdownPreviewExtension/
│   │   └── PreviewProvider.swift                  # Sandboxed QLPreviewProvider for .md (.appex entry point)
│   ├── ArchivePreviewExtension/
│   │   └── PreviewProvider.swift                  # Sandboxed QLPreviewProvider for .zip/.7z/.tar* (.appex entry point)
│   ├── SpaceViewerApp/
│   │   ├── SpaceViewerApp.swift                   # Minimal SwiftUI settings window (SpaceViewerAppCore)
│   │   └── PluginManager.swift                    # Async pluginkit / qlmanage orchestration (host app only)
│   └── SpaceViewerAppMain/
│       └── main.swift                             # Host app executable entry point
├── Resources/
│   ├── App/
│   │   ├── Info.plist                             # Host app bundle + com.spaceviewer.jsonl UTI declaration
│   │   └── AppIcon.icns                           # 1024x1024 macOS app icon
│   ├── JSONLPreview/
│   │   ├── Info.plist                             # com.apple.quicklook.preview (QLIsDataBasedPreview = true)
│   │   └── Entitlements.plist                     # App Sandbox + /.config/space-viewer/ read-only exception
│   ├── MarkdownPreview/
│   │   ├── Info.plist                             # com.apple.quicklook.preview for net.daringfireball.markdown
│   │   └── Entitlements.plist                     # App Sandbox + /.config/space-viewer/ read-only exception
│   └── ArchivePreview/
│       ├── Info.plist                             # com.apple.quicklook.preview for zip/7z/tar/tar.{gz,bz2,xz}
│       └── Entitlements.plist                     # App Sandbox + /.config/space-viewer/ read-only exception
├── Tests/
│   └── SpaceViewerTests/main.swift                # Standalone Swift test executable (CommandLineTools-safe)
└── scripts/
    ├── build.sh                                   # Builds SpaceViewer.app + all three .appex bundles + inside-out ad-hoc signs
    ├── install.sh                                 # Installs to /Applications, registers pluginkit, preserves .jsonl handler
    └── uninstall.sh                               # Unregisters extensions and removes /Applications/SpaceViewer.app
```

## Build, Test, and Debug Commands

```bash
# Run unit tests (do NOT use `swift test` on CLT-only machines; XCTest/TestingMacros require Xcode.app)
swift run SpaceViewerTests

# Build release bundle into ./build/SpaceViewer.app
./scripts/build.sh

# Build, install to /Applications/SpaceViewer.app, register extensions, preserve .jsonl default app
./scripts/install.sh

# Clean uninstall
./scripts/uninstall.sh
```

### Quick Look Diagnostics

```bash
# Check extension registration and enabled state ('+' = enabled, '-' = disabled)
pluginkit -m -v -i com.spaceviewer.app.jsonl-preview
pluginkit -m -v -i com.spaceviewer.app.markdown-preview
pluginkit -m -v -i com.spaceviewer.app.archive-preview

# Refresh Quick Look daemon & cache
qlmanage -r && qlmanage -r cache

# Inspect live extension logs (use /usr/bin/log explicitly; zsh has a builtin `log`)
/usr/bin/log show --last 30s --predicate 'subsystem BEGINSWITH "com.spaceviewer.app"' --style compact

# Preview a file via CLI
qlmanage -p /path/to/file.jsonl
qlmanage -p /path/to/README.md
qlmanage -p /path/to/archive.zip
```

## Critical macOS Implementation Gotchas

1. **Extension-safe separation (`SpaceViewerCore` vs `SpaceViewerApp`)**
   - All three extensions (`JSONLPreview.appex`, `MarkdownPreview.appex`, and `ArchivePreview.appex`) are compiled with `-application-extension -Xlinker -e -Xlinker _NSExtensionMain`.
   - Keep `Process` (`pluginkit`/`qlmanage`) and `NSApplication` UI code strictly inside `Sources/SpaceViewerApp/`. Do not import `AppKit` or use `Process` inside `Sources/SpaceViewerCore/`.
2. **Reading `~/.config/space-viewer/config.json` inside App Sandbox**
   - Inside a sandboxed `.appex`, `NSHomeDirectory()` points to `~/Library/Containers/<bundle-id>/Data`, not `/Users/<user>`.
   - `ConfigStore.realHomeDirectory()` uses POSIX `getpwuid(getuid())` paired with the `com.apple.security.temporary-exception.files.home-relative-path.read-only` entitlement (`/.config/space-viewer/`).
3. **Preserving original `.jsonl` default open-with app**
   - Before SpaceViewer is installed, `.jsonl` typically has a dynamic UTI (`dyn.*`) and any user-chosen editor (e.g. Sublime Text) is stored as an extension-level `handlerpref`.
   - Once `com.spaceviewer.jsonl` is declared, Launch Services stops consulting the extension-only `handlerpref` and looks up `com.spaceviewer.jsonl` instead. `scripts/install.sh` reads the prior `handlerpref` from `lsregister -dump` and mirrors it onto `com.spaceviewer.jsonl` via `NSWorkspace.shared.setDefaultApplication`.
4. **Ad-hoc code signing order**
   - Always sign nested bundles **inside-out**: sign `JSONLPreview.appex`, `MarkdownPreview.appex`, and `ArchivePreview.appex` (each with its `Entitlements.plist`) first, then sign the outer `SpaceViewer.app`, then verify with `codesign -vv --deep --strict`.
   - Unregister old extensions (`pluginkit -r`) before overwriting `/Applications/SpaceViewer.app` so `pkd` does not retain stale UUIDs.
5. **Custom JSON formatter vs `JSONSerialization`**
   - `JSONLFormatter.swift` intentionally implements a single-pass recursive-descent formatter rather than using `JSONSerialization`, because `NSDictionary` scrambles key order, `JSONSerialization` can alter large 64-bit integers/floats, and we want `/` unescaped plus readable Chinese/emoji decoded from `\uXXXX` (including UTF-16 surrogate pairs).
6. **Markdown parsing with `Foundation.AttributedString` (Data-based Quick Look)**
   - Quick Look Data-based HTML (`QLIsDataBasedPreview = true`) disables JavaScript and restricts sandbox file access to the single `.md` file itself (sibling local images cannot be loaded).
   - `MarkdownFormatter.swift` parses via macOS `Foundation`'s built-in `AttributedString(markdown:options: .init(interpretedSyntax: .full))` and reconstructs a `PresentationIntent` block tree to emit clean HTML without third-party dependencies.
   - Key edge cases handled explicitly: extracting leading YAML frontmatter before parsing (so `---` isn't misread as `<hr>` + Setext `<h2>`), padding omitted empty GFM table cells by `columnIndex`, stripping `\u{FFFC}` from empty-alt images, closing unclosed fenced code blocks when truncated by `max_size_kb`, and degrading sandbox-inaccessible local/remote images into monochrome placeholder cards (`.img-card` / `.img-chip`) while rendering `data:image/...` URIs directly.
7. **Archive preview with system `libarchive.2.dylib`**
   - `ArchiveReader.swift` dynamically loads `/usr/lib/libarchive.2.dylib` via `dlopen`/`dlsym` (present in the macOS dyld shared cache and sandbox-safe), avoiding any C bridging headers, linker flags, or third-party dependencies.
   - Uses custom `read`/`seek`/`skip` callbacks so seekable archives (`.zip`, `.7z`, `.tar`) jump over payloads in O(1), while sequential compressed tar streams (`.tar.gz`, `.tar.bz2`, `.tar.xz`) strictly honor `maxEntries`, `maxScanBytes`, and wall-clock scan duration budgets.
   - Decodes non-UTF-8 legacy Windows filenames via raw `archive_entry_pathname` bytes with `UTF-8 -> GB18030 -> Big5 -> Shift-JIS -> ISO-8859-1` fallback, filters Finder noise (`__MACOSX/`, `.DS_Store`, `._*`), propagates muted gray styling bottom-up to folders whose contents are all encrypted, and routes both single-file compressed streams (`.jsonl.{gz,bz2,xz}`, `.csv.{gz,bz2,xz}`, `.tsv.{gz,bz2,xz}`) and single-effective-file unencrypted archives (e.g. `data.jsonl.zip`, `report.csv.zip`, including single wrapper folders) straight into bounded `JSONLFormatter` / `CSVParser` previews (falling back to the tree view if extraction fails or multiple files exist).
8. **Future format additions**
   - Give each format family its own thin `.appex` inside `SpaceViewer.app/Contents/PlugIns/` so toggling a format off via `pluginkit -e ignore` cleanly restores macOS native preview behavior.
   - Note that Apple's SIP-protected `/System/Library/QuickLook/Office.qlgenerator` takes hard precedence over third-party `.appex` extensions for `public.comma-separated-values-text` (`.csv`) on macOS 15+/27+.
