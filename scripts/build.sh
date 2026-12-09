#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/SpaceViewer.app"
JSONL_APPEX="$APP_BUNDLE/Contents/PlugIns/JSONLPreview.appex"
MARKDOWN_APPEX="$APP_BUNDLE/Contents/PlugIns/MarkdownPreview.appex"

SDK_PATH="$(xcrun --show-sdk-path)"
ARCH="$(uname -m)"
TARGET="${ARCH}-apple-macosx13.0"

echo "==> [1/5] Building SpaceViewerApp (release)..."
cd "$ROOT_DIR"
swift build -c release --product SpaceViewerApp
APP_BIN_PATH="$(swift build -c release --show-bin-path)/SpaceViewerApp"

echo "==> [2/5] Assembling app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
mkdir -p "$JSONL_APPEX/Contents/MacOS"
mkdir -p "$MARKDOWN_APPEX/Contents/MacOS"

cp "$APP_BIN_PATH" "$APP_BUNDLE/Contents/MacOS/SpaceViewer"
cp "$ROOT_DIR/Resources/App/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ROOT_DIR/Resources/App/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$ROOT_DIR/Resources/JSONLPreview/Info.plist" "$JSONL_APPEX/Contents/Info.plist"
cp "$ROOT_DIR/Resources/MarkdownPreview/Info.plist" "$MARKDOWN_APPEX/Contents/Info.plist"

CORE_SOURCES=("$ROOT_DIR"/Sources/SpaceViewerCore/*.swift)

echo "==> [3/5] Compiling JSONLPreview.appex..."
swiftc -O -parse-as-library -application-extension \
  -target "$TARGET" \
  -sdk "$SDK_PATH" \
  -Xlinker -e -Xlinker _NSExtensionMain \
  -framework Foundation \
  -framework QuickLookUI \
  -framework UniformTypeIdentifiers \
  "${CORE_SOURCES[@]}" \
  "$ROOT_DIR/Sources/JSONLPreviewExtension/PreviewProvider.swift" \
  -o "$JSONL_APPEX/Contents/MacOS/JSONLPreview"

echo "==> [4/5] Compiling MarkdownPreview.appex..."
swiftc -O -parse-as-library -application-extension \
  -target "$TARGET" \
  -sdk "$SDK_PATH" \
  -Xlinker -e -Xlinker _NSExtensionMain \
  -framework Foundation \
  -framework QuickLookUI \
  -framework UniformTypeIdentifiers \
  "${CORE_SOURCES[@]}" \
  "$ROOT_DIR/Sources/MarkdownPreviewExtension/PreviewProvider.swift" \
  -o "$MARKDOWN_APPEX/Contents/MacOS/MarkdownPreview"

echo "==> [5/5] Ad-hoc signing (inside-out)..."
codesign --force --sign - --timestamp=none \
  --entitlements "$ROOT_DIR/Resources/JSONLPreview/Entitlements.plist" \
  "$JSONL_APPEX"

codesign --force --sign - --timestamp=none \
  --entitlements "$ROOT_DIR/Resources/MarkdownPreview/Entitlements.plist" \
  "$MARKDOWN_APPEX"

codesign --force --sign - --timestamp=none \
  "$APP_BUNDLE"

codesign -vv --deep --strict "$APP_BUNDLE"
echo "==> Build succeeded: $APP_BUNDLE"
