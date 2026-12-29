#!/usr/bin/env bash
set -euo pipefail

# Staged Bluetooth OpenCore config.plist rollback script (defaults to --dry-run).
# Restores either a SHA-256 verified backup file or performs an exact semantic revert.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCHER="${SCRIPT_DIR}/patch-oc-bt-config.py"
DEFAULT_TARGET="/Volumes/OCBOOT/EFI/OC/config.plist"

MODE="dry-run"
TARGET="${DEFAULT_TARGET}"
BACKUP_FILE=""

usage() {
  cat <<'EOF'
Usage: rollback-bt-fix.sh [--dry-run | --apply] [--backup <backup.plist>] [--target <path-to-config.plist>]

Options:
  --dry-run           Show diff and verify rollback without writing (default).
  --apply             Restore --backup (if provided) or semantically revert BT edits.
  --backup <file>     Pre-fix backup file created by apply-bt-fix.sh (preferred).
  --target <path>     Target config.plist (default: /Volumes/OCBOOT/EFI/OC/config.plist).
  -h, --help          Show this help text.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      MODE="dry-run"
      shift
      ;;
    --apply)
      MODE="apply"
      shift
      ;;
    --backup)
      if [[ $# -lt 2 ]]; then
        echo "ERROR: --backup requires a file path" >&2
        exit 2
      fi
      BACKUP_FILE="$2"
      shift 2
      ;;
    --target)
      if [[ $# -lt 2 ]]; then
        echo "ERROR: --target requires a file path" >&2
        exit 2
      fi
      TARGET="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ ! -f "${TARGET}" ]]; then
  echo "ERROR: target config.plist not found: ${TARGET}" >&2
  exit 1
fi

if [[ -n "${BACKUP_FILE}" ]]; then
  if [[ ! -f "${BACKUP_FILE}" ]]; then
    echo "ERROR: backup file not found: ${BACKUP_FILE}" >&2
    exit 1
  fi
  /usr/bin/plutil -lint "${BACKUP_FILE}"
  if [[ -f "${BACKUP_FILE}.sha256" ]]; then
    EXPECTED_SHA="$(awk '{print $1}' "${BACKUP_FILE}.sha256")"
    ACTUAL_SHA="$(/usr/bin/shasum -a 256 "${BACKUP_FILE}" | awk '{print $1}')"
    if [[ "${EXPECTED_SHA}" != "${ACTUAL_SHA}" ]]; then
      echo "ERROR: backup SHA-256 verification failed (${ACTUAL_SHA} != ${EXPECTED_SHA})" >&2
      exit 1
    fi
    echo "[bt-rollback] Backup SHA-256 verified: ${ACTUAL_SHA}"
  fi

  if [[ "${MODE}" == "dry-run" ]]; then
    echo "[bt-rollback] DRY-RUN ONLY (diff from current target to backup)"
    /usr/bin/diff -u "${TARGET}" "${BACKUP_FILE}" || true
    exit 0
  fi

  cp -p "${BACKUP_FILE}" "${TARGET}"
  /usr/bin/plutil -lint "${TARGET}"
  echo "[bt-rollback] Restored ${TARGET} from ${BACKUP_FILE}."
  exit 0
fi

# Semantic revert path when no backup file is specified (preserves other post-fix edits).
if [[ ! -f "${PATCHER}" ]]; then
  echo "ERROR: patcher script missing: ${PATCHER}" >&2
  exit 1
fi

if [[ "${MODE}" == "dry-run" ]]; then
  echo "[bt-rollback] DRY-RUN ONLY (semantic revert of BT edits)"
  /usr/bin/python3 "${PATCHER}" --input "${TARGET}" --mode revert --dry-run
  exit 0
fi

TMP_OUT="$(mktemp "${TMPDIR:-/tmp}/bt-rollback.plist.XXXXXX")"
trap 'rm -f "${TMP_OUT}"' EXIT
/usr/bin/python3 "${PATCHER}" --input "${TARGET}" --output "${TMP_OUT}" --mode revert
/usr/bin/plutil -lint "${TMP_OUT}"
cp "${TMP_OUT}" "${TARGET}"
rm -f "${TMP_OUT}"
trap - EXIT
/usr/bin/plutil -lint "${TARGET}"
echo "[bt-rollback] Semantically reverted BT edits in ${TARGET}."
