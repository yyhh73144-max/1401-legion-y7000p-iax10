#!/bin/bash
set -euo pipefail

# Staged installer for the patched VoodooI2C.kext (v2.9.1 wake IRQ/UAF deadlock fix).
# Operates ONLY on <ocboot>/EFI/OC/Kexts/VoodooI2C.kext; NEVER touches config.plist, /Library/, or AuxKC.
# Supports --dry-run (strictly read-only) and creates a SHA-256 verified backup before atomic swap.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
STAGED_DIR="${SCRIPT_DIR}/staged"
STAGED_KEXT="${STAGED_DIR}/VoodooI2C.kext"
STAGED_SUMS="${STAGED_DIR}/SHA256SUMS"

DRY_RUN=0
QUIET=0
OCBOOT="/Volumes/OCBOOT"
BACKUP_ROOT="${SCRIPT_DIR}/backups"

usage() {
    cat <<'EOF'
Usage: apply-voodooi2c-fix.sh [options]

Options:
  --dry-run             Verify staged bundle and target OCBOOT without writing anything.
  --ocboot <path>       Mount point of OCBOOT EFI volume (default: /Volumes/OCBOOT).
  --backup-dir <path>   Directory for timestamped backups (default: <script_dir>/backups).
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
        --ocboot)
            [ $# -ge 2 ] || die "--ocboot requires an argument"
            OCBOOT="$2"
            shift 2
            ;;
        --backup-dir)
            [ $# -ge 2 ] || die "--backup-dir requires an argument"
            BACKUP_ROOT="$2"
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

[ -d "$STAGED_KEXT" ] || die "staged kext missing: $STAGED_KEXT (run build-voodooi2c.sh first)"
[ -f "$STAGED_SUMS" ] || die "staged checksum file missing: $STAGED_SUMS"

# Verify staged bundle integrity before touching anything
(cd "$STAGED_DIR" && shasum -a 256 -c SHA256SUMS >/dev/null) \
    || die "staged VoodooI2C.kext failed SHA256SUMS verification"

KEXTS_DIR="${OCBOOT}/EFI/OC/Kexts"
TARGET_KEXT="${KEXTS_DIR}/VoodooI2C.kext"
TARGET_BIN="${TARGET_KEXT}/Contents/MacOS/VoodooI2C"
STAGED_BIN="${STAGED_KEXT}/Contents/MacOS/VoodooI2C"
CONFIG_PLIST="${OCBOOT}/EFI/OC/config.plist"

[ -d "$KEXTS_DIR" ] || die "OCBOOT Kexts directory not found: $KEXTS_DIR"
[ -d "$TARGET_KEXT" ] || die "live VoodooI2C.kext not found: $TARGET_KEXT"
[ -f "$TARGET_BIN" ] || die "live VoodooI2C binary not found: $TARGET_BIN"
[ -f "$CONFIG_PLIST" ] || die "OpenCore config.plist not found: $CONFIG_PLIST"

# Sanity-check Mach-O header and zero ___x86_return_thunk in staged binary
otool -hv "$STAGED_BIN" | grep -q KEXTBUNDLE || die "staged binary is not MH_KEXT_BUNDLE"
if nm -u "$STAGED_BIN" | grep -q '___x86_return_thunk'; then
    die "staged binary references forbidden ___x86_return_thunk"
fi

# Verify staged PlugIns match live PlugIns byte-for-byte (no accidental plugin drift)
python3 - "${TARGET_KEXT}/Contents/PlugIns" "${STAGED_KEXT}/Contents/PlugIns" <<'PY'
import hashlib, os, sys
live_p, staged_p = sys.argv[1:]
def hashes(root):
    out = {}
    for dp, _, fns in os.walk(root):
        for fn in fns:
            if fn.startswith("._"):
                continue
            p = os.path.join(dp, fn)
            rel = os.path.relpath(p, root)
            h = hashlib.sha256()
            with open(p, "rb") as fh:
                for ch in iter(lambda: fh.read(65536), b""):
                    h.update(ch)
            out[rel] = h.hexdigest()
    return out
lh, sh = hashes(live_p), hashes(staged_p)
if lh != sh:
    raise SystemExit("error: staged Contents/PlugIns differs from target OCBOOT Contents/PlugIns")
PY

LIVE_SHA="$(shasum -a 256 "$TARGET_BIN" | awk '{print $1}')"
LIVE_UUID="$(otool -l "$TARGET_BIN" | awk '/cmd LC_UUID/{f=1} f&&/uuid/{print $2; exit}')"
STAGED_SHA="$(shasum -a 256 "$STAGED_BIN" | awk '{print $1}')"
STAGED_UUID="$(otool -l "$STAGED_BIN" | awk '/cmd LC_UUID/{f=1} f&&/uuid/{print $2; exit}')"

log "=== VoodooI2C S3 Wake Deadlock Fix Installer ==="
log "Target OCBOOT : ${OCBOOT}"
log "Live binary   : ${LIVE_SHA} (UUID ${LIVE_UUID})"
log "Staged binary : ${STAGED_SHA} (UUID ${STAGED_UUID})"
log "PlugIns parity: VERIFIED (byte-identical)"

if [ "$DRY_RUN" -eq 1 ]; then
    log "Mode          : DRY-RUN (no files written; ${OCBOOT} untouched)"
    if [ "$LIVE_SHA" = "$STAGED_SHA" ]; then
        log "Status        : target already matches staged VoodooI2C.kext"
    else
        log "Planned backup: ${BACKUP_ROOT}/voodooi2c-backup-<timestamp>/VoodooI2C.kext"
        log "Planned swap  : atomic replace ${TARGET_KEXT}"
    fi
    exit 0
fi

if [ "$LIVE_SHA" = "$STAGED_SHA" ]; then
    log "Target VoodooI2C.kext already matches staged binary; nothing to apply."
    exit 0
fi

STAMP="$(date '+%Y%m%d-%H%M%S')"
BACKUP_DIR="${BACKUP_ROOT}/voodooi2c-backup-${STAMP}"
i=0
while [ -e "$BACKUP_DIR" ]; do
    i=$((i + 1))
    BACKUP_DIR="${BACKUP_ROOT}/voodooi2c-backup-${STAMP}-${i}"
done
mkdir -p "$BACKUP_DIR"

# Step 1: Back up live VoodooI2C.kext with full SHA-256 manifest
COPYFILE_DISABLE=1 cp -pR "$TARGET_KEXT" "${BACKUP_DIR}/VoodooI2C.kext"
find "${BACKUP_DIR}/VoodooI2C.kext" -name '._*' -delete 2>/dev/null || true

(
    cd "$BACKUP_DIR"
    find "VoodooI2C.kext" -type f | LC_ALL=C sort | while IFS= read -r relpath; do
        shasum -a 256 "$relpath"
    done
) > "${BACKUP_DIR}/SHA256SUMS"

cat > "${BACKUP_DIR}/metadata.txt" <<EOF
timestamp=${STAMP}
source=${TARGET_KEXT}
live_binary_sha256=${LIVE_SHA}
live_binary_uuid=${LIVE_UUID}
staged_binary_sha256=${STAGED_SHA}
staged_binary_uuid=${STAGED_UUID}
EOF

(cd "$BACKUP_DIR" && shasum -a 256 -c SHA256SUMS >/dev/null) \
    || die "backup verification failed in ${BACKUP_DIR}; aborting without modifying OCBOOT"
log "Backup verified: ${BACKUP_DIR}"

# Step 2: Copy staged bundle onto target filesystem and verify BEFORE swap
TMP_NEW="${KEXTS_DIR}/.VoodooI2C.kext.new.$$"
TMP_OLD="${KEXTS_DIR}/.VoodooI2C.kext.old.$$"
cleanup_tmp() {
    rm -rf "$TMP_NEW" 2>/dev/null || true
}
trap cleanup_tmp EXIT

rm -rf "$TMP_NEW" "$TMP_OLD"
COPYFILE_DISABLE=1 cp -pR "$STAGED_KEXT" "$TMP_NEW"
find "$TMP_NEW" -name '._*' -delete 2>/dev/null || true

# Verify staged copy on target filesystem against staged/SHA256SUMS
python3 - "$STAGED_SUMS" "$TMP_NEW" <<'PY'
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
            raise SystemExit(f"error: checksum mismatch on target copy: {rel}")
PY

# Step 3: Atomic directory swap with automatic rollback on failure
mv "$TARGET_KEXT" "$TMP_OLD"
if ! mv "$TMP_NEW" "$TARGET_KEXT"; then
    mv "$TMP_OLD" "$TARGET_KEXT" 2>/dev/null || true
    die "failed to move new VoodooI2C.kext into place; restored original"
fi
rm -rf "$TMP_OLD"
trap - EXIT

# Step 4: Final post-swap verification of live target against staged/SHA256SUMS
(cd "$KEXTS_DIR" && shasum -a 256 -c "$STAGED_SUMS" >/dev/null) \
    || die "post-swap verification failed! Restore immediately with rollback-voodooi2c-fix.sh --backup ${BACKUP_DIR}"

log "Applied cleanly: ${TARGET_KEXT}"
log "Verified SHA256: ${STAGED_SHA} (UUID ${STAGED_UUID})"
log "Rollback cmd   : ${SCRIPT_DIR}/rollback-voodooi2c-fix.sh --backup \"${BACKUP_DIR}\" --ocboot \"${OCBOOT}\""
log "Next step      : Reboot macOS to load patched VoodooI2C.kext from OpenCore."
