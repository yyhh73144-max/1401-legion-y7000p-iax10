#!/usr/bin/env bash
# =============================================================================
# install-speaker-efi.sh — Safely deploy tuned speaker/VoodooHDA_BL.kext and
# patch OpenCore EFI/OC/config.plist via speaker/config-patch.py.
#
# Usage:
#   scripts/install-speaker-efi.sh [options]
#
# Options:
#   --dry-run             Verify bundle integrity and preview config patch only.
#                         Never mounts EFI or modifies any files.
#   --efi <mount>         EFI mount point (or test root) with EFI/OC/config.plist.
#   --config <path>       Preview against a standalone config.plist (requires --dry-run).
#   --config-only         Patch config.plist only; do not copy VoodooHDA_BL.kext.
#   --layout <int>        Passed to speaker/config-patch.py (default: 0 = BIOS pins).
#   --backup-dir <dir>    Override backup destination directory.
#   -h, --help            Show this help message.
#
# Safety:
#   - Checks speaker/SHA256SUMS, plutil -lint, and strict IOPCIMatch=0x7f508086.
#   - Full timestamped backup under backups/ before any write.
#   - Atomic writes for config.plist (via config-patch.py) and kext swap.
#   - Uses plistlib.loads (never load on a pipe) for diskutil plist parsing.
#   - Refuses to touch /Library/Extensions, /Library/KernelCollections, AuxKC, or /System.
#   - Never calls sudo and never auto-reboots.
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PY="${PYTHON3:-/usr/bin/python3}"
SPEAKER_DIR="$REPO_ROOT/speaker"
KEXT_SRC="$SPEAKER_DIR/VoodooHDA_BL.kext"
SHA_FILE="$SPEAKER_DIR/SHA256SUMS"
PATCHER="$SPEAKER_DIR/config-patch.py"

DRY_RUN=0
CONFIG_ONLY=0
LAYOUT=0
EFI_ARG=""
CONFIG_ARG=""
BACKUP_OVERRIDE=""
MOUNTED_BY_US=0
EFI_VOL=""

usage() {
  cat <<'EOF'
Usage: scripts/install-speaker-efi.sh [options]

Options:
  --dry-run             Verify kext checksums and preview patch without writing or mounting.
  --efi <mount>         EFI mount point (or test directory) containing EFI/OC/config.plist.
  --config <path>       Standalone config.plist for preview (valid only with --dry-run).
  --config-only         Only patch EFI/OC/config.plist; skip copying VoodooHDA_BL.kext.
  --layout <int>        VoodooHDA layout-id passed to config-patch.py (default: 0).
  --backup-dir <dir>    Custom backup directory (default: backups/speaker-<timestamp>).
  -h, --help            Show this help message.

Notes:
  - Does NOT touch /Library/Extensions or AuxiliaryKernelExtensions.kc.
  - Does NOT invoke sudo or auto-reboot.
EOF
}

log() { printf '%s\n' "$*"; }
die() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

cleanup() {
  if [ "$MOUNTED_BY_US" -eq 1 ] && [ -n "$EFI_VOL" ]; then
    diskutil unmount "$EFI_VOL" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

guard_forbidden_path() {
  local p="$1"
  local norm
  norm="$("$PY" -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$p")"
  case "$norm" in
    /Library/Extensions|/Library/Extensions/*|\
    /Library/KernelCollections|/Library/KernelCollections/*|\
    /System|/System/*|*AuxiliaryKernelExtensions*)
      die "Refusing to operate on forbidden system/AuxKC path: $norm" ;;
  esac
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --config-only) CONFIG_ONLY=1 ;;
    --layout)
      [ $# -ge 2 ] || die "--layout requires an integer argument"
      LAYOUT="$2"; shift ;;
    --efi)
      [ $# -ge 2 ] || die "--efi requires a path argument"
      EFI_ARG="$2"; shift ;;
    --config)
      [ $# -ge 2 ] || die "--config requires a path argument"
      CONFIG_ARG="$2"; shift ;;
    --backup-dir)
      [ $# -ge 2 ] || die "--backup-dir requires a path argument"
      BACKUP_OVERRIDE="$2"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown option: $1 (try --help)" ;;
  esac
  shift
done

case "$LAYOUT" in
  ''|*[!0-9]*) die "--layout must be a non-negative integer, got: $LAYOUT" ;;
esac
if [ -n "$CONFIG_ARG" ] && [ "$DRY_RUN" -ne 1 ]; then
  die "--config is only allowed with --dry-run (real installs require --efi or auto-detected OCBOOT with full backup)"
fi
if [ -n "$CONFIG_ARG" ] && [ -n "$EFI_ARG" ]; then
  die "Pass either --efi or --config, not both"
fi
[ -x "$PY" ] || die "python3 not found at $PY"
[ -z "$EFI_ARG" ] || guard_forbidden_path "$EFI_ARG"
[ -z "$CONFIG_ARG" ] || guard_forbidden_path "$CONFIG_ARG"
[ -z "$BACKUP_OVERRIDE" ] || guard_forbidden_path "$BACKUP_OVERRIDE"

command -v plutil >/dev/null 2>&1 || die "plutil not found"
command -v shasum >/dev/null 2>&1 || die "shasum not found"
[ -f "$PATCHER" ] || die "Patcher not found: $PATCHER"

# ---------- 1. Verify speaker/VoodooHDA_BL.kext integrity ----------
if [ "$CONFIG_ONLY" -eq 0 ]; then
  [ -d "$KEXT_SRC" ] || die "Kext bundle not found: $KEXT_SRC"
  [ -f "$KEXT_SRC/Contents/Info.plist" ] || die "Missing Info.plist in $KEXT_SRC"
  [ -f "$KEXT_SRC/Contents/MacOS/VoodooHDA_BL" ] || die "Missing executable Contents/MacOS/VoodooHDA_BL in $KEXT_SRC"
  [ -f "$SHA_FILE" ] || die "Missing checksum file: $SHA_FILE"

  # Run from REPO_ROOT (speaker/SHA256SUMS uses repo-relative paths like speaker/VoodooHDA_BL.kext/...)
  if grep -qE '[[:space:]](\./)?speaker/' "$SHA_FILE"; then
    (cd "$REPO_ROOT" && shasum -a 256 -c "$SHA_FILE") >/dev/null \
      || die "Checksum verification failed for $SHA_FILE"
  else
    (cd "$SPEAKER_DIR" && shasum -a 256 -c "$(basename "$SHA_FILE")") >/dev/null \
      || die "Checksum verification failed for $SHA_FILE"
  fi
  log "Verified speaker/SHA256SUMS: OK"

  plutil -lint "$KEXT_SRC/Contents/Info.plist" >/dev/null \
    || die "plutil -lint failed on $KEXT_SRC/Contents/Info.plist"
  log "Verified kext Info.plist lint: OK"

  # Defense-in-depth: ensure IOPCIMatch strictly targets 8086:7f50 and never NVIDIA HDMI 10de:22eb
  "$PY" - "$KEXT_SRC/Contents/Info.plist" <<'PYEOF'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    info = plistlib.loads(f.read())
pers = info.get("IOKitPersonalities", {})
if not pers:
    raise SystemExit("No IOKitPersonalities found in VoodooHDA_BL Info.plist")
for name, p in pers.items():
    match = str(p.get("IOPCIMatch", "")).strip().lower()
    if match != "0x7f508086":
        raise SystemExit(f"Unsafe IOPCIMatch in personality {name!r}: {match!r} (must be '0x7f508086')")
    if "IOPCIClassMatch" in p:
        raise SystemExit(f"Unsafe IOPCIClassMatch present in personality {name!r}")
print("Verified strict IOPCIMatch=0x7f508086 (no class wildcard): OK")
PYEOF
else
  log "Mode: --config-only (skipping VoodooHDA_BL.kext copy)"
fi

# ---------- 2. Dry-run against standalone --config ----------
if [ -n "$CONFIG_ARG" ]; then
  guard_forbidden_path "$CONFIG_ARG"
  [ -f "$CONFIG_ARG" ] || die "Config file not found: $CONFIG_ARG"
  log "[dry-run] Previewing config patch against: $CONFIG_ARG (layout=$LAYOUT)"
  "$PY" "$PATCHER" --config "$CONFIG_ARG" --layout "$LAYOUT" --dry-run
  log "[dry-run] Would NOT touch /Library/Extensions or AuxKC, and would NOT reboot."
  exit 0
fi

# ---------- 3. Resolve EFI mount / target ----------
if [ -n "$EFI_ARG" ]; then
  guard_forbidden_path "$EFI_ARG"
  [ -f "$EFI_ARG/EFI/OC/config.plist" ] || die "No EFI/OC/config.plist found under --efi $EFI_ARG"
  EFI_VOL="$EFI_ARG"
else
  for cand in /Volumes/OCBOOT /Volumes/EFI; do
    if [ -f "$cand/EFI/OC/config.plist" ]; then EFI_VOL="$cand"; break; fi
  done
fi

if [ -z "$EFI_VOL" ]; then
  if [ "$DRY_RUN" -eq 1 ]; then
    log "[dry-run] No mounted EFI found at /Volumes/OCBOOT or /Volumes/EFI."
    log "[dry-run] Pass --efi <mount-or-test-root> or --config <path> to preview a specific config.plist."
    log "[dry-run] Real install would: mount OCBOOT (disk1s2), back up EFI/OC to backups/speaker-<TS>/, copy VoodooHDA_BL.kext (unless --config-only), run config-patch.py --layout $LAYOUT, verify plutil -lint, and unmount."
    log "[dry-run] Would NOT touch /Library/Extensions or AuxKC, and would NOT reboot."
    exit 0
  fi

  CAND_DEVS="$("$PY" - <<'PYEOF'
import plistlib, subprocess
raw = subprocess.run(["/usr/sbin/diskutil", "list", "-plist"], capture_output=True, check=True).stdout
data = plistlib.loads(raw)
preferred, others = [], []
def walk(o):
    if isinstance(o, dict):
        if o.get("Content") == "EFI" and o.get("DeviceIdentifier"):
            dev = o["DeviceIdentifier"]
            name = str(o.get("VolumeName", "") or "")
            if name.upper() == "OCBOOT" or dev == "disk1s2":
                preferred.append(dev)
            else:
                others.append(dev)
        for v in o.values():
            walk(v)
    elif isinstance(o, list):
        for v in o:
            walk(v)
walk(data)
print("\n".join(preferred + [d for d in others if d not in preferred]))
PYEOF
)"
  [ -n "$CAND_DEVS" ] || die "No EFI partitions found via diskutil"

  for dev in $CAND_DEVS; do
    MP="$(diskutil info -plist "$dev" 2>/dev/null | "$PY" -c 'import sys,plistlib; print(plistlib.loads(sys.stdin.buffer.read()).get("MountPoint","") or "")' 2>/dev/null || true)"
    if [ -z "$MP" ]; then
      if [ "$(id -u)" -ne 0 ]; then
        die "EFI partition /dev/$dev is not mounted; mounting requires privileges (run with sudo, or mount it and pass --efi <mount>)."
      fi
      log "Mounting /dev/$dev ..."
      diskutil mount "$dev" >/dev/null 2>&1 || continue
      MP="$(diskutil info -plist "$dev" 2>/dev/null | "$PY" -c 'import sys,plistlib; print(plistlib.loads(sys.stdin.buffer.read()).get("MountPoint","") or "")' 2>/dev/null || true)"
      if [ -n "$MP" ] && [ -f "$MP/EFI/OC/config.plist" ]; then
        EFI_VOL="$MP"; MOUNTED_BY_US=1; break
      fi
      [ -z "$MP" ] || diskutil unmount "$MP" >/dev/null 2>&1 || true
    elif [ -f "$MP/EFI/OC/config.plist" ]; then
      EFI_VOL="$MP"; break
    fi
  done
fi

[ -n "$EFI_VOL" ] || die "Could not locate EFI/OC/config.plist on any EFI partition"
guard_forbidden_path "$EFI_VOL"
OC_DIR="$EFI_VOL/EFI/OC"
CFG_PATH="$OC_DIR/config.plist"
DEST_KEXT="$OC_DIR/Kexts/VoodooHDA_BL.kext"
[ -f "$CFG_PATH" ] || die "Target config.plist not found: $CFG_PATH"

log "Target OpenCore dir: $OC_DIR"

# ---------- 4. Dry-run preview against EFI target ----------
if [ "$DRY_RUN" -eq 1 ]; then
  if [ "$CONFIG_ONLY" -eq 0 ]; then
    log "[dry-run] Would atomically install $KEXT_SRC -> $DEST_KEXT"
  elif [ -d "$DEST_KEXT" ]; then
    log "[dry-run] --config-only: keeping existing $DEST_KEXT"
  else
    log "[dry-run] WARNING: --config-only specified but $DEST_KEXT does not exist yet"
  fi
  log "[dry-run] Would back up $OC_DIR to ${BACKUP_OVERRIDE:-$REPO_ROOT/backups/speaker-<timestamp>}/OC"
  log "[dry-run] Running config-patch.py --dry-run (layout=$LAYOUT):"
  "$PY" "$PATCHER" --config "$CFG_PATH" --layout "$LAYOUT" --dry-run
  log "[dry-run] Would NOT touch /Library/Extensions or AuxKC, and would NOT reboot."
  exit 0
fi

# ---------- 5. Pre-flight checks before write ----------
if [ ! -w "$OC_DIR" ] || [ ! -w "$CFG_PATH" ]; then
  die "Target OpenCore directory is not writable: $OC_DIR (re-run with sudo if needed)"
fi
plutil -lint "$CFG_PATH" >/dev/null || die "Existing config.plist failed plutil -lint: $CFG_PATH"
if [ "$CONFIG_ONLY" -eq 1 ] && [ ! -f "$DEST_KEXT/Contents/MacOS/VoodooHDA_BL" ]; then
  die "--config-only specified, but $DEST_KEXT/Contents/MacOS/VoodooHDA_BL is missing"
fi

# ---------- 6. Timestamped full backup ----------
TS="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="${BACKUP_OVERRIDE:-$REPO_ROOT/backups/speaker-$TS}"
guard_forbidden_path "$BACKUP_DIR"
[ ! -e "$BACKUP_DIR" ] || die "Backup destination already exists: $BACKUP_DIR"
mkdir -p "$BACKUP_DIR"
cp -R "$OC_DIR" "$BACKUP_DIR/OC"
cp -p "$CFG_PATH" "$BACKUP_DIR/config.plist.original"
plutil -lint "$BACKUP_DIR/OC/config.plist" >/dev/null || die "Backup config.plist failed lint verification"
log "Backed up EFI/OC -> $BACKUP_DIR/OC"

# ---------- 7. Atomic kext install (unless --config-only) ----------
if [ "$CONFIG_ONLY" -eq 0 ]; then
  mkdir -p "$OC_DIR/Kexts"
  STAGE="$OC_DIR/Kexts/.VoodooHDA_BL.kext.new-tmp"
  OLD="$OC_DIR/Kexts/.VoodooHDA_BL.kext.old-tmp"
  rm -rf "$STAGE" "$OLD"
  cp -R "$KEXT_SRC" "$STAGE"
  chmod 755 "$STAGE/Contents/MacOS/VoodooHDA_BL" || true
  [ -f "$STAGE/Contents/MacOS/VoodooHDA_BL" ] || { rm -rf "$STAGE"; die "Staged kext missing executable"; }
  plutil -lint "$STAGE/Contents/Info.plist" >/dev/null || { rm -rf "$STAGE"; die "Staged kext Info.plist failed lint"; }
  # Verify staged binary and plist match source SHA-256
  "$PY" - "$SHA_FILE" "$STAGE" <<'PYEOF'
import hashlib, os, sys
sha_file, stage = sys.argv[1], sys.argv[2]
with open(sha_file, "r", encoding="utf-8") as f:
    for line in f:
        line = line.strip()
        if not line:
            continue
        expected, rel = line.split(None, 1)
        rel = rel.lstrip("*")
        if rel.startswith("./"):
            rel = rel[2:]
        for prefix in ("speaker/VoodooHDA_BL.kext/", "VoodooHDA_BL.kext/"):
            if rel.startswith(prefix):
                rel_in_kext = rel[len(prefix):]
                break
        else:
            continue
        path = os.path.join(stage, rel_in_kext)
        h = hashlib.sha256()
        with open(path, "rb") as bf:
            for chunk in iter(lambda: bf.read(65536), b""):
                h.update(chunk)
        if h.hexdigest() != expected:
            raise SystemExit(f"Staged SHA-256 mismatch for {rel}: got {h.hexdigest()}, want {expected}")
print("Verified staged VoodooHDA_BL.kext SHA-256: OK")
PYEOF
  if [ -e "$DEST_KEXT" ]; then
    mv "$DEST_KEXT" "$OLD"
  fi
  mv "$STAGE" "$DEST_KEXT"
  rm -rf "$OLD"
  log "Installed VoodooHDA_BL.kext atomically -> $DEST_KEXT"
fi

# ---------- 8. Patch config.plist atomically via speaker/config-patch.py ----------
"$PY" "$PATCHER" --config "$CFG_PATH" --layout "$LAYOUT" --diff-out "$BACKUP_DIR/config.patch.diff"
cp -p "$CFG_PATH" "$BACKUP_DIR/config.plist.applied"

# ---------- 9. Final verification ----------
plutil -lint "$CFG_PATH" >/dev/null || die "Final plutil -lint failed on $CFG_PATH — rollback with: scripts/rollback-speaker-efi.sh --backup \"$BACKUP_DIR\""
[ -f "$DEST_KEXT/Contents/MacOS/VoodooHDA_BL" ] || die "Final check failed: $DEST_KEXT/Contents/MacOS/VoodooHDA_BL missing"
sync

cat <<EOF

Install complete (no reboot performed; /Library/Extensions and AuxKC untouched).
  Backup:   $BACKUP_DIR
  Rollback: scripts/rollback-speaker-efi.sh --backup "$BACKUP_DIR"

Next steps:
  1. Reboot manually when ready.
  2. After boot, run: scripts/check-audio.sh
EOF
