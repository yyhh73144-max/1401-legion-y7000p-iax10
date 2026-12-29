#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
FIND_OCBOOT="$SCRIPT_DIR/find_ocboot.py"

DRY_RUN=0
QUIET=0
EFI_MOUNT=""
BACKUP_OC=""
BACKUP_DIR="$REPO_ROOT/backups"

usage() {
    cat <<'EOF'
Usage: rollback-polling.sh [options]

Options:
  --dry-run             Verify backup and show checksums without modifying EFI config
  --efi <mount>         Explicit OCBOOT mount point (auto-discovered via diskutil if omitted)
  --backup <dir>        Backup OC directory containing config.plist (defaults to latest OC-before-polling-*/OC)
  --backup-dir <dir>    Directory searched for backups (default: <repo>/backups)
  --quiet               Suppress non-error output
  -h, --help            Show this help

Notes:
  - Never runs sudo or reboots automatically.
  - Never touches /Library/Extensions or AuxKC.
EOF
}

log() {
    if [ "$QUIET" -eq 0 ]; then
        printf '%s\n' "$*"
    fi
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --efi)
            if [ "$#" -lt 2 ]; then
                echo "error: --efi requires a path" >&2
                exit 2
            fi
            EFI_MOUNT="$2"
            shift 2
            ;;
        --backup)
            if [ "$#" -lt 2 ]; then
                echo "error: --backup requires a path" >&2
                exit 2
            fi
            BACKUP_OC="$2"
            shift 2
            ;;
        --backup-dir)
            if [ "$#" -lt 2 ]; then
                echo "error: --backup-dir requires a path" >&2
                exit 2
            fi
            BACKUP_DIR="$2"
            shift 2
            ;;
        --quiet)
            QUIET=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [ -z "$BACKUP_OC" ]; then
    LATEST=""
    if [ -d "$BACKUP_DIR" ]; then
        for cand in "$BACKUP_DIR"/OC-before-polling-*/OC; do
            if [ -f "$cand/config.plist" ]; then
                LATEST="$cand"
            fi
        done
    fi
    if [ -z "$LATEST" ]; then
        echo "error: no OC-before-polling-*/OC backup found in $BACKUP_DIR; pass --backup <dir>" >&2
        exit 1
    fi
    BACKUP_OC="$LATEST"
fi

BACKUP_CONFIG="$BACKUP_OC/config.plist"
if [ ! -f "$BACKUP_CONFIG" ]; then
    echo "error: backup config.plist not found at $BACKUP_CONFIG" >&2
    exit 1
fi

plutil -lint "$BACKUP_CONFIG" >/dev/null
BACKUP_SHA="$(shasum -a 256 "$BACKUP_CONFIG" | awk '{print $1}')"

if [ -z "$EFI_MOUNT" ]; then
    EFI_MOUNT="$(python3 "$FIND_OCBOOT")"
fi

TARGET_CONFIG="$EFI_MOUNT/EFI/OC/config.plist"
if [ ! -f "$TARGET_CONFIG" ]; then
    echo "error: target config.plist not found at $TARGET_CONFIG" >&2
    exit 1
fi

CURRENT_SHA="$(shasum -a 256 "$TARGET_CONFIG" | awk '{print $1}')"

if [ "$DRY_RUN" -eq 1 ]; then
    log "[dry-run] Would restore $BACKUP_CONFIG -> $TARGET_CONFIG"
    log "[dry-run]   current sha256: $CURRENT_SHA"
    log "[dry-run]   backup  sha256: $BACKUP_SHA"
    log "[dry-run] No files modified."
    exit 0
fi

if [ ! -w "$TARGET_CONFIG" ]; then
    echo "error: $TARGET_CONFIG is not writable by current user" >&2
    exit 1
fi

if [ "$CURRENT_SHA" = "$BACKUP_SHA" ]; then
    log "Target already matches backup (sha256: $CURRENT_SHA); nothing to do."
    exit 0
fi

STAMP="$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BACKUP_DIR"
PRE_ROLLBACK="$BACKUP_DIR/config.plist.pre-rollback-$STAMP"
cp "$TARGET_CONFIG" "$PRE_ROLLBACK"
log "Saved pre-rollback copy: $PRE_ROLLBACK (sha256: $CURRENT_SHA)"

TARGET_DIR="$(dirname "$TARGET_CONFIG")"
TMP_CONFIG="$(mktemp "$TARGET_DIR/.config.plist.rollback.XXXXXX")"
trap 'rm -f "$TMP_CONFIG"' EXIT
cp "$BACKUP_CONFIG" "$TMP_CONFIG"
plutil -lint "$TMP_CONFIG" >/dev/null
python3 - "$TARGET_CONFIG" "$TMP_CONFIG" <<'PY'
import os, stat, sys
orig_mode = stat.S_IMODE(os.stat(sys.argv[1]).st_mode)
os.chmod(sys.argv[2], orig_mode)
with open(sys.argv[2], "r+b") as fh:
    os.fsync(fh.fileno())
os.replace(sys.argv[2], sys.argv[1])
PY
trap - EXIT

RESTORED_SHA="$(shasum -a 256 "$TARGET_CONFIG" | awk '{print $1}')"
if [ "$RESTORED_SHA" != "$BACKUP_SHA" ]; then
    echo "error: restored SHA-256 mismatch ($RESTORED_SHA != $BACKUP_SHA)" >&2
    exit 1
fi
plutil -lint "$TARGET_CONFIG" >/dev/null

log "Rolled back successfully: $TARGET_CONFIG"
log "  restored sha256: $RESTORED_SHA"
log "No reboot performed. Reboot manually when ready."
