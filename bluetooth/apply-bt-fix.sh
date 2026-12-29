#!/usr/bin/env bash
set -euo pipefail

# Staged Bluetooth OpenCore config.plist installer (defaults to --dry-run).
# Does NOT modify /Library/Extensions, AuxKC, NVRAM, or trigger a reboot.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCHER="${SCRIPT_DIR}/patch-oc-bt-config.py"
DEFAULT_TARGET="/Volumes/OCBOOT/EFI/OC/config.plist"
BACKUP_DIR="${SCRIPT_DIR}/backups"

MODE="dry-run"
TARGET="${DEFAULT_TARGET}"

usage() {
  cat <<'EOF'
Usage: apply-bt-fix.sh [--dry-run | --apply] [--target <path-to-config.plist>]

Options:
  --dry-run          Validate and print unified diff only (default; read-only).
  --apply            Create SHA-256 verified backup and apply minimal BT patch.
  --target <path>    Target config.plist (default: /Volumes/OCBOOT/EFI/OC/config.plist).
  -h, --help         Show this help text.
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

if [[ ! -f "${PATCHER}" ]]; then
  echo "ERROR: patcher script missing: ${PATCHER}" >&2
  exit 1
fi

if [[ ! -f "${TARGET}" ]]; then
  echo "ERROR: target config.plist not found: ${TARGET}" >&2
  exit 1
fi

echo "[bt-fix] Validating source plist: ${TARGET}"
/usr/bin/plutil -lint "${TARGET}"
SRC_SHA="$(/usr/bin/shasum -a 256 "${TARGET}" | awk '{print $1}')"
echo "[bt-fix] Source SHA-256: ${SRC_SHA}"

if [[ "${MODE}" == "dry-run" ]]; then
  echo "[bt-fix] DRY-RUN ONLY (no files will be modified)"
  /usr/bin/python3 "${PATCHER}" --input "${TARGET}" --mode apply --dry-run
  echo "[bt-fix] Dry-run validation PASSED (plutil -lint + semantic invariants OK)."
  exit 0
fi

# Atomic apply with SHA-256 verified pre-backup.
mkdir -p "${BACKUP_DIR}"
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_FILE="${BACKUP_DIR}/config.plist.pre-bt-fix.${STAMP}.bak"
TMP_OUT="${BACKUP_DIR}/.config.plist.staged.${STAMP}.tmp"

cp -p "${TARGET}" "${BACKUP_FILE}"
BAK_SHA="$(/usr/bin/shasum -a 256 "${BACKUP_FILE}" | awk '{print $1}')"
if [[ "${BAK_SHA}" != "${SRC_SHA}" ]]; then
  echo "ERROR: backup SHA-256 mismatch (${BAK_SHA} != ${SRC_SHA}); aborting." >&2
  rm -f "${BACKUP_FILE}"
  exit 1
fi
printf "%s  %s\n" "${BAK_SHA}" "${BACKUP_FILE}" > "${BACKUP_FILE}.sha256"
echo "[bt-fix] Backup verified: ${BACKUP_FILE}"

trap 'rm -f "${TMP_OUT}"' EXIT
/usr/bin/python3 "${PATCHER}" --input "${TARGET}" --output "${TMP_OUT}" --mode apply
/usr/bin/plutil -lint "${TMP_OUT}"

cp "${TMP_OUT}" "${TARGET}"
rm -f "${TMP_OUT}"
trap - EXIT

/usr/bin/plutil -lint "${TARGET}"
NEW_SHA="$(/usr/bin/shasum -a 256 "${TARGET}" | awk '{print $1}')"
echo "[bt-fix] Applied successfully."
echo "[bt-fix] New SHA-256:    ${NEW_SHA}"
echo "[bt-fix] Rollback cmd:   ${SCRIPT_DIR}/rollback-bt-fix.sh --apply --backup \"${BACKUP_FILE}\" --target \"${TARGET}\""
echo "[bt-fix] Next step:      Perform a FULL COLD SHUTDOWN (not warm restart) if MT7925 is currently wedged, then power on and run verification checks from REPORT.md."
