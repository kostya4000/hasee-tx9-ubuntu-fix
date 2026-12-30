#!/bin/bash
# login-fix — speed up Xorg login on hybrid Intel/NVIDIA laptops.
#
# What it does:
#   1. Caches the internal eDP panel EDID in /lib/firmware and adds
#      drm.edid_firmware=<connector>:edid/panel.bin to the kernel command line.
#      Without this, the modesetting driver re-reads the panel EDID over DDC
#      on every full xrandr query (several seconds on this panel).
#   2. Disables the unused Intel USB-C/Thunderbolt DP outputs with
#      video=<connector>:d.  Each probe causes 32 DP AUX timeouts (~0.67 s),
#      which makes every full xrandr query slow.  Physical HDMI / mini-DP
#      ports are not touched.
#
# Connector names are auto-detected from /sys/class/drm: they change when
# nvidia-drm and i915 register in a different order after a kernel update
# (e.g. eDP-1/DP-1/DP-2 on 7.0.0-44 became eDP-2/DP-5/DP-6 on 7.0.0-56).
# Both settings live in /etc/default/grub.d/ and an initramfs hook.
#
# Usage:
#   sudo ./install-login-fix.sh                 # apply
#   sudo ./install-login-fix.sh --with-docker   # apply + disable docker at boot
#   sudo ./install-login-fix.sh --no-video      # apply only the EDID part
#   sudo ./install-login-fix.sh --uninstall     # revert
#   ./install-login-fix.sh --dry-run            # show what would be done
#
set -euo pipefail

GRUB_EDID=/etc/default/grub.d/60-edid-panel.cfg
GRUB_DP=/etc/default/grub.d/61-disable-usbc-dp.cfg
HOOK=/etc/initramfs-tools/hooks/edid-panel
FW_DIR=/lib/firmware/edid
FW="$FW_DIR/panel.bin"

WITH_DOCKER=0
UNINSTALL=0
DRY_RUN=0
NO_VIDEO=0
EDID_SRC=""
CONNECTOR=""
INTEL_CARD=""
DP_DISABLE=()

usage() {
    sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'
}

for arg in "$@"; do
    case "$arg" in
        --with-docker) WITH_DOCKER=1 ;;
        --uninstall)   UNINSTALL=1 ;;
        --no-video)    NO_VIDEO=1 ;;
        --dry-run)     DRY_RUN=1 ;;
        -y|--yes)      : ;;   # accepted for non-interactive use
        -h|--help)     usage; exit 0 ;;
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

find_intel_card() {
    local card drv
    for card in /sys/class/drm/card*; do
        [[ "$card" =~ /card[0-9]+$ ]] || continue
        [ -e "$card/device/driver" ] || continue
        drv=$(basename "$(readlink -f "$card/device/driver" 2>/dev/null || true)")
        case "$drv" in
            i915|xe)
                INTEL_CARD=$(basename "$card")
                return 0
                ;;
        esac
    done
    return 1
}

valid_edid() {
    local edid="$1" header
    [ -r "$edid" ] || return 1
    header=$(head -c 8 "$edid" | od -An -tx1 | tr -d ' \n')
    [ "$header" = "00ffffffffffff00" ]
}

find_panel() {
    local st edid dir
    # Prefer the connected eDP panel on the Intel GPU card.
    if find_intel_card; then
        for st in /sys/class/drm/"${INTEL_CARD}"-eDP-*/status; do
            [ -f "$st" ] || continue
            [ "$(cat "$st" 2>/dev/null)" = "connected" ] || continue
            edid="${st%/status}/edid"
            valid_edid "$edid" || continue
            dir=$(dirname "$st")
            CONNECTOR=$(basename "$dir" | sed -E 's/^card[0-9]+-//')
            EDID_SRC="$edid"
            return 0
        done
    fi
    # Fallback: any connected eDP panel with a valid EDID.
    for st in /sys/class/drm/card*-eDP-*/status; do
        [ -f "$st" ] || continue
        [ "$(cat "$st" 2>/dev/null)" = "connected" ] || continue
        edid="${st%/status}/edid"
        valid_edid "$edid" || continue
        dir=$(dirname "$st")
        CONNECTOR=$(basename "$dir" | sed -E 's/^card[0-9]+-//')
        EDID_SRC="$edid"
        return 0
    done
    return 1
}

# The first two DP outputs of the Intel GPU are the unused USB-C/Thunderbolt
# ports; the higher-numbered ones include the physical display connector.
# Their absolute numbers depend on the order nvidia-drm and i915 probe, so
# resolve them from sysfs instead of hard-coding DP-1/DP-2.
find_unused_dp() {
    local p name
    DP_DISABLE=()
    find_intel_card || return 1
    while read -r p; do
        [ -n "$p" ] || continue
        [ -e "$p" ] || continue
        name=${p##*/}
        name=${name#"${INTEL_CARD}"-}
        DP_DISABLE+=("$name")
    done < <(ls -d /sys/class/drm/"${INTEL_CARD}"-DP-* 2>/dev/null | sort -t- -k3,3n)
    if [ "${#DP_DISABLE[@]}" -gt 2 ]; then
        DP_DISABLE=("${DP_DISABLE[@]:0:2}")
    fi
    [ "${#DP_DISABLE[@]}" -gt 0 ]
}

apply_updates() {
    if command -v update-initramfs >/dev/null 2>&1; then
        log "==> update-initramfs -u -k all"
        update-initramfs -u -k all || log "WARNING: update-initramfs failed"
    fi
    if command -v update-grub >/dev/null 2>&1; then
        log "==> update-grub"
        update-grub || log "WARNING: update-grub failed"
    fi
}

uninstall_fix() {
    log "Removing login-fix files..."
    rm -f "$GRUB_EDID" "$GRUB_DP" "$HOOK" "$FW"
    rmdir "$FW_DIR" 2>/dev/null || true
    if [ "$WITH_DOCKER" -eq 1 ]; then
        systemctl enable docker.service containerd.service 2>/dev/null || true
    fi
    apply_updates
    log "Done. Reboot to restore the previous behaviour."
}

if [ "$UNINSTALL" -eq 1 ]; then
    uninstall_fix
    exit 0
fi

if ! find_panel; then
    log "WARNING: no connected eDP panel with a valid EDID was found."
    log "         The EDID part will be skipped; the video=DP fix can still be applied."
fi

if [ "$NO_VIDEO" -eq 0 ]; then
    if ! find_unused_dp; then
        log "WARNING: no Intel DP outputs were found; the video=DP part will be skipped."
    fi
fi

if [ "$DRY_RUN" -eq 1 ]; then
    log "Detected panel: ${CONNECTOR:-<none>} (${EDID_SRC:-<none>})"
    [ -n "$EDID_SRC" ] && log "Would install EDID: $FW"
    [ -n "$EDID_SRC" ] && log "Would write: $GRUB_EDID"
    if [ "$NO_VIDEO" -eq 0 ] && [ "${#DP_DISABLE[@]}" -gt 0 ]; then
        args=""
        for c in "${DP_DISABLE[@]}"; do args+=" video=${c}:d"; done
        log "Would write: $GRUB_DP (${args# })"
    fi
    [ -n "$EDID_SRC" ] && log "Would write: $HOOK"
    log "Would run: update-initramfs -u -k all; update-grub"
    [ "$WITH_DOCKER" -eq 1 ] && log "Would disable: docker.service containerd.service"
    exit 0
fi

if ! command -v update-grub >/dev/null 2>&1; then
    log "ERROR: update-grub not found (install grub2-common)." >&2
    exit 1
fi

# 1) Panel EDID firmware
if [ -n "$EDID_SRC" ]; then
    install -d -m 755 "$FW_DIR"
    cp -f "$EDID_SRC" "$FW"
    chmod 644 "$FW"
    cat > "$GRUB_EDID" <<EOF
# Cache the internal panel EDID so full xrandr queries do not re-read it
# over DDC (slow on this panel: ~1.4 s per read).
GRUB_CMDLINE_LINUX_DEFAULT="\$GRUB_CMDLINE_LINUX_DEFAULT drm.edid_firmware=${CONNECTOR}:edid/panel.bin"
EOF
    chmod 644 "$GRUB_EDID"

    cat > "$HOOK" <<'EOF'
#!/bin/sh
PREREQ=""
prereqs() { echo "$PREREQ"; }
case "$1" in
    prereqs) prereqs; exit 0 ;;
esac
. /usr/share/initramfs-tools/hook-functions
[ -f /lib/firmware/edid/panel.bin ] || exit 0
mkdir -p "${DESTDIR}/lib/firmware/edid"
cp /lib/firmware/edid/panel.bin "${DESTDIR}/lib/firmware/edid/panel.bin"
EOF
    chmod 755 "$HOOK"
    log "Installed EDID cache for connector ${CONNECTOR}."
else
    rm -f "$GRUB_EDID" "$HOOK" "$FW"
fi

# 2) Disable unused Intel USB-C/Thunderbolt DP outputs
if [ "$NO_VIDEO" -eq 0 ] && [ "${#DP_DISABLE[@]}" -gt 0 ]; then
    {
        echo "# Disable unused Intel USB-C/Thunderbolt DP outputs (${DP_DISABLE[*]})."
        echo "# Connector names are detected from /sys/class/drm: they change when"
        echo "# nvidia-drm and i915 register in a different order after kernel updates."
        echo "# Each probe causes 32 DP AUX timeouts (~0.67 s), which slows every full"
        echo "# xrandr query. Physical HDMI / mini-DP ports are not touched."
        printf 'GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT'
        for c in "${DP_DISABLE[@]}"; do printf ' video=%s:d' "$c"; done
        printf '"\n'
    } > "$GRUB_DP"
    chmod 644 "$GRUB_DP"
    log "Disabled unused Intel ${DP_DISABLE[*]} outputs."
else
    rm -f "$GRUB_DP"
    [ "$NO_VIDEO" -eq 0 ] && log "Intel DP outputs not found; skipping the video=DP fix."
fi

# 3) Optional: keep Docker from starting at boot
if [ "$WITH_DOCKER" -eq 1 ]; then
    systemctl disable docker.service containerd.service 2>/dev/null || true
    log "Disabled docker.service and containerd.service at boot (docker.socket stays enabled)."
fi

apply_updates

log ""
log "Done. Reboot required."
log "Verify after reboot:"
log "  cat /proc/cmdline | grep -o 'drm.edid_firmware=[^ ]*'"
log "  cat /proc/cmdline | grep -o 'video=[^ ]*'"
log "  time xrandr --query"
