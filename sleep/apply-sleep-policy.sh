#!/usr/bin/env bash
# Anti-sleep-death pmset policy applier for Lenovo Legion Y7000P 2025 (IAX10, macOS 26.7.3).
# Staged script: backs up current pmset & PowerManagement plists before applying, never touches
# OCBOOT / /Library/Extensions / AuxKC, and never triggers sleep.
set -euo pipefail
export LC_ALL=C.UTF-8

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_ROOT="${SCRIPT_DIR}/backups"
MODE="balanced"
DRY_RUN=0
CANCEL_SCHED=1

usage() {
  cat <<'EOF'
Usage: apply-sleep-policy.sh [options]

Options:
  --mode balanced        AC: displaysleep 10, sleep 0 | Battery: displaysleep 5, sleep 15 (default)
  --mode no-idle-sleep   AC: displaysleep 10, sleep 0 | Battery: displaysleep 5, sleep 0
                         (recommended until VoodooI2C 2.9.1 wake spinlock panic is patched)
  --keep-sched           Do not cancel pending AutoWake scheduled power events
  --dry-run              Preview backup plan and exact pmset commands without modifying the system
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      [[ $# -ge 2 ]] || { echo "ERROR: --mode requires an argument" >&2; exit 2; }
      MODE="$2"
      shift 2
      ;;
    --keep-sched)
      CANCEL_SCHED=0
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

case "$MODE" in
  balanced)
    AC_DISPLAYSLEEP=10
    AC_SLEEP=0
    BAT_DISPLAYSLEEP=5
    BAT_SLEEP=15
    ;;
  no-idle-sleep)
    AC_DISPLAYSLEEP=10
    AC_SLEEP=0
    BAT_DISPLAYSLEEP=5
    BAT_SLEEP=0
    ;;
  *)
    echo "ERROR: Invalid --mode '$MODE' (expected 'balanced' or 'no-idle-sleep')" >&2
    exit 2
    ;;
esac

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "ERROR: This script must run on macOS." >&2
  exit 1
fi

command -v pmset >/dev/null 2>&1 || { echo "ERROR: pmset not found." >&2; exit 1; }

if [[ "$DRY_RUN" -eq 0 && "${EUID}" -ne 0 ]]; then
  echo "ERROR: Applying pmset changes requires root. Re-run with sudo, or use --dry-run." >&2
  exit 1
fi

# Verify requested keys exist in pmset capabilities or current custom profile.
CAP_TEXT="$(pmset -g cap 2>/dev/null || true)"
CUSTOM_TEXT="$(pmset -g custom 2>/dev/null || true)"

key_supported() {
  local key="$1"
  grep -Eq "^[[:space:]]+${key}([[:space:]]|$)" <<<"${CAP_TEXT}"$'\n'"${CUSTOM_TEXT}"
}

# Build exact pmset argument lists (filtered by live capability check so unsupported keys never fail).
# Compatible with macOS stock /bin/bash 3.2 (no namerefs or associative arrays).
ARGS_ALL=()
ARGS_AC=()
ARGS_BAT=()

append_supported() {
  local target="$1"
  shift
  local k v
  while [[ $# -ge 2 ]]; do
    k="$1"
    v="$2"
    shift 2
    if key_supported "$k"; then
      case "$target" in
        all) ARGS_ALL+=("$k" "$v") ;;
        ac)  ARGS_AC+=("$k" "$v") ;;
        bat) ARGS_BAT+=("$k" "$v") ;;
      esac
    else
      echo "WARN: Skipping unsupported pmset key on this host: ${k}" >&2
    fi
  done
}

append_supported all \
  hibernatemode 0 \
  standby 0 \
  powernap 0 \
  tcpkeepalive 0 \
  womp 0 \
  proximitywake 0 \
  ttyskeepawake 0 \
  networkoversleep 0 \
  disksleep 10 \
  halfdim 1

append_supported ac \
  displaysleep "${AC_DISPLAYSLEEP}" \
  sleep "${AC_SLEEP}"

append_supported bat \
  displaysleep "${BAT_DISPLAYSLEEP}" \
  sleep "${BAT_SLEEP}" \
  lessbright 1

if [[ "${#ARGS_ALL[@]}" -eq 0 || "${#ARGS_AC[@]}" -eq 0 || "${#ARGS_BAT[@]}" -eq 0 ]]; then
  echo "ERROR: Unexpected empty pmset argument list after capability filtering." >&2
  exit 1
fi

TIMESTAMP="$(date '+%Y%m%d-%H%M%S')"
BACKUP_DIR="${BACKUP_ROOT}/${TIMESTAMP}"

echo "=== Legion Y7000P IAX10 Anti-Sleep-Death Policy ==="
echo "Mode       : ${MODE} (AC sleep=${AC_SLEEP} displaysleep=${AC_DISPLAYSLEEP}; Battery sleep=${BAT_SLEEP} displaysleep=${BAT_DISPLAYSLEEP})"
echo "CancelSched: ${CANCEL_SCHED}"
echo "Dry-run    : ${DRY_RUN}"
echo ""
echo "--- Current pmset -g custom ---"
printf '%s\n' "${CUSTOM_TEXT}"
echo ""

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "--- [DRY-RUN] Backup directory would be created ---"
  echo "  ${BACKUP_DIR}"
  echo "--- [DRY-RUN] Commands that would be executed ---"
  echo "  pmset -a ${ARGS_ALL[*]}"
  echo "  pmset -c ${ARGS_AC[*]}"
  echo "  pmset -b ${ARGS_BAT[*]}"
  if [[ "$CANCEL_SCHED" -eq 1 ]]; then
    echo "  pmset schedule cancelall"
  fi
  echo ""
  echo "Note: 'pmset -a tcpkeepalive 0' prints a normal macOS warning regarding Find My Mac."
  echo "DRY-RUN complete. No system settings were changed."
  exit 0
fi

# 1. Create verified pre-change backup.
umask 077
mkdir -p "${BACKUP_DIR}"
printf '%s\n' "${CUSTOM_TEXT}" > "${BACKUP_DIR}/pmset-custom.txt"
pmset -g sched > "${BACKUP_DIR}/pmset-sched.txt" 2>&1 || true
pmset -g live  > "${BACKUP_DIR}/pmset-live.txt"  2>&1 || true
pmset -g cap   > "${BACKUP_DIR}/pmset-cap.txt"   2>&1 || true

for plist in /Library/Preferences/com.apple.PowerManagement.plist /Library/Preferences/com.apple.PowerManagement.*.plist; do
  if [[ -f "$plist" ]]; then
    cp -p "$plist" "${BACKUP_DIR}/"
  fi
done

(
  cd "${BACKUP_DIR}"
  rm -f SHA256SUMS SHA256SUMS.tmp
  shasum -a 256 -- * > SHA256SUMS.tmp
  mv -f SHA256SUMS.tmp SHA256SUMS
)
ln -sfn "${BACKUP_DIR}" "${BACKUP_ROOT}/latest"
echo "Backup saved and checksummed: ${BACKUP_DIR}"

# 2. Apply hardened policy (pmset API updates powerd live without needing a reboot).
echo "Applying common anti-sleep-death settings (-a)..."
pmset -a "${ARGS_ALL[@]}"

echo "Applying AC Power settings (-c)..."
pmset -c "${ARGS_AC[@]}"

echo "Applying Battery Power settings (-b)..."
pmset -b "${ARGS_BAT[@]}"

if [[ "$CANCEL_SCHED" -eq 1 ]]; then
  echo "Canceling pending AutoWake scheduled events..."
  pmset schedule cancelall || true
fi

# 3. Post-apply verification against live pmset -g custom.
AFTER_TEXT="$(pmset -g custom)"
echo ""
echo "--- New pmset -g custom ---"
printf '%s\n' "${AFTER_TEXT}"
echo ""

python3 - "${MODE}" "${AC_SLEEP}" "${AC_DISPLAYSLEEP}" "${BAT_SLEEP}" "${BAT_DISPLAYSLEEP}" <<'PY'
import re, subprocess, sys

mode, ac_sleep, ac_disp, bat_sleep, bat_disp = sys.argv[1:6]
txt = subprocess.check_output(["pmset", "-g", "custom"], text=True, encoding="utf-8")

sections = {}
cur = None
for line in txt.splitlines():
    m = re.match(r"^([A-Za-z ]+ Power):$", line.strip())
    if m:
        cur = m.group(1)
        sections[cur] = {}
        continue
    if cur:
        parts = line.strip().split(None, 1)
        if len(parts) == 2:
            sections[cur][parts[0]] = parts[1]

common_req = {
    "hibernatemode": "0",
    "standby": "0",
    "powernap": "0",
    "tcpkeepalive": "0",
    "womp": "0",
    "proximitywake": "0",
    "ttyskeepawake": "0",
    "networkoversleep": "0",
    "disksleep": "10",
    "halfdim": "1",
}
expected = {
    "AC Power": {**common_req, "sleep": ac_sleep, "displaysleep": ac_disp},
    "Battery Power": {**common_req, "sleep": bat_sleep, "displaysleep": bat_disp, "lessbright": "1"},
}

errors = []
for sec, req in expected.items():
    actual = sections.get(sec, {})
    for k, v in req.items():
        if k in actual and actual[k] != v:
            errors.append(f"{sec}: {k} expected={v} actual={actual[k]}")
        elif k not in actual:
            errors.append(f"{sec}: {k} missing from pmset -g custom")

if errors:
    print("ERROR: Post-apply verification failed:", file=sys.stderr)
    for e in errors:
        print(f"  - {e}", file=sys.stderr)
    sys.exit(1)

print(f"OK: Verified all anti-sleep-death invariants for mode '{mode}'.")
PY

echo "Instant rollback command:"
echo "  sudo bash ${SCRIPT_DIR}/rollback-sleep-policy.sh --backup ${BACKUP_DIR}"
