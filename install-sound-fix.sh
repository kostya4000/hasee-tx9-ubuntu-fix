#!/bin/bash
# sound-fix — sound-after-suspend workaround for Hasee TX9 / Clevo N960Kx.
#
# The problem:
#   After resume from suspend the internal audio may be dead.  A common
#   workaround is to remove and rescan the Intel HDA PCI device from a
#   systemd-sleep hook.  But on some kernels snd_hda_intel blocks for minutes
#   in snd_card_free().  If that happens inside the sleep hook, the whole
#   resume never completes: systemd-suspend stays "in progress",
#   NetworkManager never gets PrepareForSleep(false) (Wi-Fi stays asleep),
#   and the next suspend fails with "operation already in progress".
#
# The fix:
#   Run the HDA reset as a detached transient unit (systemd-run --no-block),
#   so a hung snd_hda_intel cannot block the resume pipeline.
#   Optionally install a NetworkManager resume safety net (--with-nm).
#
# Usage:
#   sudo ./install-sound-fix.sh              # sound hook only
#   sudo ./install-sound-fix.sh --with-nm    # + NetworkManager safety net
#   sudo ./install-sound-fix.sh --dry-run    # show what would be done
#   sudo ./install-sound-fix.sh --uninstall  # remove the hooks
#
set -euo pipefail

HOOK=/usr/lib/systemd/system-sleep/99_restart_sound
NM_HOOK=/usr/lib/systemd/system-sleep/zz-nm-resume
BACKUP_DIR=/root/sound-fix-backups
WITH_NM=0
UNINSTALL=0
DRY_RUN=0
HDA=""

usage() {
    sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'
}

for arg in "$@"; do
    case "$arg" in
        --with-nm)   WITH_NM=1 ;;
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

find_hda() {
    local d
    for d in /sys/bus/pci/devices/*; do
        [ "$(cat "$d/class" 2>/dev/null)" = "0x040300" ] || continue
        [ "$(cat "$d/vendor" 2>/dev/null)" = "0x8086" ] || continue
        HDA=$(basename "$d")
        return 0
    done
    return 1
}

backup_existing() {
    local ts f
    ts=$(date +%Y%m%d-%H%M%S)
    mkdir -p "$BACKUP_DIR"
    for f in "$HOOK" "$NM_HOOK"; do
        [ -f "$f" ] || continue
        cp -a "$f" "$BACKUP_DIR/$(basename "$f").$ts"
    done
}

write_sound_hook() {
    cat > "$HOOK" <<EOF
#!/bin/sh
# Reset the Intel HDA controller after resume.
#
# The reset is scheduled as a detached transient unit.  On some kernels
# snd_hda_intel can block for minutes inside snd_card_free() when the PCI
# device is removed.  If that happens inside a systemd-sleep hook, the whole
# resume never completes: systemd-suspend stays "in progress" and
# NetworkManager never receives PrepareForSleep(false), so Wi-Fi stays asleep.
case "\$1" in
    post)
        logger "audio-resume: scheduling Intel HDA reset (detached)"
        if command -v systemd-run >/dev/null 2>&1; then
            systemd-run --no-block --collect --quiet \\
                /bin/sh -c 'sleep 1; echo 1 > /sys/bus/pci/devices/${HDA}/remove; sleep 2; echo 1 > /sys/bus/pci/rescan; logger "audio-resume: Intel HDA controller restored"' \\
                || logger "audio-resume: failed to schedule HDA reset"
        else
            ( sleep 1
              echo 1 > /sys/bus/pci/devices/${HDA}/remove
              sleep 2
              echo 1 > /sys/bus/pci/rescan
              logger "audio-resume: Intel HDA controller restored" ) >/dev/null 2>&1 &
        fi
        ;;
esac
EOF
    chmod 755 "$HOOK"
}

write_nm_hook() {
    cat > "$NM_HOOK" <<'EOF'
#!/bin/sh
# Safety net: if NetworkManager missed the wake event and stayed asleep,
# restart it shortly after resume so Wi-Fi comes back.
case "$1" in
    post)
        if command -v systemd-run >/dev/null 2>&1; then
            systemd-run --no-block --collect --quiet \
                /bin/sh -c 'sleep 10; s=$(nmcli -t -f STATE general 2>/dev/null); if [ "$s" = "asleep" ] || [ -z "$s" ]; then logger "nm-resume: NetworkManager stayed asleep, restarting"; systemctl restart NetworkManager; fi' \
                >/dev/null 2>&1 || true
        fi
        ;;
esac
EOF
    chmod 755 "$NM_HOOK"
}

uninstall_fix() {
    log "Removing sleep hooks..."
    rm -f "$HOOK" "$NM_HOOK"
    log "Done. Backups (if any) are in $BACKUP_DIR."
}

if [ "$UNINSTALL" -eq 1 ]; then
    uninstall_fix
    exit 0
fi

if ! find_hda; then
    log "ERROR: Intel HDA PCI device not found (class 0x040300, vendor 0x8086)." >&2
    log "       Nothing was changed." >&2
    exit 1
fi

if [ "$DRY_RUN" -eq 1 ]; then
    log "Detected Intel HDA: $HDA"
    log "Would write: $HOOK"
    [ "$WITH_NM" -eq 1 ] && log "Would write: $NM_HOOK"
    log "Would back up existing hooks to: $BACKUP_DIR"
    exit 0
fi

backup_existing
write_sound_hook
log "Installed $HOOK for Intel HDA $HDA."

if [ "$WITH_NM" -eq 1 ]; then
    write_nm_hook
    log "Installed $NM_HOOK (NetworkManager resume safety net)."
fi

log ""
log "Done. No reboot is required; the hooks are read on the next sleep."
log "Test with:"
log "  systemctl suspend"
log "After wake:"
log "  journalctl -b -1 | grep -E 'audio-resume|nm-resume'"
log "  journalctl -b -1 -u NetworkManager | grep 'sleep:'"
