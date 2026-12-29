#!/usr/bin/env bash
# =============================================================================
# rollback-speaker-efi.sh — Safely restore OpenCore EFI/OC/config.plist and
# VoodooHDA_BL.kext from a backup under backups/ (or --backup <dir>).
#
# Usage:
#   scripts/rollback-speaker-efi.sh [--dry-run] [--backup <dir>] [--efi <mount>]
#
# Safety:
#   - Supports --dry-run (never mounts or writes anything).
#   - Refuses to touch /Library/Extensions, /Library/KernelCollections, AuxKC, or /System.
#   - Uses plistlib.loads (never load on a pipe) for diskutil plist parsing.
#   - Validates backup config.plist with plutil -lint and swaps atomically.
#   - Never calls sudo and never auto-reboots.
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PY="${PYTHON3:-/usr/bin/python3}"

DRY_RUN=0
BACKUP_DIR=""
EFI_ARG=""
MOUNTED_BY_US=0
EFI_VOL=""

usage() {
  cat <<'EOF'
Usage: scripts/rollback-speaker-efi.sh [options]

Options:
  --dry-run         Preview actions without mounting EFI or modifying any files.
  --backup <dir>    Backup directory containing OC/config.plist (default: latest in backups/).
  --efi <mount>     EFI mount point (or test directory) containing EFI/OC/config.plist.
  -h, --help        Show this help message.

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

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --backup)
      [ $# -ge 2 ] || die "--backup requires a directory argument"
      BACKUP_DIR="$2"; shift ;;
    --efi)
      [ $# -ge 2 ] || die "--efi requires a path argument"
      EFI_ARG="$2"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown option: $1 (try --help)" ;;
  esac
  shift
done

[ -x "$PY" ] || die "python3 not found at $PY"
command -v plutil >/dev/null 2>&1 || die "plutil not found"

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

# ---------- 1. Resolve backup directory ----------
if [ -z "$BACKUP_DIR" ]; then
  BACKUP_DIR="$(ls -dt "$REPO_ROOT"/backups/* 2>/dev/null | while IFS= read -r d; do
    if [ -f "$d/OC/config.plist" ]; then printf '%s\n' "$d"; break; fi
  done || true)"
fi
[ -n "$BACKUP_DIR" ] || die "No backup directory found under $REPO_ROOT/backups/ (pass --backup <dir>)"
BACKUP_CFG="$BACKUP_DIR/OC/config.plist"
[ -f "$BACKUP_CFG" ] || die "Backup config.plist not found: $BACKUP_CFG"
BACKUP_KEXT="$BACKUP_DIR/OC/Kexts/VoodooHDA_BL.kext"

log "Backup source: $BACKUP_DIR"
log "  config.plist: $BACKUP_CFG"
if [ -d "$BACKUP_KEXT" ]; then
  log "  VoodooHDA_BL.kext: present in backup (will restore)"
else
  log "  VoodooHDA_BL.kext: absent in backup (will remove from EFI/OC/Kexts)"
fi

plutil -lint "$BACKUP_CFG" >/dev/null || die "Backup config.plist failed plutil -lint: $BACKUP_CFG"
log "Backup config.plist lint: OK"

# ---------- 2. Resolve EFI mount / target ----------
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
    log "[dry-run] Pass --efi <mount-or-test-root> to preview against a specific EFI tree."
    log "[dry-run] Would locate EFI partition (preferring OCBOOT), mount it, restore config.plist atomically, sync VoodooHDA_BL.kext, verify plutil -lint, and unmount."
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
DEST_CFG="$OC_DIR/config.plist"
DEST_KEXT="$OC_DIR/Kexts/VoodooHDA_BL.kext"
[ -f "$DEST_CFG" ] || die "Target config.plist not found: $DEST_CFG"

log "Target OpenCore dir: $OC_DIR"

# ---------- 3. Dry-run preview ----------
if [ "$DRY_RUN" -eq 1 ]; then
  log "[dry-run] Would atomically replace $DEST_CFG from $BACKUP_CFG"
  if diff -u "$DEST_CFG" "$BACKUP_CFG" >/dev/null 2>&1; then
    log "[dry-run] config.plist diff: identical (no content change)"
  else
    log "[dry-run] config.plist diff summary (redacting potential PlatformInfo values):"
    "$PY" - "$DEST_CFG" "$BACKUP_CFG" <<'PYEOF'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    cur = plistlib.loads(f.read())
with open(sys.argv[2], "rb") as f:
    bak = plistlib.loads(f.read())

def summarize(cfg, label):
    ka = [e.get("BundlePath", "?") for e in cfg.get("Kernel", {}).get("Add", []) if e.get("Enabled", False)]
    vhda = [e for e in cfg.get("Kernel", {}).get("Add", []) if "voodoohda" in str(e.get("BundlePath", "")).lower()]
    ba = str(cfg.get("NVRAM", {}).get("Add", {}).get("7C436110-AB2A-4BBB-A880-FE41995C9F82", {}).get("boot-args", ""))
    audio_ba = [t for t in ba.split() if t.startswith(("voodoo-", "alc", "nmxaudio"))]
    print(f"  {label}: enabled_kexts={len(ka)}, voodoohda_entries={[(e.get('BundlePath'), e.get('Enabled')) for e in vhda]}, audio_boot_args={audio_ba}")

summarize(cur, "current")
summarize(bak, "backup ")
PYEOF
  fi
  if [ -d "$BACKUP_KEXT" ]; then
    log "[dry-run] Would restore $BACKUP_KEXT -> $DEST_KEXT"
  elif [ -d "$DEST_KEXT" ]; then
    log "[dry-run] Would remove $DEST_KEXT"
  else
    log "[dry-run] $DEST_KEXT already absent (no kext change)"
  fi
  log "[dry-run] Would run plutil -lint on restored config.plist."
  log "[dry-run] Would NOT touch /Library/Extensions or AuxKC, and would NOT reboot."
  exit 0
fi

# ---------- 4. Check write permissions ----------
if [ ! -w "$OC_DIR" ] || [ ! -w "$DEST_CFG" ]; then
  die "Target OpenCore directory is not writable: $OC_DIR (re-run with sudo if needed)"
fi

# ---------- 5. Atomic restore of config.plist ----------
"$PY" - "$BACKUP_CFG" "$DEST_CFG" <<'PYEOF'
import os, plistlib, shutil, subprocess, sys
src, dst = sys.argv[1], sys.argv[2]
with open(src, "rb") as f:
    raw = f.read()
plistlib.loads(raw)
tmp = dst + ".rollback-tmp"
with open(tmp, "wb") as f:
    f.write(raw)
shutil.copymode(dst, tmp)
rc = subprocess.run(["plutil", "-lint", tmp], capture_output=True, text=True)
if rc.returncode != 0:
    os.unlink(tmp)
    raise SystemExit(f"plutil -lint failed on staged config.plist: {rc.stderr or rc.stdout}")
os.replace(tmp, dst)
PYEOF
plutil -lint "$DEST_CFG" >/dev/null || die "Restored config.plist failed final plutil -lint"
log "Restored config.plist atomically and verified plutil -lint: OK"

# ---------- 6. Restore or remove VoodooHDA_BL.kext ----------
mkdir -p "$OC_DIR/Kexts"
if [ -d "$BACKUP_KEXT" ]; then
  STAGE="$OC_DIR/Kexts/.VoodooHDA_BL.kext.restore-tmp"
  OLD="$OC_DIR/Kexts/.VoodooHDA_BL.kext.prev-tmp"
  rm -rf "$STAGE" "$OLD"
  cp -R "$BACKUP_KEXT" "$STAGE"
  [ -f "$STAGE/Contents/MacOS/VoodooHDA_BL" ] || { rm -rf "$STAGE"; die "Backup kext missing Contents/MacOS/VoodooHDA_BL"; }
  if [ -e "$DEST_KEXT" ]; then
    mv "$DEST_KEXT" "$OLD"
  fi
  mv "$STAGE" "$DEST_KEXT"
  rm -rf "$OLD"
  log "Restored VoodooHDA_BL.kext -> $DEST_KEXT"
else
  if [ -e "$DEST_KEXT" ]; then
    rm -rf "$DEST_KEXT"
    log "Removed VoodooHDA_BL.kext (absent in backup)"
  else
    log "VoodooHDA_BL.kext already absent"
  fi
fi

sync
log "Rollback complete from $BACKUP_DIR."
log "Next step: reboot manually when ready (this script never auto-reboots)."
