#!/bin/bash
# docker-off.sh — do not start Docker/containerd at boot.
#
# Docker is not needed at boot on this laptop.  Disabling the service removes
# it (and its network-online dependency) from the boot path.  docker.socket
# stays enabled, so a `docker` command can still start the daemon on demand.
#
# Usage:
#   sudo ./docker-off.sh            # disable docker/containerd at boot
#   sudo ./docker-off.sh --status   # show current state
#   sudo ./docker-off.sh --enable   # re-enable docker/containerd at boot
#
set -euo pipefail

ACTION=disable

usage() {
    sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
}

for arg in "$@"; do
    case "$arg" in
        --enable) ACTION=enable ;;
        --status) ACTION=status ;;
        -y|--yes) : ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; usage; exit 1 ;;
    esac
done

log() { printf '%s\n' "$*"; }

if ! command -v systemctl >/dev/null 2>&1; then
    echo "systemctl not found" >&2
    exit 1
fi

if [ "$ACTION" = "status" ]; then
    for s in docker.service containerd.service docker.socket; do
        en=$(systemctl is-enabled "$s" 2>/dev/null || true)
        ac=$(systemctl is-active "$s" 2>/dev/null || true)
        [ -n "$en" ] || en=unknown
        [ -n "$ac" ] || ac=unknown
        printf "%-22s enabled=%-10s active=%s\n" "$s" "$en" "$ac"
    done
    exit 0
fi

if [ "$(id -u)" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1; then
        exec sudo -- "$0" "$@"
    fi
    echo "Run as root (sudo)." >&2
    exit 1
fi

if [ "$ACTION" = "disable" ]; then
    systemctl disable docker.service containerd.service 2>/dev/null || true
    # Keep socket activation: `docker ps` will start the daemon on demand.
    systemctl enable docker.socket 2>/dev/null || true
    log "Docker/containerd disabled at boot; docker.socket left enabled."
    log "Running containers continue until reboot. To start Docker manually:"
    log "  sudo systemctl start docker"
else
    systemctl enable docker.service containerd.service 2>/dev/null || true
    log "Docker/containerd enabled at boot again."
fi
