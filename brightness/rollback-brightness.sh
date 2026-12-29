#!/bin/bash
# ============================================================================
# Rollback NVRMFB.kext (and /Library/NullMoth/kexts/*/NVRMFB.kext copies) from
# a backup created by install-brightness.sh (or WorkBuddy's original backup),
# and rebuild AuxiliaryKernelExtensions.kc. Never auto-reboots.
#
# Usage:
#   ./rollback-brightness.sh --dry-run [--backup-dir <dir>]
#   sudo ./rollback-brightness.sh [--backup-dir <dir>]
# ============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
KEXT=/Library/Extensions/NVRMFB.kext
AUXKC=/Library/KernelCollections/AuxiliaryKernelExtensions.kc
BACKUP_ROOT="$HERE/backup"
REQUIRED_KEXTS=(NVRM NVAccel NVRMFB NVRMAGDC NMTrustList NMXAudio)
DRY_RUN=0
BACKUP_DIR=""

usage() {
    cat <<EOF
Usage: $0 [--dry-run] [--backup-dir <dir>]
  --dry-run            Show what would be restored without modifying anything (no sudo required)
  --backup-dir <dir>   Backup directory containing NVRMFB.kext.orig / patched_paths.txt
                       (default: $BACKUP_ROOT/latest)
EOF
}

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

if [ -z "$BACKUP_DIR" ]; then
    if [ -e "$BACKUP_ROOT/latest" ]; then
        BACKUP_DIR="$BACKUP_ROOT/latest"
    fi
fi

if [ "$DRY_RUN" -eq 1 ]; then
    log "=== rollback-brightness.sh --dry-run (read-only) ==="
    if [ -z "$BACKUP_DIR" ] || [ ! -d "$BACKUP_DIR" ]; then
        log "note: no install backup yet at ${BACKUP_DIR:-$BACKUP_ROOT/latest}"
        log "      stock original backup is also at WorkBuddy brightness-fix/backup/NVRMFB.kext.orig (if needed)"
        log "dry-run: OK (no files modified)"
        exit 0
    fi
    log "backup-dir: $BACKUP_DIR"
    [ -d "$BACKUP_DIR/NVRMFB.kext.orig" ] && log "  would restore: $KEXT <- $BACKUP_DIR/NVRMFB.kext.orig"
    if [ -f "$BACKUP_DIR/patched_paths.txt" ]; then
        while IFS='|' read -r target src; do
            [ -n "$target" ] && log "  manifest entry: $target <- $src"
        done < "$BACKUP_DIR/patched_paths.txt"
    fi
    [ -f "$BACKUP_DIR/AuxiliaryKernelExtensions.kc.orig" ] && log "  would rebuild AuxKC (with fallback: $BACKUP_DIR/AuxiliaryKernelExtensions.kc.orig)"
    log "dry-run: OK (no files modified; real rollback requires sudo and manual reboot)"
    exit 0
fi

[ "$(id -u)" -eq 0 ] || die "must run as root (use: sudo bash \"$0\")"
[ -n "$BACKUP_DIR" ] && [ -d "$BACKUP_DIR" ] || die "backup directory not found: ${BACKUP_DIR:-$BACKUP_ROOT/latest}"
[ -f "$AUXKC" ] || die "missing $AUXKC"

if [ ! -d "$BACKUP_DIR/NVRMFB.kext.orig" ] && [ ! -f "$BACKUP_DIR/patched_paths.txt" ]; then
    die "backup directory has neither NVRMFB.kext.orig nor patched_paths.txt: $BACKUP_DIR"
fi

LOG="$BACKUP_DIR/kmutil-rollback.log"
PREV_AUXKC="$BACKUP_DIR/AuxiliaryKernelExtensions.kc.pre-rollback"
cp -p "$AUXKC" "$PREV_AUXKC"

log "=== Restoring NVRMFB from $BACKUP_DIR ==="
if [ -f "$BACKUP_DIR/patched_paths.txt" ]; then
    while IFS='|' read -r target src; do
        [ -n "$target" ] || continue
        if [ -f "$src" ]; then
            cp -p "$src" "$target"
            chown root:wheel "$target"
            chmod 0755 "$target"
            log "restored file: $target <- $src"
        else
            log "WARN: missing backup file $src (skipping $target)"
        fi
    done < "$BACKUP_DIR/patched_paths.txt"
fi

if [ -d "$BACKUP_DIR/NVRMFB.kext.orig" ]; then
    rm -rf "$KEXT"
    cp -Rp "$BACKUP_DIR/NVRMFB.kext.orig" "$KEXT"
    chown -R root:wheel "$KEXT"
    chmod -R go-w "$KEXT"
    log "restored bundle: $KEXT <- $BACKUP_DIR/NVRMFB.kext.orig"
fi

# Restore any NullMoth kext bundle backups saved by install-brightness.sh
for orig_dir in "$BACKUP_DIR"/Library_NullMoth_kexts_*.orig; do
    [ -d "$orig_dir" ] || continue
    base="$(basename "$orig_dir" .orig)"
    target="/$(printf '%s' "$base" | sed 's|^Library_NullMoth_kexts_|Library/NullMoth/kexts/|; s|_NVRMFB\.kext$|/NVRMFB.kext|')"
    if [ -d "$target" ]; then
        rm -rf "$target"
        cp -Rp "$orig_dir" "$target"
        chown -R root:wheel "$target"
        chmod -R go-w "$target"
        log "restored bundle: $target <- $orig_dir"
    fi
done

kmutil inspect -a x86_64 -A "$AUXKC" 2>/dev/null | awk '/^com\./ {print $1}' | sort > "$BACKUP_DIR/kexts-before-rb.txt"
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
    cp -p "$PREV_AUXKC" "$AUXKC"
    die "kmutil create failed; restored pre-rollback AuxKC (see $LOG)"
fi

INS="$(kmutil inspect -a x86_64 -A "$AUXKC" 2>/dev/null || true)"
printf '%s\n' "$INS" | awk '/^com\./ {print $1}' | sort > "$BACKUP_DIR/kexts-after-rb.txt"
missing="$(comm -23 "$BACKUP_DIR/kexts-before-rb.txt" "$BACKUP_DIR/kexts-after-rb.txt" || true)"
if [ -n "$missing" ]; then
    cp -p "$PREV_AUXKC" "$AUXKC"
    die "AuxKC missing components after rollback ($missing); restored pre-rollback AuxKC"
fi
for k in "${REQUIRED_KEXTS[@]}"; do
    if ! printf '%s\n' "$INS" | grep -q "^com\.nullmoth\.${k}[[:space:]]"; then
        cp -p "$PREV_AUXKC" "$AUXKC"
        die "AuxKC missing com.nullmoth.$k after rollback; restored pre-rollback AuxKC"
    fi
done

sync
cat <<EOF

============================================================
DONE: Restored NVRMFB from $BACKUP_DIR and rebuilt AuxKC.
  Log: $LOG

No automatic reboot performed. Reboot manually when ready:
  sudo reboot
============================================================
EOF
