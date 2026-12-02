#!/bin/bash
# lid-suspend — suspend when the laptop lid is closed on systems where
# logind does not receive ACPI lid events.
#
# Installs:
#   /usr/local/sbin/lid-suspend
#   /etc/systemd/system/lid-suspend.service
#
# The service polls /proc/acpi/button/lid/*/state once per second (the path
# is auto-detected at runtime) and calls `systemctl suspend` when the lid is
# closed.  If an old monitor-lid.service from a manual workaround exists, it
# is disabled to avoid issuing two suspend requests.
#
# Usage:
#   sudo ./install-lid-suspend.sh              # install + enable + start
#   sudo ./install-lid-suspend.sh --dry-run    # show what would be done
#   sudo ./install-lid-suspend.sh --uninstall  # stop, disable and remove
#
set -euo pipefail

DIR=$(cd "$(dirname "$0")" && pwd)
RUNTIME_SRC="$DIR/lid-suspend.sh"
UNIT_SRC="$DIR/lid-suspend.service"
SCRIPT=/usr/local/sbin/lid-suspend
UNIT=/etc/systemd/system/lid-suspend.service
BACKUP_DIR=/root/lid-suspend-backups
UNINSTALL=0
DRY_RUN=0

usage() {
    sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
}

for arg in "$@"; do
    case "$arg" in
        --uninstall) UNINSTALL=1 ;;
        --dry-run)   DRY_RUN=1 ;;
        -y|--yes)    : ;;   # accepted for non-interactive use
        -h|--help)   usage; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; usage; exit 1 ;;
    esac
done

log() { printf '%s\n' "$*"; }

if [ "$(id -u)" -ne 0 ] && [ "$DRY_RUN" -eq 0 ]; then
    if command -v sudo >/dev/null 2>&1; then
        exec sudo -- "$0" "$@"
    fi
    echo "Run as root (sudo)." >&2
    exit 1
fi

detect_lid() {
    local f
    for f in /proc/acpi/button/lid/*/state; do
        [ -r "$f" ] || continue
        echo "$f"
        return 0
    done
    return 1
}

backup_old() {
    local ts f
    ts=$(date +%Y%m%d-%H%M%S)
    mkdir -p "$BACKUP_DIR/$ts"
    for f in /etc/systemd/system/monitor-lid.service /etc/suspend.sh; do
        [ -f "$f" ] || continue
        cp -a "$f" "$BACKUP_DIR/$ts/"
    done
    echo "$BACKUP_DIR/$ts"
}

disable_old() {
    if systemctl list-unit-files --no-legend monitor-lid.service 2>/dev/null \
            | grep -q 'monitor-lid\.service'; then
        systemctl disable --now monitor-lid.service 2>/dev/null || true
        log "Disabled existing monitor-lid.service (its files are left in place)."
    fi
}

if [ "$UNINSTALL" -eq 1 ]; then
    log "Stopping and removing lid-suspend.service..."
    systemctl disable --now lid-suspend.service 2>/dev/null || true
    rm -f "$UNIT" "$SCRIPT"
    systemctl daemon-reload 2>/dev/null || true
    log "Done."
    exit 0
fi

if ! LID=$(detect_lid); then
    log "WARNING: no /proc/acpi/button/lid/*/state found."
    log "         The service will start but exit immediately."
    LID="<none>"
fi

if [ "$DRY_RUN" -eq 1 ]; then
    log "Detected lid: $LID"
    log "Would install: $SCRIPT"
    log "Would install: $UNIT"
    log "Would disable: monitor-lid.service (if present)"
    log "Would run: systemctl daemon-reload; systemctl enable --now lid-suspend.service"
    exit 0
fi

for f in "$RUNTIME_SRC" "$UNIT_SRC"; do
    if [ ! -f "$f" ]; then
        log "ERROR: $f not found. Run the script from the repository directory." >&2
        exit 1
    fi
done

BK=$(backup_old)
install -m 755 "$RUNTIME_SRC" "$SCRIPT"
install -m 644 "$UNIT_SRC" "$UNIT"
systemctl daemon-reload
disable_old
systemctl enable --now lid-suspend.service

log "Installed $SCRIPT and $UNIT."
log "Old manual files (if any) backed up to: $BK"
log ""
log "Verify:"
log "  systemctl status lid-suspend.service"
log "  journalctl -u lid-suspend.service -b"
log "Close the lid and check: journalctl -b -1 | grep lid-suspend"
