#!/usr/bin/env bash
# =============================================================================
# extract-dmic-fw.sh — Wrapper around dmic/tools/extract_firmware.py
# Extracts required Intel SST/OED firmware & topology into gitignored
# local-firmware/ (strictly read-only on the Windows volume).
#
# Usage:
#   scripts/extract-dmic-fw.sh [--source <win-mount>] [--dest <dir>]
#                              [--manifest <path>] [--check | --verify-only]
#                              [--include-optional] [--quiet]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PY="${PYTHON3:-/usr/bin/python3}"
EXTRACTOR="$REPO_ROOT/dmic/tools/extract_firmware.py"
DEFAULT_SOURCE="/Volumes/Win11Pro X64"
DEFAULT_DEST="$REPO_ROOT/local-firmware"
DEFAULT_MANIFEST="$REPO_ROOT/dmic/firmware-manifest.json"

WIN_SOURCE="$DEFAULT_SOURCE"
FW_DEST="$DEFAULT_DEST"
MANIFEST="$DEFAULT_MANIFEST"
MODE=""
EXTRA_ARGS=()

usage() {
  cat <<'EOF'
Usage: scripts/extract-dmic-fw.sh [options]

Options:
  --source <win-mount>  Path to mounted Windows 11 partition (read-only).
                        Default: /Volumes/Win11Pro X64
  --dest <dir>          Output directory for extracted firmware (gitignored).
                        Default: <repo>/local-firmware
  --manifest <path>     Path to firmware-manifest.json.
                        Default: <repo>/dmic/firmware-manifest.json
  --check               Verify extracted files in --dest (read-only).
  --verify-only         Verify source DriverStore files in --source (no writes).
  --include-optional    Also extract/check optional entries from manifest.
  --quiet               Reduce output verbosity.
  -h, --help            Show this help message.

Safety:
  - Strictly read-only on the Windows partition.
  - Never commits proprietary binaries (local-firmware/ is gitignored).
  - Refuses forbidden destinations (/Volumes/Win11*, /Volumes/OCBOOT, /Library/Extensions, /System).
  - Never runs sudo and never reboots.
EOF
}

die() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

guard_dest_path() {
  local p="$1"
  local norm
  norm="$("$PY" -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$p")"
  case "$norm" in
    "/Volumes/Win11Pro X64"|"/Volumes/Win11Pro X64"/*|\
    /Volumes/OCBOOT|/Volumes/OCBOOT/*|\
    /Library/Extensions|/Library/Extensions/*|\
    /Library/KernelCollections|/Library/KernelCollections/*|\
    /System|/System/*|*AuxiliaryKernelExtensions*)
      die "Refusing forbidden --dest path: $norm" ;;
  esac
}

while [ $# -gt 0 ]; do
  case "$1" in
    --source)
      [ $# -ge 2 ] || die "--source requires a path argument"
      WIN_SOURCE="$2"; shift ;;
    --dest)
      [ $# -ge 2 ] || die "--dest requires a path argument"
      FW_DEST="$2"; shift ;;
    --manifest)
      [ $# -ge 2 ] || die "--manifest requires a path argument"
      MANIFEST="$2"; shift ;;
    --check)
      [ -z "$MODE" ] || [ "$MODE" = "--check" ] || die "Cannot combine --check and --verify-only"
      MODE="--check" ;;
    --verify-only)
      [ -z "$MODE" ] || [ "$MODE" = "--verify-only" ] || die "Cannot combine --check and --verify-only"
      MODE="--verify-only" ;;
    --include-optional|--quiet)
      EXTRA_ARGS+=("$1") ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      die "Unknown option: $1 (try --help)" ;;
  esac
  shift
done

[ -x "$PY" ] || die "python3 not found at $PY"
[ -f "$EXTRACTOR" ] || die "Extractor script not found: $EXTRACTOR"
[ -f "$MANIFEST" ] || die "Manifest not found: $MANIFEST"

CMD=("$PY" "$EXTRACTOR" --manifest "$MANIFEST")

case "$MODE" in
  --check)
    guard_dest_path "$FW_DEST"
    CMD+=(--dest "$FW_DEST" --check) ;;
  --verify-only)
    [ -d "$WIN_SOURCE" ] || die "Windows mount not found (read-only required): $WIN_SOURCE"
    CMD+=(--source "$WIN_SOURCE" --verify-only) ;;
  "")
    guard_dest_path "$FW_DEST"
    [ -d "$WIN_SOURCE" ] || die "Windows mount not found (read-only required): $WIN_SOURCE"
    CMD+=(--source "$WIN_SOURCE" --dest "$FW_DEST") ;;
esac

CMD+=("${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}")
exec "${CMD[@]}"
