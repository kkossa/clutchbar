#!/usr/bin/env bash
set -euo pipefail

APP_NAME="ClutchBar"
BIN_NAME="clutchbar-menu"
APP_DIR="/Applications/${APP_NAME}.app"
CTL_PATH="/usr/local/bin/clutchbar-ctl"
SUDOERS_PATH="/etc/sudoers.d/clutchbar-ctl"
DAEMON_LABEL="local.clutchbar.watchdog"
DAEMON_PLIST="/Library/LaunchDaemons/${DAEMON_LABEL}.plist"
STATE_DIR="/var/run/clutchbar"
FREEZE_PROCS=("cloudd" "bird" "photoanalysisd" "mediaanalysisd" "photolibraryd")

info() { printf "\033[1;34m==>\033[0m %s\n" "$*"; }
ok()   { printf "\033[1;32m==>\033[0m %s\n" "$*"; }

# 1. Quit the menu bar app if running
if pgrep -x "$BIN_NAME" >/dev/null 2>&1; then
  info "Quitting ${APP_NAME}..."
  osascript -e "tell application \"${APP_NAME}\" to quit" >/dev/null 2>&1 || true
  sleep 0.5
  pkill -x "$BIN_NAME" >/dev/null 2>&1 || true
fi

info "Administrator privileges are required to clean up system helper, daemon, and sudoers rule."
sudo -v

# 2. Run clutchbar-ctl reset if present
if [[ -x "$CTL_PATH" ]]; then
  info "Stopping Game Mode and restoring system settings via clutchbar-ctl reset..."
  sudo "$CTL_PATH" reset >/dev/null 2>&1 || true
fi

# 3. Unload LaunchDaemon and clean up any remaining processes/state
info "Unloading watchdog LaunchDaemon..."
sudo /bin/launchctl kill SIGTERM "system/${DAEMON_LABEL}" >/dev/null 2>&1 || true
sudo /bin/launchctl bootout "system/${DAEMON_LABEL}" >/dev/null 2>&1 || true

info "Restoring awdl0, sleep settings, and resuming any frozen processes..."
for proc in "${FREEZE_PROCS[@]}"; do
  for pid in $(/usr/bin/pgrep -x "$proc" 2>/dev/null || true); do
    sudo kill -CONT "$pid" >/dev/null 2>&1 || true
  done
done

sudo /sbin/ifconfig awdl0 up >/dev/null 2>&1 || true
sudo /usr/bin/pmset -a disablesleep 0 >/dev/null 2>&1 || true
sudo rm -rf "$STATE_DIR"

# 4. Remove installed files
info "Removing application, helper script, daemon plist, and sudoers rule..."
if [[ -d "$APP_DIR" ]]; then
  rm -rf "$APP_DIR" 2>/dev/null || sudo rm -rf "$APP_DIR"
fi
sudo rm -f "$DAEMON_PLIST" "$CTL_PATH" "$SUDOERS_PATH"

ok "${APP_NAME} has been completely uninstalled and system settings have been restored."
echo "    (Optional) To also remove saved app preferences, run:"
echo "    defaults delete com.clutchbar.app"
