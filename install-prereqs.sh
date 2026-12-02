#!/bin/bash
# install-prereqs.sh — baseline fixes for Hasee TX9 / Clevo N960Kx:
#
#   1. pcie_aspm=off
#      Known Clevo workaround: disables PCIe ASPM, which otherwise can cause
#      random hard freezes on some NVMe/PCIe combinations.
#
#   2. tuxedo-fix-nvidia-preserve-vram-suspend
#      TUXEDO package that adds:
#        nvidia.NVreg_PreserveVideoMemoryAllocations=1
#        nvidia.NVreg_TemporaryFilePath=/var/tmp
#      to the kernel command line to avoid VRAM/graphics glitches after
#      suspend/resume.  If the TUXEDO repository is not configured, the
#      script bootstraps it from the official tuxedo-repository package.
#
# Usage:
#   sudo ./install-prereqs.sh              # apply both
#   sudo ./install-prereqs.sh --dry-run    # show what would be done
#   sudo ./install-prereqs.sh --no-pcie    # only TUXEDO package
#   sudo ./install-prereqs.sh --no-tuxedo  # only pcie_aspm=off
#   sudo ./install-prereqs.sh --uninstall  # remove the pcie_aspm drop-in
#
set -euo pipefail

PCIE_CFG=/etc/default/grub.d/10-pcie-aspm-off.cfg
TUXEDO_PKG=tuxedo-fix-nvidia-preserve-vram-suspend
REPO_PKG=tuxedo-repository

DO_PCIE=1
DO_TUXEDO=1
UNINSTALL=0
DRY_RUN=0
FAILED=0

usage() {
    sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
}

for arg in "$@"; do
    case "$arg" in
        --no-pcie)   DO_PCIE=0 ;;
        --no-tuxedo) DO_TUXEDO=0 ;;
        --uninstall) UNINSTALL=1 ;;
        --dry-run)   DRY_RUN=1 ;;
        -y|--yes)    : ;;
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

pcie_present() {
    grep -q 'pcie_aspm=off' /proc/cmdline 2>/dev/null && return 0
    grep -rqs 'pcie_aspm=off' /etc/default/grub /etc/default/grub.d/ 2>/dev/null && return 0
    return 1
}

tuxedo_installed() {
    dpkg -s "$TUXEDO_PKG" >/dev/null 2>&1
}

tuxedo_candidate() {
    local cand
    cand=$(apt-cache policy "$TUXEDO_PKG" 2>/dev/null \
        | awk '/Candidate:/ {print $2; exit}')
    [ -n "$cand" ] && [ "$cand" != "(none)" ]
}

install_tuxedo_repo() {
    local ver url tmp
    . /etc/os-release
    ver="${VERSION_ID:-24.04}"
    tmp=$(mktemp -d)
    url="https://deb.tuxedocomputers.com/ubuntu/pool/main/t/${REPO_PKG}/${REPO_PKG}_1.0.3+${ver}_all.deb"

    log "==> bootstrapping TUXEDO repository: $url"
    if ! curl -fL --retry 3 -o "$tmp/repo.deb" "$url"; then
        # noble fallback
        url="https://deb.tuxedocomputers.com/ubuntu/pool/main/t/${REPO_PKG}/${REPO_PKG}_1.0.3+24.04_all.deb"
        log "==> retrying: $url"
        curl -fL --retry 3 -o "$tmp/repo.deb" "$url" || {
            rm -rf "$tmp"
            return 1
        }
    fi
    if ! dpkg-deb -I "$tmp/repo.deb" >/dev/null 2>&1; then
        log "ERROR: downloaded file is not a valid .deb"
        rm -rf "$tmp"
        return 1
    fi
    dpkg -i "$tmp/repo.deb" || {
        rm -rf "$tmp"
        return 1
    }
    rm -rf "$tmp"
    apt-get update
}

install_tuxedo() {
    if tuxedo_installed; then
        log "TUXEDO package already installed: $TUXEDO_PKG"
        return 0
    fi

    export DEBIAN_FRONTEND=noninteractive
    if tuxedo_candidate; then
        log "==> installing $TUXEDO_PKG from the configured TUXEDO repo"
        apt-get install -y "$TUXEDO_PKG"
        return $?
    fi

    if ! install_tuxedo_repo; then
        log "ERROR: could not bootstrap the TUXEDO repository."
        log "       Add it manually: https://www.tuxedocomputers.com/"
        return 1
    fi

    if tuxedo_candidate; then
        log "==> installing $TUXEDO_PKG"
        apt-get install -y "$TUXEDO_PKG"
    else
        log "ERROR: $TUXEDO_PKG is still not available after repo setup."
        return 1
    fi
}

if [ "$UNINSTALL" -eq 1 ]; then
    log "Removing $PCIE_CFG ..."
    rm -f "$PCIE_CFG"
    if command -v update-grub >/dev/null 2>&1; then
        update-grub || true
    fi
    log "Done. The TUXEDO package is left installed; remove it with:"
    log "  sudo apt remove $TUXEDO_PKG"
    exit 0
fi

if [ "$DRY_RUN" -eq 1 ]; then
    log "pcie_aspm=off: $(pcie_present && echo present || echo missing)"
    log "TUXEDO package: $(tuxedo_installed && echo installed || echo missing)"
    log "Would write (if missing): $PCIE_CFG"
    log "Would install (if missing): $TUXEDO_PKG"
    exit 0
fi

# 1. pcie_aspm=off
if [ "$DO_PCIE" -eq 1 ]; then
    if pcie_present; then
        log "pcie_aspm=off already present; skipping."
    else
        mkdir -p /etc/default/grub.d
        cat > "$PCIE_CFG" <<'EOF'
# Known Clevo workaround: disable PCIe ASPM to avoid random hard freezes.
GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT pcie_aspm=off"
EOF
        chmod 644 "$PCIE_CFG"
        log "Added $PCIE_CFG"
        if command -v update-grub >/dev/null 2>&1; then
            update-grub || log "WARNING: update-grub failed"
        fi
    fi
fi

# 2. TUXEDO VRAM suspend fix
if [ "$DO_TUXEDO" -eq 1 ]; then
    if ! install_tuxedo; then
        FAILED=1
    fi
fi

log ""
log "Done. A reboot is required for kernel parameters to take effect."
log "Verify:"
log "  cat /proc/cmdline | grep -o 'pcie_aspm=off'"
log "  cat /proc/cmdline | grep -o 'nvidia.NVreg_PreserveVideoMemoryAllocations=1'"
log "  dpkg -s $TUXEDO_PKG | grep Version"

if [ "$FAILED" -ne 0 ]; then
    exit 1
fi
