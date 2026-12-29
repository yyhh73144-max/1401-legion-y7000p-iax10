#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PATCHER="$SCRIPT_DIR/patch_polling.py"
FIND_OCBOOT="$SCRIPT_DIR/find_ocboot.py"

DRY_RUN=0
QUIET=0
MODE="polling"
DISABLE_APIC_SSDT=0
EFI_MOUNT=""
BACKUP_DIR="$REPO_ROOT/backups"

usage() {
    cat <<'EOF'
Usage: install-polling.sh [options]

Options:
  --dry-run             Show diff and validate without writing backups or EFI config
  --efi <mount>         Explicit OCBOOT mount point (auto-discovered via diskutil if omitted)
  --mode <polling|apic> Target mode (default: polling)
  --disable-apic-ssdt   Pass --disable-apic-ssdt to patch_polling.py (polling mode only)
  --backup-dir <dir>    Directory for timestamped OC backups (default: <repo>/backups)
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
        --mode)
            if [ "$#" -lt 2 ]; then
                echo "error: --mode requires polling or apic" >&2
                exit 2
            fi
            MODE="$2"
            shift 2
            ;;
        --disable-apic-ssdt)
            DISABLE_APIC_SSDT=1
            shift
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

case "$MODE" in
    polling|apic) ;;
    *)
        echo "error: invalid --mode '$MODE' (expected polling or apic)" >&2
        exit 2
        ;;
esac

if [ "$MODE" = "apic" ] && [ "$DISABLE_APIC_SSDT" -eq 1 ]; then
    echo "error: --disable-apic-ssdt cannot be used with --mode apic" >&2
    exit 2
fi

if [ -z "$EFI_MOUNT" ]; then
    EFI_MOUNT="$(python3 "$FIND_OCBOOT")"
fi

OC_DIR="$EFI_MOUNT/EFI/OC"
CONFIG_PATH="$OC_DIR/config.plist"

if [ ! -f "$CONFIG_PATH" ]; then
    echo "error: config.plist not found at $CONFIG_PATH" >&2
    exit 1
fi

plutil -lint "$CONFIG_PATH" >/dev/null
BEFORE_SHA="$(shasum -a 256 "$CONFIG_PATH" | awk '{print $1}')"

PATCH_ARGS=(--config "$CONFIG_PATH" --mode "$MODE")
if [ "$DISABLE_APIC_SSDT" -eq 1 ]; then
    PATCH_ARGS+=(--disable-apic-ssdt)
fi
if [ "$QUIET" -eq 1 ]; then
    PATCH_ARGS+=(--quiet)
fi

if [ "$DRY_RUN" -eq 1 ]; then
    log "[dry-run] Target: $CONFIG_PATH (sha256: $BEFORE_SHA)"
    python3 "$PATCHER" "${PATCH_ARGS[@]}" --dry-run
    log "[dry-run] No files modified; no backup created."
    exit 0
fi

if [ ! -w "$CONFIG_PATH" ]; then
    echo "error: $CONFIG_PATH is not writable by current user" >&2
    exit 1
fi

# 若目标配置已处于期望状态则直接幂等退出，避免生成冗余备份
PRECHECK_DIFF="$(mktemp "${TMPDIR:-/tmp}/oc-precheck.XXXXXX")"
trap 'rm -f "$PRECHECK_DIFF"' EXIT
python3 "$PATCHER" "${PATCH_ARGS[@]}" --dry-run --quiet --diff-out "$PRECHECK_DIFF"
if [ ! -s "$PRECHECK_DIFF" ]; then
    log "Already in mode '$MODE' (sha256: $BEFORE_SHA); no changes or backup needed."
    exit 0
fi
rm -f "$PRECHECK_DIFF"
trap - EXIT

STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_PATH="$BACKUP_DIR/OC-before-polling-$STAMP"
if [ -e "$BACKUP_PATH" ]; then
    SEQ=2
    while [ -e "${BACKUP_PATH}-${SEQ}" ]; do
        SEQ=$((SEQ + 1))
    done
    BACKUP_PATH="${BACKUP_PATH}-${SEQ}"
fi
mkdir -p "$BACKUP_PATH"
cp -R "$OC_DIR" "$BACKUP_PATH/OC"

BACKUP_SHA="$(shasum -a 256 "$BACKUP_PATH/OC/config.plist" | awk '{print $1}')"
if [ "$BACKUP_SHA" != "$BEFORE_SHA" ]; then
    echo "error: backup SHA-256 mismatch ($BACKUP_SHA != $BEFORE_SHA)" >&2
    exit 1
fi
log "Backup verified: $BACKUP_PATH/OC (config.plist sha256: $BACKUP_SHA)"

python3 "$PATCHER" "${PATCH_ARGS[@]}"
plutil -lint "$CONFIG_PATH" >/dev/null

# 幂等复核：再次 dry-run 不应产生任何 diff
CHECK_DIFF="$(mktemp "${TMPDIR:-/tmp}/oc-idempotency.XXXXXX")"
trap 'rm -f "$CHECK_DIFF"' EXIT
python3 "$PATCHER" "${PATCH_ARGS[@]}" --dry-run --quiet --diff-out "$CHECK_DIFF"
if [ -s "$CHECK_DIFF" ]; then
    echo "error: idempotency check failed (unexpected diff after patch)" >&2
    cat "$CHECK_DIFF" >&2
    exit 1
fi

AFTER_SHA="$(shasum -a 256 "$CONFIG_PATH" | awk '{print $1}')"
log "Installed successfully: $CONFIG_PATH"
log "  before sha256: $BEFORE_SHA"
log "  after  sha256: $AFTER_SHA"
log "  rollback: $SCRIPT_DIR/rollback-polling.sh --efi \"$EFI_MOUNT\" --backup \"$BACKUP_PATH/OC\""
log "No reboot performed. Reboot manually when ready."
