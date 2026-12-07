#!/bin/bash
# install-tcc-tempfix.sh — rebuild TUXEDO Control Center's tccd with the
# Clevo N960Kx CPU-temperature patch and install it.
#
# The stock tccd reads only temp2 from the Clevo FANINFO response.  On
# N960Kx the CPU temperature is in byte1, so TCC shows 0 °C and drives the
# fans to 100%.  The patch reads the CPU package temperature from coretemp.
#
# Usage:
#   ./install-tcc-tempfix.sh                 # detect installed TCC, build+install
#   ./install-tcc-tempfix.sh --version 3.1.4 # build a specific TCC tag
#   ./install-tcc-tempfix.sh --build-only    # build, do not install
#   ./install-tcc-tempfix.sh --dry-run       # show what would be done
#   ./install-tcc-tempfix.sh --keep-build    # keep the source tree
#   ./install-tcc-tempfix.sh --rollback      # restore the latest tccd backup
#
# Environment:
#   TCC_PATCH       path to the patch (default: repo patches/...)
#   TCC_REPO_URL    TCC git remote
#   TCC_BUILD_ROOT  build/cache directory
#
set -euo pipefail

REPO_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PATCH_FILE=${TCC_PATCH:-"$REPO_DIR/patches/tuxedo-control-center/n960kx-coretemp-3.1.4.patch"}
REPO_URL=${TCC_REPO_URL:-https://github.com/tuxedocomputers/tuxedo-control-center.git}
BUILD_ROOT=${TCC_BUILD_ROOT:-"${XDG_CACHE_HOME:-$HOME/.cache}/tcc-tempfix"}
TCC_SERVICE_DIR=/opt/tuxedo-control-center/resources/dist/tuxedo-control-center/data/service
TCCD="$TCC_SERVICE_DIR/tccd"

VERSION=
BUILD_ONLY=0
DRY_RUN=0
KEEP_BUILD=0
ROLLBACK=0

usage() {
    cat <<'EOF'
install-tcc-tempfix.sh — build and install patched tccd for Hasee TX9 / Clevo N960Kx

Usage:
  ./install-tcc-tempfix.sh                 detect installed TCC, build+install
  ./install-tcc-tempfix.sh --version 3.1.4 build a specific TCC tag
  ./install-tcc-tempfix.sh --build-only    build, do not install
  ./install-tcc-tempfix.sh --dry-run       show what would be done
  ./install-tcc-tempfix.sh --keep-build    keep the source tree
  ./install-tcc-tempfix.sh --rollback      restore the latest tccd backup
  ./install-tcc-tempfix.sh -h|--help

Options:
  --version VER   TCC version/tag without the leading "v" (default: installed)
  --build-only    stop after building; print the artifact path
  --keep-build    do not delete the cloned source tree
  --rollback      install the newest tccd.bak-* and restart tccd
  -y, --yes       accepted for compatibility (the script does not prompt)

Environment:
  TCC_PATCH       path to the .patch file
  TCC_REPO_URL    TCC git remote
  TCC_BUILD_ROOT  build/cache directory (default: ~/.cache/tcc-tempfix)

Requires: git, Node.js 24, npm, build-essential, sudo for installation.
EOF
}

log() { printf '==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

run_root() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    else
        command -v sudo >/dev/null 2>&1 || die "sudo is required to install tccd"
        sudo -- "$@"
    fi
}

detect_version() {
    local out
    if [ -x "$TCCD" ]; then
        out=$("$TCCD" --version 2>/dev/null | head -n 1 || true)
        out=$(printf '%s\n' "$out" | sed -nE 's/.*v([0-9]+\.[0-9]+\.[0-9]+).*/\1/p')
        if [ -n "$out" ]; then
            printf '%s\n' "$out"
            return 0
        fi
    fi
    if command -v dpkg-query >/dev/null 2>&1; then
        out=$(dpkg-query -W -f='${Version}\n' tuxedo-control-center 2>/dev/null || true)
        out=$(printf '%s\n' "$out" | sed -nE 's/^([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' | head -n 1)
        if [ -n "$out" ]; then
            printf '%s\n' "$out"
            return 0
        fi
    fi
    return 1
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --version)
            [ "$#" -ge 2 ] || die "--version requires an argument"
            VERSION=${2#v}
            shift 2
            ;;
        --version=*)
            VERSION=${1#*=}
            VERSION=${VERSION#v}
            shift
            ;;
        --build-only) BUILD_ONLY=1; shift ;;
        --dry-run)    DRY_RUN=1; shift ;;
        --keep-build) KEEP_BUILD=1; shift ;;
        --rollback)   ROLLBACK=1; shift ;;
        -y|--yes)     shift ;;
        -h|--help)    usage; exit 0 ;;
        *)            die "unknown option: $1" ;;
    esac
done

if [ "$ROLLBACK" -eq 1 ]; then
    [ -x "$TCCD" ] || die "tccd not found: $TCCD"
    latest=$(ls -1t "$TCCD".bak-* 2>/dev/null | head -n 1 || true)
    [ -n "$latest" ] || die "no tccd.bak-* backup found in $TCC_SERVICE_DIR"
    log "Restoring $latest"
    run_root install -m 755 "$latest" "$TCCD"
    run_root systemctl restart tccd
    sleep 2
    systemctl is-active --quiet tccd || die "tccd did not start after rollback"
    log "Rollback complete; running version: $(detect_version || echo unknown)"
    exit 0
fi

if [ -z "$VERSION" ]; then
    VERSION=$(detect_version || true)
fi
[ -n "$VERSION" ] || die "could not detect TCC version; pass --version X.Y.Z"
VERSION=${VERSION#v}
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "invalid version: $VERSION"

[ -f "$PATCH_FILE" ] || die "patch not found: $PATCH_FILE"
[ -d "$TCC_SERVICE_DIR" ] || die "TCC service directory not found: $TCC_SERVICE_DIR"

for cmd in git node npm npx; do
    command -v "$cmd" >/dev/null 2>&1 || die "missing command: $cmd"
done

NODE_MAJOR=$(node -p 'process.versions.node.split(".")[0]')
[ "$NODE_MAJOR" = "24" ] || die "Node.js 24 is required (found $(node --version)); install Node 24 first"

SRC="$BUILD_ROOT/v$VERSION"
ARTIFACT="$BUILD_ROOT/tccd-$VERSION"

log "TCC version: $VERSION"
log "Patch:       $PATCH_FILE"
log "Source:      $SRC"
log "Artifact:    $ARTIFACT"

if [ "$DRY_RUN" -eq 1 ]; then
    log "Would clone $REPO_URL (tag v$VERSION)"
    log "Would apply $PATCH_FILE"
    log "Would run: npm ci --ignore-scripts"
    log "Would run: npx --no-install node-gyp rebuild --release"
    log "Would run: npm run build-service-prod"
    if [ "$BUILD_ONLY" -eq 1 ]; then
        log "Would stop after building (--build-only)"
    else
        log "Would back up $TCCD to tccd.bak-<timestamp>"
        log "Would install $ARTIFACT and restart tccd"
    fi
    exit 0
fi

mkdir -p "$BUILD_ROOT"
if [ -e "$SRC" ]; then
    log "Removing old build tree: $SRC"
    rm -rf "$SRC"
fi

log "Cloning TCC v$VERSION..."
git clone --depth=1 --branch "v$VERSION" "$REPO_URL" "$SRC"

cd "$SRC"
log "Applying patch..."
if ! git apply --3way "$PATCH_FILE"; then
    die "patch failed to apply; source tree left at $SRC"
fi

log "Installing npm dependencies (scripts disabled)..."
npm ci --ignore-scripts --no-audit --no-fund

log "Building native TuxedoIOAPI module..."
npx --no-install node-gyp rebuild --release

log "Building tccd..."
npm run build-service-prod

BUILT="$SRC/dist/tuxedo-control-center/data/service/tccd"
[ -x "$BUILT" ] || die "build did not produce $BUILT"
cp -f "$BUILT" "$ARTIFACT"
chmod 755 "$ARTIFACT"
log "Built: $ARTIFACT"
"$ARTIFACT" --version | head -n 1

if [ "$BUILD_ONLY" -eq 1 ]; then
    log "Build-only requested; not installing."
    if [ "$KEEP_BUILD" -eq 0 ]; then
        rm -rf "$SRC"
    fi
    exit 0
fi

[ -x "$TCCD" ] || die "tccd not found: $TCCD"

BACKUP="$TCCD.bak.$(date +%Y%m%d-%H%M%S)"
log "Backing up current tccd to $BACKUP"
run_root cp -a "$TCCD" "$BACKUP"

log "Installing patched tccd..."
run_root install -m 755 "$ARTIFACT" "$TCCD"
run_root systemctl restart tccd

for _ in $(seq 1 20); do
    systemctl is-active --quiet tccd && break
    sleep 0.5
done
systemctl is-active --quiet tccd || die "tccd did not start; rollback with: $0 --rollback"

NEW_VERSION=$(detect_version || true)
if [ "$NEW_VERSION" = "$VERSION" ]; then
    log "tccd is running version $NEW_VERSION"
else
    warn "installed version is ${NEW_VERSION:-unknown}, expected $VERSION"
fi

verify_temperatures() {
    command -v gdbus >/dev/null 2>&1 || return 0
    command -v busctl >/dev/null 2>&1 || return 0
    command -v python3 >/dev/null 2>&1 || return 0

    local status enabled=0 json
    status=$(gdbus call --system --dest com.tuxedocomputers.tccd \
        --object-path /com/tuxedocomputers/tccd \
        --method com.tuxedocomputers.tccd.GetSensorDataCollectionStatus \
        2>/dev/null || true)
    case "$status" in
        *true*) enabled=1 ;;
        *false*) enabled=0 ;;
        *) return 0 ;;
    esac

    if [ "$enabled" -eq 0 ]; then
        busctl --system call com.tuxedocomputers.tccd \
            /com/tuxedocomputers/tccd \
            com.tuxedocomputers.tccd SetSensorDataCollectionStatus b true \
            >/dev/null 2>&1 || return 0
        sleep 2
    fi

    json=$(gdbus call --system --dest com.tuxedocomputers.tccd \
        --object-path /com/tuxedocomputers/tccd \
        --method com.tuxedocomputers.tccd.GetFanDataJSON 2>/dev/null || true)

    if [ -n "$json" ]; then
        if python3 - "$json" <<'PY'
import ast
import json
import sys

try:
    value = ast.literal_eval(sys.argv[1])[0]
    data = json.loads(value)
    cpu = data["cpu"]["temp"]["data"]
    gpu = data["gpu1"]["temp"]["data"]
except Exception as exc:
    print(f"could not parse TCC fan data: {exc}", file=sys.stderr)
    sys.exit(2)

print(f"TCC temperatures: CPU {cpu} °C, dGPU {gpu} °C")
if cpu <= 1 or gpu <= 1:
    print("temperatures still look invalid", file=sys.stderr)
    sys.exit(1)
PY
        then
            log "Temperature check passed."
        else
            warn "temperature check failed; open the TCC dashboard and inspect GetFanDataJSON"
        fi
    fi

    if [ "$enabled" -eq 0 ]; then
        busctl --system call com.tuxedocomputers.tccd \
            /com/tuxedocomputers/tccd \
            com.tuxedocomputers.tccd SetSensorDataCollectionStatus b false \
            >/dev/null 2>&1 || true
    fi
}

verify_temperatures

if [ "$KEEP_BUILD" -eq 0 ]; then
    rm -rf "$SRC"
fi

log "Done. Backup: $BACKUP"
log "If something goes wrong: $0 --rollback"
