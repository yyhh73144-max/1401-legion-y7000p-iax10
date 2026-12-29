#!/usr/bin/env bash
# Instant rollback for apply-sleep-policy.sh.
# Restores Battery (-b) and AC (-c) pmset settings live via the pmset CLI from a saved backup
# (or from the recorded 2026-12-29 pre-audit factory snapshot with --factory-snapshot).
set -euo pipefail
export LC_ALL=C.UTF-8

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_ROOT="${SCRIPT_DIR}/backups"
BACKUP_DIR=""
USE_FACTORY=0
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: rollback-sleep-policy.sh [options]

Options:
  --backup <dir>      Backup directory created by apply-sleep-policy.sh (default: backups/latest)
  --factory-snapshot  Restore the exact 2026-12-29 pre-hardening pmset snapshot recorded in audit
  --dry-run           Preview exact pmset restore commands without modifying the system
  -h, --help          Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backup)
      [[ $# -ge 2 ]] || { echo "ERROR: --backup requires a directory path" >&2; exit 2; }
      BACKUP_DIR="$2"
      shift 2
      ;;
    --factory-snapshot)
      USE_FACTORY=1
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

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "ERROR: This script must run on macOS." >&2
  exit 1
fi

command -v pmset >/dev/null 2>&1 || { echo "ERROR: pmset not found." >&2; exit 1; }

if [[ "$DRY_RUN" -eq 0 && "${EUID}" -ne 0 ]]; then
  echo "ERROR: Restoring pmset settings requires root. Re-run with sudo, or use --dry-run." >&2
  exit 1
fi

SOURCE_FILE=""
TMP_FACTORY=""
cleanup() {
  if [[ -n "$TMP_FACTORY" && -f "$TMP_FACTORY" ]]; then
    rm -f "$TMP_FACTORY"
  fi
}
trap cleanup EXIT

if [[ "$USE_FACTORY" -eq 1 ]]; then
  TMP_FACTORY="$(mktemp)"
  cat > "${TMP_FACTORY}" <<'EOF'
Battery Power:
 lowpowermode         0
 standbydelayhigh     86400
 standbydelaylow      10800
 standby              1
 proximitywake        0
 ttyskeepawake        1
 hibernatemode        3
 powernap             0
 highstandbythreshold 50
 hibernatefile        /var/vm/sleepimage
 displaysleep         2
 womp                 0
 networkoversleep     0
 sleep                1
 lessbright           1
 halfdim              1
 tcpkeepalive         1
 disksleep            10
AC Power:
 standbydelayhigh     86400
 lowpowermode         0
 standbydelaylow      10800
 standby              1
 proximitywake        1
 ttyskeepawake        1
 hibernatemode        3
 powernap             1
 highstandbythreshold 50
 hibernatefile        /var/vm/sleepimage
 displaysleep         10
 womp                 1
 networkoversleep     0
 sleep                0
 tcpkeepalive         1
 halfdim              1
 disksleep            10
EOF
  SOURCE_FILE="${TMP_FACTORY}"
  echo "Rollback source: built-in 2026-12-29 pre-hardening snapshot"
else
  if [[ -z "$BACKUP_DIR" ]]; then
    if [[ -L "${BACKUP_ROOT}/latest" || -d "${BACKUP_ROOT}/latest" ]]; then
      BACKUP_DIR="$(cd "${BACKUP_ROOT}/latest" && pwd)"
    else
      echo "ERROR: No backup found at ${BACKUP_ROOT}/latest." >&2
      echo "Pass --backup <dir>, or --factory-snapshot to restore the recorded 2026-12-29 settings." >&2
      exit 1
    fi
  fi
  SOURCE_FILE="${BACKUP_DIR}/pmset-custom.txt"
  if [[ ! -f "${SOURCE_FILE}" ]]; then
    echo "ERROR: Backup file missing: ${SOURCE_FILE}" >&2
    exit 1
  fi
  if [[ -f "${BACKUP_DIR}/SHA256SUMS" ]]; then
    (cd "${BACKUP_DIR}" && shasum -a 256 -c SHA256SUMS >/dev/null) || {
      echo "ERROR: Backup integrity check failed in ${BACKUP_DIR}/SHA256SUMS" >&2
      exit 1
    }
    echo "Backup checksum verified: ${BACKUP_DIR}"
  fi
  echo "Rollback source: ${SOURCE_FILE}"
fi

# Parse pmset-custom.txt and emit safe shell-quoted pmset -b / pmset -c invocations.
# Restrict to known settable pmset keys so malformed backups cannot inject arbitrary flags.
python3 - "${SOURCE_FILE}" "${DRY_RUN}" <<'PY'
import re, shlex, subprocess, sys

src_path = sys.argv[1]
dry_run = sys.argv[2] == "1"

ALLOWED_KEYS = {
    "displaysleep", "disksleep", "sleep", "womp", "halfdim", "lessbright",
    "standby", "standbydelayhigh", "standbydelaylow", "highstandbythreshold",
    "powernap", "ttyskeepawake", "hibernatemode", "hibernatefile",
    "tcpkeepalive", "proximitywake", "lowpowermode", "networkoversleep",
}

with open(src_path, "r", encoding="utf-8") as f:
    text = f.read()

sections = {"Battery Power": [], "AC Power": []}
cur = None
for raw_line in text.splitlines():
    line = raw_line.strip()
    if not line:
        continue
    m = re.match(r"^([A-Za-z ]+ Power):$", line)
    if m:
        cur = m.group(1) if m.group(1) in sections else None
        continue
    if cur is None:
        continue
    parts = line.split(None, 1)
    if len(parts) != 2:
        continue
    key, val = parts[0], parts[1].strip()
    if key not in ALLOWED_KEYS:
        print(f"WARN: Ignoring unrecognized key in backup: {cur} {key}={val}", file=sys.stderr)
        continue
    # Validate values strictly (integers or /var/vm/... hibernatefile path).
    if key == "hibernatefile":
        if not re.match(r"^/[A-Za-z0-9._/-]+$", val):
            raise SystemExit(f"ERROR: Unsafe hibernatefile path in backup: {val!r}")
    else:
        if not re.match(r"^-?[0-9]+$", val):
            raise SystemExit(f"ERROR: Non-numeric value for {key} in backup: {val!r}")
    sections[cur].extend([key, val])

if not sections["Battery Power"] and not sections["AC Power"]:
    raise SystemExit("ERROR: Backup file contained no valid Battery Power or AC Power settings.")

cmds = []
if sections["AC Power"]:
    cmds.append(["pmset", "-c", *sections["AC Power"]])
if sections["Battery Power"]:
    cmds.append(["pmset", "-b", *sections["Battery Power"]])

if dry_run:
    print("\n--- [DRY-RUN] Commands that would be executed ---")
    for cmd in cmds:
        print(" ", " ".join(shlex.quote(c) for c in cmd))
    print("\nDRY-RUN complete. No system settings were changed.")
    sys.exit(0)

for cmd in cmds:
    print("Running:", " ".join(shlex.quote(c) for c in cmd))
    subprocess.run(cmd, check=True)

print("\n--- Restored pmset -g custom ---")
after = subprocess.check_output(["pmset", "-g", "custom"], text=True, encoding="utf-8")
print(after)
PY
