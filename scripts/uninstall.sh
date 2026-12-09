#!/usr/bin/env bash
set -euo pipefail

DEST_APP="/Applications/SpaceViewer.app"

echo "==> Disabling and unregistering SpaceViewer Quick Look extensions..."
pluginkit -e ignore -i com.spaceviewer.app.jsonl-preview >/dev/null 2>&1 || true
pluginkit -e ignore -i com.spaceviewer.app.markdown-preview >/dev/null 2>&1 || true
pluginkit -e ignore -i com.spaceviewer.app.archive-preview >/dev/null 2>&1 || true
pluginkit -e ignore -i com.spaceviewer.app.csv-preview >/dev/null 2>&1 || true

if [[ -d "$DEST_APP/Contents/PlugIns/JSONLPreview.appex" ]]; then
  pluginkit -r "$DEST_APP/Contents/PlugIns/JSONLPreview.appex" >/dev/null 2>&1 || true
fi
if [[ -d "$DEST_APP/Contents/PlugIns/MarkdownPreview.appex" ]]; then
  pluginkit -r "$DEST_APP/Contents/PlugIns/MarkdownPreview.appex" >/dev/null 2>&1 || true
fi
if [[ -d "$DEST_APP/Contents/PlugIns/ArchivePreview.appex" ]]; then
  pluginkit -r "$DEST_APP/Contents/PlugIns/ArchivePreview.appex" >/dev/null 2>&1 || true
fi
if [[ -d "$DEST_APP/Contents/PlugIns/CSVPreview.appex" ]]; then
  pluginkit -r "$DEST_APP/Contents/PlugIns/CSVPreview.appex" >/dev/null 2>&1 || true
fi

if [[ -d "$DEST_APP" ]]; then
  echo "==> Removing $DEST_APP..."
  rm -rf "$DEST_APP"
fi

qlmanage -r >/dev/null 2>&1 || true
qlmanage -r cache >/dev/null 2>&1 || true

echo "SpaceViewer uninstalled."
echo "Note: your config file at ~/.config/space-viewer/config.json was kept (delete it manually if you wish)."
