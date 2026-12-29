#!/bin/bash
set -euo pipefail

# Restores a SHA-256 verified VoodooI2C.kext backup to <ocboot>/EFI/OC/Kexts/VoodooI2C.kext.
# Supports --dry-run (strictly read-only). NEVER touches config.plist, /Library/, or AuxKC.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DRY_RUN=0
QUIET=0
OCBOOT="/Volumes/OCBOOT"
BACKUP_ROOT="${SCRIPT_DIR}/backups"
BACKUP_DIR=""

usage() {
    cat <<'EOF'
Usage: rollback-voodooi2c-fix.sh [options]

Options:
  --dry-run             Verify backup integrity and print planned restore without writing.
  --backup <path>       Specific backup directory containing VoodooI2C.kext and SHA256SUMS.
  --backup-dir <path>   Parent backups directory to search if --backup is omitted.
  --ocboot <path>       Mount point of OCBOOT EFI volume (default: /Volumes/OCBOOT).
  --quiet               Reduce informational output.
  -h, --help            Show this help message.
EOF
}

log() {
    if [ "$QUIET" -eq 0 ]; then
        printf '%s\n' "$*"
    fi
}

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --backup)
            [ $# -ge 2 ] || die "--backup requires an argument"
            BACKUP_DIR="$2"
            shift 2
            ;;
        --backup-dir)
            [ $# -ge 2 ] || die "--backup-dir requires an argument"
            BACKUP_ROOT="$2"
            shift 2
            ;;
        --ocboot)
            [ $# -ge 2 ] || die "--ocboot requires an argument"
            OCBOOT="$2"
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
            die "unknown option: $1"
            ;;
    esac
done

if [ -z "$BACKUP_DIR" ]; then
    [ -d "$BACKUP_ROOT" ] || die "backup directory not found: $BACKUP_ROOT"
    BACKUP_DIR="$(ls -1dt "${BACKUP_ROOT}"/voodooi2c-backup-* 2>/dev/null | head -n 1 || true)"
    [ -n "$BACKUP_DIR" ] || die "no voodooi2c-backup-* found in ${BACKUP_ROOT}"
fi

BACKUP_KEXT="${BACKUP_DIR}/VoodooI2C.kext"
BACKUP_SUMS="${BACKUP_DIR}/SHA256SUMS"
BACKUP_BIN="${BACKUP_KEXT}/Contents/MacOS/VoodooI2C"

[ -d "$BACKUP_KEXT" ] || die "backup kext not found: $BACKUP_KEXT"
[ -f "$BACKUP_SUMS" ] || die "backup SHA256SUMS not found: $BACKUP_SUMS"
[ -f "$BACKUP_BIN" ] || die "backup binary not found: $BACKUP_BIN"

# Refuse to restore a tampered or corrupted backup
(cd "$BACKUP_DIR" && shasum -a 256 -c SHA256SUMS >/dev/null) \
    || die "backup failed SHA256SUMS verification: $BACKUP_DIR"

KEXTS_DIR="${OCBOOT}/EFI/OC/Kexts"
TARGET_KEXT="${KEXTS_DIR}/VoodooI2C.kext"
TARGET_BIN="${TARGET_KEXT}/Contents/MacOS/VoodooI2C"

[ -d "$KEXTS_DIR" ] || die "OCBOOT Kexts directory not found: $KEXTS_DIR"

BACKUP_SHA="$(shasum -a 256 "$BACKUP_BIN" | awk '{print $1}')"
BACKUP_UUID="$(otool -l "$BACKUP_BIN" | awk '/cmd LC_UUID/{f=1} f&&/uuid/{print $2; exit}')"
CURRENT_SHA="missing"
CURRENT_UUID="missing"
if [ -f "$TARGET_BIN" ]; then
    CURRENT_SHA="$(shasum -a 256 "$TARGET_BIN" | awk '{print $1}')"
    CURRENT_UUID="$(otool -l "$TARGET_BIN" | awk '/cmd LC_UUID/{f=1} f&&/uuid/{print $2; exit}')"
fi

log "=== VoodooI2C Rollback ==="
log "Target OCBOOT : ${OCBOOT}"
log "Backup source : ${BACKUP_DIR}"
log "Current binary: ${CURRENT_SHA} (UUID ${CURRENT_UUID})"
log "Backup binary : ${BACKUP_SHA} (UUID ${BACKUP_UUID})"
log "Backup digest : VERIFIED"

if [ "$DRY_RUN" -eq 1 ]; then
    log "Mode          : DRY-RUN (no files written; ${OCBOOT} untouched)"
    exit 0
fi

TMP_RESTORE="${KEXTS_DIR}/.VoodooI2C.kext.restore.$$"
TMP_OLD="${KEXTS_DIR}/.VoodooI2C.kext.pre-rollback.$$"
cleanup_tmp() {
    rm -rf "$TMP_RESTORE" 2>/dev/null || true
}
trap cleanup_tmp EXIT

rm -rf "$TMP_RESTORE" "$TMP_OLD"
COPYFILE_DISABLE=1 cp -pR "$BACKUP_KEXT" "$TMP_RESTORE"
find "$TMP_RESTORE" -name '._*' -delete 2>/dev/null || true

# Verify restored copy on target filesystem before atomic swap
python3 - "$BACKUP_SUMS" "$TMP_RESTORE" <<'PY'
import hashlib, os, sys
sums_file, kext_dir = sys.argv[1:]
with open(sums_file, "r", encoding="utf-8") as fh:
    for raw in fh:
        line = raw.strip()
        if not line:
            continue
        expected, rel = line.split(None, 1)
        if not rel.startswith("VoodooI2C.kext/"):
            raise SystemExit(f"error: unexpected manifest entry: {rel}")
        sub = rel[len("VoodooI2C.kext/"):]
        path = os.path.join(kext_dir, sub)
        if not os.path.isfile(path):
            raise SystemExit(f"error: missing copied file: {path}")
        h = hashlib.sha256()
        with open(path, "rb") as bf:
            for ch in iter(lambda: bf.read(65536), b""):
                h.update(ch)
        if h.hexdigest() != expected:
            raise SystemExit(f"error: checksum mismatch on target restore copy: {rel}")
PY

if [ -d "$TARGET_KEXT" ]; then
    mv "$TARGET_KEXT" "$TMP_OLD"
fi
if ! mv "$TMP_RESTORE" "$TARGET_KEXT"; then
    if [ -d "$TMP_OLD" ]; then
        mv "$TMP_OLD" "$TARGET_KEXT" 2>/dev/null || true
    fi
    die "failed to swap restored VoodooI2C.kext into place"
fi
rm -rf "$TMP_OLD"
trap - EXIT

(cd "$KEXTS_DIR" && shasum -a 256 -c "$BACKUP_SUMS" >/dev/null) \
    || die "post-rollback verification failed!"

log "Restored cleanly: ${TARGET_KEXT}"
log "Verified SHA256 : ${BACKUP_SHA} (UUID ${BACKUP_UUID})"
log "Next step       : Reboot macOS to load restored VoodooI2C.kext."
