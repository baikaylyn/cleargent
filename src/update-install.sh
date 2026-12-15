#!/bin/bash
# ClearGent 应用内更新的一次性安装脚本。
# 由独立的 com.wilkins.cleargent.updater launchd 任务启动，避免主程序退出时把子进程一起带走。
set -u

DMG="$1"
EXPECT_VERSION="$2"
APP_NAME="ClearGent.app"
DEST="/Applications/$APP_NAME"
UID_NUM="$(id -u)"
MAIN_BIN="$DEST/Contents/MacOS/ClearGent"
AGENT_LABEL="com.wilkins.cleargent.trash"
AGENT_PLIST="$HOME/Library/LaunchAgents/${AGENT_LABEL}.plist"
UPDATER_LABEL="com.wilkins.cleargent.updater"
UPDATER_PLIST="$HOME/Library/LaunchAgents/${UPDATER_LABEL}.plist"
LOG="$HOME/Library/Application Support/ClearGent/update-install.log"
mkdir -p "$(dirname "$LOG")"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }

relaunch_old() {
  launchctl bootstrap "gui/$UID_NUM" "$AGENT_PLIST" >>"$LOG" 2>&1 || true
  launchctl kickstart -k "gui/$UID_NUM/$AGENT_LABEL" >>"$LOG" 2>&1 || true
  sleep 2
  if ! pgrep -f "^$MAIN_BIN" >/dev/null 2>&1; then
    open -a "$DEST" --args --background >>"$LOG" 2>&1 || true
  fi
}

fail() {
  log "ERROR: $1"
  osascript -e 'display notification "自动安装未完成，可重新检查更新或手动打开安装包。" with title "ClearGent 更新失败"' >/dev/null 2>&1 || true
  relaunch_old
  rm -f "$UPDATER_PLIST" "$0" 2>/dev/null || true
  launchctl bootout "gui/$UID_NUM/$UPDATER_LABEL" >>"$LOG" 2>&1 || true
  exit 1
}

log "install start: $DMG ($EXPECT_VERSION)"

launchctl bootout "gui/$UID_NUM/$AGENT_LABEL" >>"$LOG" 2>&1 || true
launchctl bootout "gui/$UID_NUM/com.wilkins.agentclear.trash" >>"$LOG" 2>&1 || true

for _ in $(seq 1 50); do
  pgrep -f "^$MAIN_BIN" >/dev/null 2>&1 || break
  sleep 0.2
done
pkill -9 -f "^$MAIN_BIN" 2>/dev/null || true
sleep 0.5

ATTACH="$(hdiutil attach "$DMG" -nobrowse -readonly 2>&1)" || fail "attach dmg failed"
MOUNT="$(printf '%s\n' "$ATTACH" | sed -n 's/.*\(\/Volumes\/.*\)$/\1/p' | tail -1)"
[ -n "$MOUNT" ] || fail "mount point not found"

SRC=""
for candidate in "$MOUNT"/*.app; do
  if [ -d "$candidate" ]; then
    SRC="$candidate"
    break
  fi
done
[ -n "$SRC" ] || fail "app not found in dmg"

BUNDLED_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$SRC/Contents/Info.plist" 2>/dev/null | tr -d '[:space:]')"
[ "$BUNDLED_VERSION" = "$EXPECT_VERSION" ] || fail "version mismatch: $BUNDLED_VERSION != $EXPECT_VERSION"
codesign --verify "$SRC" >>"$LOG" 2>&1 || fail "signature verification failed"

OLD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/cleargent-old.XXXXXX")"
if [ -d "$DEST" ]; then
  mv "$DEST" "$OLD_DIR/old.app" >>"$LOG" 2>&1 || fail "move old app failed"
fi

if ! ditto "$SRC" "$DEST" >>"$LOG" 2>&1; then
  log "ditto failed, restoring old version"
  rm -rf "$DEST" 2>/dev/null || true
  if [ -d "$OLD_DIR/old.app" ]; then
    mv "$OLD_DIR/old.app" "$DEST" >>"$LOG" 2>&1 || true
  fi
  fail "copy new app failed"
fi

xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true
codesign --verify "$DEST" >>"$LOG" 2>&1 || log "warning: installed app signature verify returned nonzero"
rm -rf "$OLD_DIR" 2>/dev/null || true
hdiutil detach "$MOUNT" -quiet >>"$LOG" 2>&1 || true
rm -f "$DMG" 2>/dev/null || true
log "install copied, relaunching"

launchctl bootstrap "gui/$UID_NUM" "$AGENT_PLIST" >>"$LOG" 2>&1 || true
launchctl kickstart -k "gui/$UID_NUM/$AGENT_LABEL" >>"$LOG" 2>&1 || true
sleep 2
if ! pgrep -f "^$MAIN_BIN" >/dev/null 2>&1; then
  open -a "$DEST" --args --background >>"$LOG" 2>&1 || true
fi

rm -f "$UPDATER_PLIST" "$0" 2>/dev/null || true
launchctl bootout "gui/$UID_NUM/$UPDATER_LABEL" >>"$LOG" 2>&1 || true
log "install done"
exit 0
