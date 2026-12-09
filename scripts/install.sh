#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_APP="$ROOT_DIR/build/SpaceViewer.app"
DEST_APP="/Applications/SpaceViewer.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# Capture any pre-existing user handler for .jsonl (extension-level preference) before registering UTI
EXISTING_JSONL_BUNDLE_ID="$(
  "$LSREGISTER" -dump 2>/dev/null | awk '
    /^handlerpref id:[[:space:]]+jsonl[[:space:]]/ { in_block=1; next }
    in_block && /^----/ { in_block=0 }
    in_block && /^all roles:/ {
      sub(/^all roles:[[:space:]]+/, "");
      sub(/[[:space:]]*$/, "");
      print;
      exit
    }
  ' || true
)"

"$ROOT_DIR/scripts/build.sh"

echo "==> Unregistering previous extensions (if any)..."
pluginkit -e ignore -i com.spaceviewer.app.csv-preview >/dev/null 2>&1 || true
if [[ -d "$DEST_APP/Contents/PlugIns/CSVPreview.appex" ]]; then
  pluginkit -r "$DEST_APP/Contents/PlugIns/CSVPreview.appex" >/dev/null 2>&1 || true
fi
if [[ -d "$DEST_APP/Contents/PlugIns/JSONLPreview.appex" ]]; then
  pluginkit -r "$DEST_APP/Contents/PlugIns/JSONLPreview.appex" >/dev/null 2>&1 || true
fi
if [[ -d "$DEST_APP/Contents/PlugIns/MarkdownPreview.appex" ]]; then
  pluginkit -r "$DEST_APP/Contents/PlugIns/MarkdownPreview.appex" >/dev/null 2>&1 || true
fi
if [[ -d "$DEST_APP/Contents/PlugIns/ArchivePreview.appex" ]]; then
  pluginkit -r "$DEST_APP/Contents/PlugIns/ArchivePreview.appex" >/dev/null 2>&1 || true
fi

echo "==> Installing to $DEST_APP..."
rm -rf "$DEST_APP"
cp -R "$BUILD_APP" "$DEST_APP"
xattr -d -r com.apple.quarantine "$DEST_APP" >/dev/null 2>&1 || true

echo "==> Creating default config if missing..."
CONFIG_DIR="$HOME/.config/space-viewer"
CONFIG_FILE="$CONFIG_DIR/config.json"
mkdir -p "$CONFIG_DIR"
if [[ ! -f "$CONFIG_FILE" ]]; then
  cat << 'EOF' > "$CONFIG_FILE"
{
  "max_lines": 100,
  "max_size_kb": 512
}
EOF
fi

echo "==> Registering LaunchServices & Quick Look extensions..."
"$LSREGISTER" -f "$DEST_APP"
pluginkit -a "$DEST_APP/Contents/PlugIns/JSONLPreview.appex"
pluginkit -e use -i com.spaceviewer.app.jsonl-preview
pluginkit -a "$DEST_APP/Contents/PlugIns/MarkdownPreview.appex"
pluginkit -e use -i com.spaceviewer.app.markdown-preview
pluginkit -a "$DEST_APP/Contents/PlugIns/ArchivePreview.appex"
pluginkit -e use -i com.spaceviewer.app.archive-preview

# Preserve the user's pre-existing default open-with app for .jsonl
if [[ -n "$EXISTING_JSONL_BUNDLE_ID" ]]; then
  echo "==> Preserving existing .jsonl default app ($EXISTING_JSONL_BUNDLE_ID)..."
  swift -e '
import AppKit
import Foundation
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 2 else { exit(0) }
let bundleID = args[1]
guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
      let ut = UTType("com.spaceviewer.jsonl") else {
    exit(0)
}
let sem = DispatchSemaphore(value: 0)
NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: ut) { error in
    if let error {
        fputs("Warning: could not mirror .jsonl handler: \(error.localizedDescription)\n", stderr)
    }
    sem.signal()
}
_ = sem.wait(timeout: .now() + 5)
' "$EXISTING_JSONL_BUNDLE_ID"
fi

echo "==> Refreshing Quick Look cache..."
qlmanage -r >/dev/null 2>&1 || true
qlmanage -r cache >/dev/null 2>&1 || true

echo ""
echo "==> Installed extensions:"
pluginkit -m -v -i com.spaceviewer.app.jsonl-preview
pluginkit -m -v -i com.spaceviewer.app.markdown-preview
pluginkit -m -v -i com.spaceviewer.app.archive-preview
echo ""
echo "Done! Press Space on any .jsonl, .md, or archive (.zip/.7z/.tar) file in Finder to preview,"
echo "or open /Applications/SpaceViewer.app to configure preview extensions and limits."
