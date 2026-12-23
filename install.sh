#!/usr/bin/env bash
set -euo pipefail

APP_NAME="ClutchBar"
BIN_NAME="clutchbar-menu"
BUNDLE_ID="com.clutchbar.app"
APP_VERSION="1.0.0"
APP_DIR="/Applications/${APP_NAME}.app"
CTL_DEST="/usr/local/bin/clutchbar-ctl"
SUDOERS_DEST="/etc/sudoers.d/clutchbar-ctl"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

info()  { printf "\033[1;34m==>\033[0m %s\n" "$*"; }
ok()    { printf "\033[1;32m==>\033[0m %s\n" "$*"; }
warn()  { printf "\033[1;33m==>\033[0m %s\n" "$*"; }
error() { printf "\033[1;31mError:\033[0m %s\n" "$*" >&2; exit 1; }

# 1. Verify macOS 14+ on Apple Silicon (arm64)
if [[ "$(uname -s)" != "Darwin" ]]; then
  error "${APP_NAME} requires macOS."
fi

ARCH="$(uname -m)"
if [[ "$ARCH" != "arm64" ]]; then
  error "${APP_NAME} supports Apple Silicon (M-series / arm64) Macs only. Detected architecture: ${ARCH}."
fi

MACOS_VER="$(sw_vers -productVersion)"
MACOS_MAJOR="${MACOS_VER%%.*}"
if ! [[ "$MACOS_MAJOR" =~ ^[0-9]+$ ]] || (( MACOS_MAJOR < 14 )); then
  error "macOS 14.0 (Sonoma) or newer is required. Detected: macOS ${MACOS_VER}."
fi

TARGET_USER="${SUDO_USER:-$USER}"
if [[ -z "$TARGET_USER" || "$TARGET_USER" == "root" ]]; then
  error "Please run ./install.sh as your regular macOS user (not directly as root)."
fi

# 2. Verify Xcode Command Line Tools
if ! xcode-select -p >/dev/null 2>&1 || ! command -v swiftc >/dev/null 2>&1; then
  error "Xcode Command Line Tools are required. Install them with: xcode-select --install"
fi

# 3. Determine target triple and Liquid Glass support dynamically
TARGET="arm64-apple-macosx${MACOS_MAJOR}.0"

SWIFT_FLAGS=()
SDK_VER="$(xcrun --show-sdk-version 2>/dev/null || echo "0")"
SDK_MAJOR="${SDK_VER%%.*}"
if (( MACOS_MAJOR >= 26 )) && [[ "$SDK_MAJOR" =~ ^[0-9]+$ ]] && (( SDK_MAJOR >= 26 )); then
  SWIFT_FLAGS+=("-DUSE_LIQUID_GLASS")
  info "Detected macOS ${MACOS_VER} (${ARCH}) with SDK ${SDK_VER} — enabling Liquid Glass UI"
else
  info "Detected macOS ${MACOS_VER} (${ARCH}) — using native material fallback UI"
fi

BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

# 4. Compile Swift sources
info "Compiling ${APP_NAME} (${BIN_NAME}) for target ${TARGET}..."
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

# 5. Generate AppIcon.icns from Assets/AppIcon_1024.jpeg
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

# 6. Stop any running instance before installing
if pgrep -x "$BIN_NAME" >/dev/null 2>&1; then
  info "Stopping running ${APP_NAME}..."
  osascript -e "tell application \"${APP_NAME}\" to quit" >/dev/null 2>&1 || true
  sleep 0.5
  pkill -x "$BIN_NAME" >/dev/null 2>&1 || true
fi

# 7. Install clutchbar-ctl and validated sudoers rule
info "Administrator privileges are required to install ${CTL_DEST} and ${SUDOERS_DEST}."
sudo -v

info "Installing ${CTL_DEST}..."
sudo mkdir -p /usr/local/bin
sudo install -o root -g wheel -m 0755 "${SCRIPT_DIR}/Scripts/clutchbar-ctl" "$CTL_DEST"

if [[ "$(sudo "$CTL_DEST" status 2>/dev/null || true)" == ON* ]]; then
  info "Stopping active Game Mode..."
  sudo "$CTL_DEST" stop >/dev/null 2>&1 || true
fi

info "Configuring scoped sudoers rule (${SUDOERS_DEST})..."
TMP_SUDOERS="${BUILD_DIR}/clutchbar-ctl.sudoers"
cat > "$TMP_SUDOERS" <<EOF
# Managed by ClutchBar installer
# Allows ${TARGET_USER} to invoke only the root-owned /usr/local/bin/clutchbar-ctl helper.
${TARGET_USER} ALL=(root) NOPASSWD: ${CTL_DEST} start *, ${CTL_DEST} stop, ${CTL_DEST} reset, ${CTL_DEST} status, ${CTL_DEST} clamshell-on, ${CTL_DEST} clamshell-off, ${CTL_DEST} clamshell-status, ${CTL_DEST} sleep-now
EOF

if ! sudo visudo -cf "$TMP_SUDOERS" >/dev/null 2>&1; then
  error "sudoers validation failed (visudo -cf). Aborting without modifying /etc/sudoers.d."
fi
sudo mkdir -p /etc/sudoers.d
sudo install -o root -g wheel -m 0440 "$TMP_SUDOERS" "$SUDOERS_DEST"

# 8. Assemble and ad-hoc sign /Applications/ClutchBar.app
info "Installing ${APP_DIR}..."
STAGE_APP="${BUILD_DIR}/${APP_NAME}.app"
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

rm -rf "$APP_DIR" 2>/dev/null || sudo rm -rf "$APP_DIR"
if ! mv "$STAGE_APP" "$APP_DIR" 2>/dev/null; then
  sudo mv "$STAGE_APP" "$APP_DIR"
  sudo chown -R "${TARGET_USER}:staff" "$APP_DIR"
fi

# 9. Launch the app
info "Launching ${APP_NAME}..."
open "$APP_DIR"

ok "${APP_NAME} installed successfully!"
echo "    Look for the bolt icon in your menu bar."
echo "    Optional: to use Input tab features (Shift + Scroll fix & shortcut blocking),"
echo "    grant Accessibility access in System Settings -> Privacy & Security -> Accessibility."
