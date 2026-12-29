#!/bin/bash
# ============================================================================
# Install NVRMFB 3.4.1 v3 12-bit eDP backlight patch (CSOT MNG007DA6-2).
#
# Replaces NVRMBacklightHandler::applyFire write plan (0xfa3..0x102c, 138 B)
# with monotonic 12-bit mapping V = 61 + round((p - 5) * 4034 / 95) in [61..4095]
# (DPCD 0x722 = MSB, 0x723 = LSB). Never auto-reboots.
#
# Usage:
#   ./install-brightness.sh --dry-run
#   sudo ./install-brightness.sh
# ============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PY=/usr/bin/python3
PATCHER="$HERE/patch_nvrmfb.py"
KEXT=/Library/Extensions/NVRMFB.kext
BIN="$KEXT/Contents/MacOS/NVRMFB"
AUXKC=/Library/KernelCollections/AuxiliaryKernelExtensions.kc
BACKUP_ROOT="$HERE/backup"
REQUIRED_KEXTS=(NVRM NVAccel NVRMFB NVRMAGDC NMTrustList NMXAudio)
DRY_RUN=0

usage() {
    cat <<EOF
Usage: $0 [--dry-run] [--backup-dir <dir>]
  --dry-run            Inspect live binaries and AuxKC without writing anything (no sudo required)
  --backup-dir <dir>   Override backup directory (default: $BACKUP_ROOT/<timestamp>)
EOF
}

BACKUP_DIR=""
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --backup-dir)
            [ $# -ge 2 ] || { echo "ERROR: --backup-dir requires an argument" >&2; exit 2; }
            BACKUP_DIR="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERROR: unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

log() { printf '%s\n' "$*"; }
die() { printf '\n[ERROR] %s\n' "$*" >&2; exit 1; }

[ -x "$PY" ] || die "missing $PY"
[ -f "$PATCHER" ] || die "missing $PATCHER"
[ -f "$BIN" ] || die "missing $BIN (is NullMoth 3.4.1 installed?)"

# Collect /Library/NullMoth/kexts/*/NVRMFB.kext copies (may be unreadable without root)
NULLMOTH_COPIES=()
if [ -r /Library/NullMoth/kexts ] && [ -x /Library/NullMoth/kexts ]; then
    while IFS= read -r p; do
        [ -n "$p" ] && NULLMOTH_COPIES+=("$p")
    done < <(find /Library/NullMoth/kexts -maxdepth 2 -type d -name NVRMFB.kext 2>/dev/null | sort || true)
fi

if [ "$DRY_RUN" -eq 1 ]; then
    log "=== install-brightness.sh --dry-run (read-only) ==="
    "$PY" "$PATCHER" --dry-run --input "$BIN" || die "dry-run check failed on $BIN"
    if [ "${#NULLMOTH_COPIES[@]}" -gt 0 ]; then
        for kc in "${NULLMOTH_COPIES[@]}"; do
            log "--- checking NullMoth backup copy: $kc ---"
            "$PY" "$PATCHER" --dry-run --input "$kc/Contents/MacOS/NVRMFB" \
                || die "dry-run check failed on $kc"
        done
    else
        log "note: /Library/NullMoth/kexts not readable without sudo (will also patch copies when run with sudo)"
    fi
    if [ -f "$AUXKC" ]; then
        log "--- current AuxKC com.nullmoth.* components ---"
        kmutil inspect -a x86_64 -A "$AUXKC" 2>/dev/null | grep 'com\.nullmoth\.' | sort || log "(kmutil inspect returned no entries)"
    fi
    log "dry-run: OK (no files modified; real install requires sudo and manual reboot after approval)"
    exit 0
fi

[ "$(id -u)" -eq 0 ] || die "must run as root (use: sudo bash \"$0\")"
[ -f "$AUXKC" ] || die "missing $AUXKC"

# Pre-flight validate live binary (and NullMoth copies) BEFORE mutating anything
log "=== Pre-flight verification ==="
"$PY" "$PATCHER" --dry-run --input "$BIN" || die "pre-flight failed on $BIN"
for kc in ${NULLMOTH_COPIES[@]+"${NULLMOTH_COPIES[@]}"}; do
    [ -f "$kc/Contents/MacOS/NVRMFB" ] || continue
    "$PY" "$PATCHER" --dry-run --input "$kc/Contents/MacOS/NVRMFB" \
        || die "pre-flight failed on $kc"
done

STAMP="$(date +%Y%m%d-%H%M%S)"
if [ -z "$BACKUP_DIR" ]; then
    BACKUP_DIR="$BACKUP_ROOT/$STAMP"
fi
mkdir -p "$BACKUP_DIR"
LOG="$BACKUP_DIR/kmutil-install.log"
MANIFEST="$BACKUP_DIR/patched_paths.txt"
: > "$MANIFEST"

log "=== Backing up to $BACKUP_DIR ==="
cp -Rp "$KEXT" "$BACKUP_DIR/NVRMFB.kext.orig"
cp -p "$AUXKC" "$BACKUP_DIR/AuxiliaryKernelExtensions.kc.orig"
printf '%s|%s\n' "$BIN" "$BACKUP_DIR/NVRMFB.kext.orig/Contents/MacOS/NVRMFB" >> "$MANIFEST"

for kc in ${NULLMOTH_COPIES[@]+"${NULLMOTH_COPIES[@]}"}; do
    b="$kc/Contents/MacOS/NVRMFB"
    [ -f "$b" ] || continue
    safe="$(printf '%s' "$kc" | sed 's|^/||; s|/|_|g')"
    cp -Rp "$kc" "$BACKUP_DIR/${safe}.orig"
    printf '%s|%s\n' "$b" "$BACKUP_DIR/${safe}.orig/Contents/MacOS/NVRMFB" >> "$MANIFEST"
done

restore_all() {
    log "[ROLLBACK] Restoring original kexts and AuxKC from $BACKUP_DIR ..."
    rm -rf "$KEXT"
    cp -Rp "$BACKUP_DIR/NVRMFB.kext.orig" "$KEXT"
    chown -R root:wheel "$KEXT"
    chmod -R go-w "$KEXT"
    for kc in ${NULLMOTH_COPIES[@]+"${NULLMOTH_COPIES[@]}"}; do
        safe="$(printf '%s' "$kc" | sed 's|^/||; s|/|_|g')"
        if [ -d "$BACKUP_DIR/${safe}.orig" ]; then
            rm -rf "$kc"
            cp -Rp "$BACKUP_DIR/${safe}.orig" "$kc"
            chown -R root:wheel "$kc"
            chmod -R go-w "$kc"
        fi
    done
    cp -p "$BACKUP_DIR/AuxiliaryKernelExtensions.kc.orig" "$AUXKC"
    sync
    log "[ROLLBACK] Done."
}

# Record AuxKC component list before rebuild
kmutil inspect -a x86_64 -A "$AUXKC" 2>/dev/null | awk '/^com\./ {print $1}' | sort > "$BACKUP_DIR/kexts-before.txt"

log "=== Patching NVRMFB binaries to v3 ==="
if ! "$PY" "$PATCHER" --input "$BIN"; then
    restore_all
    die "failed patching $BIN (rolled back)"
fi
chown root:wheel "$BIN"
chmod 0755 "$BIN"

for kc in ${NULLMOTH_COPIES[@]+"${NULLMOTH_COPIES[@]}"}; do
    b="$kc/Contents/MacOS/NVRMFB"
    [ -f "$b" ] || continue
    if ! "$PY" "$PATCHER" --input "$b"; then
        restore_all
        die "failed patching $b (rolled back)"
    fi
    chown root:wheel "$b"
    chmod 0755 "$b"
done

log "=== Rebuilding AuxiliaryKernelExtensions.kc ==="
K=/System/Library/Kernels/kernel
KA=(--allow-missing-kdk)
[ -f "$K" ] && KA+=(--kernel "$K")
if ! kmutil create -n aux --volume-root / "${KA[@]}" \
    -B /System/Library/KernelCollections/BootKernelExtensions.kc \
    -S /System/Library/KernelCollections/SystemKernelExtensions.kc \
    --repository /Library/Extensions \
    -A "$AUXKC" -z > "$LOG" 2>&1; then
    tail -n 25 "$LOG" >&2 || true
    restore_all
    die "kmutil create failed (rolled back; see $LOG)"
fi

INS="$(kmutil inspect -a x86_64 -A "$AUXKC" 2>/dev/null || true)"
printf '%s\n' "$INS" | awk '/^com\./ {print $1}' | sort > "$BACKUP_DIR/kexts-after.txt"
missing="$(comm -23 "$BACKUP_DIR/kexts-before.txt" "$BACKUP_DIR/kexts-after.txt" || true)"
if [ -n "$missing" ]; then
    log "Missing kexts after rebuild: $missing"
    restore_all
    die "AuxKC missing previously present components (rolled back; see $LOG)"
fi
for k in "${REQUIRED_KEXTS[@]}"; do
    if ! printf '%s\n' "$INS" | grep -q "^com\.nullmoth\.${k}[[:space:]]"; then
        restore_all
        die "AuxKC missing com.nullmoth.$k (rolled back; see $LOG)"
    fi
done

ln -sfn "$BACKUP_DIR" "$BACKUP_ROOT/latest"
sync

cat <<EOF

============================================================
DONE: NVRMFB patched to v3 (12-bit 61..4095) and AuxKC rebuilt.
  Components verified: $(wc -l < "$BACKUP_DIR/kexts-after.txt" | tr -d ' ') (all 6 com.nullmoth.* present)
  Backup:              $BACKUP_DIR
  Log:                 $LOG

No automatic reboot performed. Reboot manually when ready:
  sudo reboot

To rollback:
  sudo bash "$HERE/rollback-brightness.sh" --backup-dir "$BACKUP_DIR"
============================================================
EOF
