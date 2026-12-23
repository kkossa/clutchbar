#!/bin/bash
set -euo pipefail

# ClutchBar DMG release builder (Apple Silicon / arm64, macOS 14–26+)
# Produces a drag-and-drop DMG in dist/ClutchBar-<version>-arm64.dmg with:
# - ClutchBar.app (compiled for macOS 14.0+ with runtime Liquid Glass on macOS 26+)
# - Embedded clutchbar-ctl helper for one-click in-app installation
# - Symlink to /Applications

APP_NAME="ClutchBar"
BIN_NAME="clutchbar-menu"
BUNDLE_ID="com.clutchbar.app"
APP_VERSION="${1:-1.0.0}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIST_DIR="${SCRIPT_DIR}/dist"
OUT_DMG="${DIST_DIR}/${APP_NAME}-${APP_VERSION}-arm64.dmg"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()    { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
error() { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

# 1. Verify Apple Silicon & macOS 14+
ARCH="$(uname -m)"
if [[ "$ARCH" != "arm64" ]]; then
  error "${APP_NAME} DMG must be built on an Apple Silicon Mac (arm64). Detected: ${ARCH}."
fi

MACOS_VER="$(sw_vers -productVersion)"
MACOS_MAJOR="${MACOS_VER%%.*}"
if (( MACOS_MAJOR < 14 )); then
  error "${APP_NAME} requires macOS 14.0 (Sonoma) or later. Detected: macOS ${MACOS_VER}."
fi

# 2. Verify Xcode Command Line Tools
if ! xcode-select -p >/dev/null 2>&1 || ! command -v swiftc >/dev/null 2>&1; then
  error "Xcode Command Line Tools are required. Install them with: xcode-select --install"
fi

# 3. Compile universal-macOS-version Apple Silicon binary (macOS 14.0 deployment target)
# When built with macOS 26+ SDK, -DUSE_LIQUID_GLASS is guarded by @available(macOS 26.0, *),
# so the single binary uses Liquid Glass on macOS 26+ and .ultraThinMaterial on macOS 14–15.
TARGET="arm64-apple-macosx14.0"
SWIFT_FLAGS=()
SDK_VER="$(xcrun --show-sdk-version 2>/dev/null || echo "0")"
SDK_MAJOR="${SDK_VER%%.*}"
if [[ "$SDK_MAJOR" =~ ^[0-9]+$ ]] && (( SDK_MAJOR >= 26 )); then
  SWIFT_FLAGS+=("-DUSE_LIQUID_GLASS")
  info "Building with SDK ${SDK_VER} (target ${TARGET}) — Liquid Glass on macOS 26+, material fallback on macOS 14–15"
else
  info "Building with SDK ${SDK_VER} (target ${TARGET}) — native material UI"
fi

BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

info "Compiling ${APP_NAME} v${APP_VERSION} (${BIN_NAME})..."
swiftc \
  -O \
  -parse-as-library \
  -target "$TARGET" \
  ${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"} \
  -framework SwiftUI \
  -framework AppKit \
  -framework IOKit \
  -framework ServiceManagement \
  -framework ApplicationServices \
  "${SCRIPT_DIR}"/Sources/*.swift \
  -o "${BUILD_DIR}/${BIN_NAME}"

# 4. Generate AppIcon.icns
ICON_SRC="${SCRIPT_DIR}/Assets/AppIcon_1024.jpeg"
if [[ ! -f "$ICON_SRC" ]]; then
  error "Missing icon asset: ${ICON_SRC}"
fi

info "Generating AppIcon.icns..."
ICONSET_DIR="${BUILD_DIR}/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"

for size in 16 32 128 256 512; do
  double=$(( size * 2 ))
  sips -s format png -z "$size" "$size" "$ICON_SRC" --out "${ICONSET_DIR}/icon_${size}x${size}.png" >/dev/null
  sips -s format png -z "$double" "$double" "$ICON_SRC" --out "${ICONSET_DIR}/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET_DIR" -o "${BUILD_DIR}/AppIcon.icns"

# 5. Assemble ClutchBar.app with embedded clutchbar-ctl
info "Assembling ${APP_NAME}.app..."
DMG_STAGE="${BUILD_DIR}/dmg-root"
STAGE_APP="${DMG_STAGE}/${APP_NAME}.app"
mkdir -p "${STAGE_APP}/Contents/MacOS" "${STAGE_APP}/Contents/Resources"

cp "${BUILD_DIR}/${BIN_NAME}" "${STAGE_APP}/Contents/MacOS/${BIN_NAME}"
chmod 755 "${STAGE_APP}/Contents/MacOS/${BIN_NAME}"
cp "${BUILD_DIR}/AppIcon.icns" "${STAGE_APP}/Contents/Resources/AppIcon.icns"
cp "${SCRIPT_DIR}/Scripts/clutchbar-ctl" "${STAGE_APP}/Contents/Resources/clutchbar-ctl"
chmod 755 "${STAGE_APP}/Contents/Resources/clutchbar-ctl"

cat > "${STAGE_APP}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleExecutable</key>
  <string>${BIN_NAME}</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${APP_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$STAGE_APP" >/dev/null

# Add /Applications drop target
ln -s /Applications "${DMG_STAGE}/Applications"

# 6. Package compressed read-only DMG
mkdir -p "$DIST_DIR"
rm -f "$OUT_DMG"

info "Creating ${OUT_DMG}..."
hdiutil create \
  -volname "${APP_NAME}" \
  -srcfolder "$DMG_STAGE" \
  -ov \
  -format UDZO \
  "$OUT_DMG" >/dev/null

SHA256="$(shasum -a 256 "$OUT_DMG" | awk '{print $1}')"
ok "Built ${OUT_DMG}"
echo "    SHA-256: ${SHA256}"

# 7. Sign DMG with Ed25519 private key (if available locally) and self-verify against embedded public key
SIGNING_KEY="${CLUTCHBAR_SIGNING_KEY:-$HOME/.config/clutchbar/update-signing.key}"
OUT_SIG="${OUT_DMG}.sig"
rm -f "$OUT_SIG"

if [[ -f "$SIGNING_KEY" ]]; then
  info "Signing ${OUT_DMG} with Ed25519 key..."
  PUB_FROM_KEY="$(swift "${SCRIPT_DIR}/Scripts/sign-dmg.swift" sign "$SIGNING_KEY" "$OUT_DMG" "$OUT_SIG")"
  EMBEDDED_PUB="$(sed -n 's/.*updatePublicKeyBase64 = "\([^"]*\)".*/\1/p' "${SCRIPT_DIR}/Sources/AppUpdater.swift" | head -n 1)"
  if [[ -z "$EMBEDDED_PUB" || "$PUB_FROM_KEY" != "$EMBEDDED_PUB" ]]; then
    rm -f "$OUT_SIG"
    error "Public key mismatch between ${SIGNING_KEY} and Sources/AppUpdater.swift!"
  fi
  swift "${SCRIPT_DIR}/Scripts/sign-dmg.swift" verify "$EMBEDDED_PUB" "$OUT_DMG" "$OUT_SIG" >/dev/null
  ok "Signed and verified: ${OUT_SIG}"
  echo "    Upload BOTH files to GitHub Releases:"
  echo "      - ${OUT_DMG}"
  echo "      - ${OUT_SIG}"
else
  printf '\033[1;33m==>\033[0m No Ed25519 signing key found at %s — skipping .sig generation.\n' "$SIGNING_KEY"
  echo "    (In-app updater requires a matching .dmg.sig signed with the maintainer's Ed25519 private key.)"
fi
