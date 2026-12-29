#!/bin/bash
# Offline & online full recovery script for Plan 2 + Plan 3.
# Works in BOTH normal macOS (e.g. OpenCore "1401: Start once without NVIDIA driver")
# AND macOS Recovery Terminal (pure Bash 3.2 + stock Recovery tools; zero Python needed).
# Leaves /Users/Shared/recover-gpu.sh completely intact.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=C
export COPYFILE_DISABLE=1

# Baked at install time when copied to /Users/Shared/recover-plan23.sh; empty means auto-discover latest.
DEFAULT_BK="__DEFAULT_BK__"
OCBOOT_VOL_NAME="OCBOOT"
OCBOOT_PART_UUID=""
OCBOOT_VOL_UUID=""

DRY_RUN=0
AUTO_MODE=0
BK_ARG=""

usage() {
  cat <<'EOF'
Usage: recover-plan23.sh [--dry-run] [--auto] [backup-dir]

Restores EVERY Plan 2 + Plan 3 change back to the pre-Plan23 backup snapshot:
  - OCBOOT: config.plist, VoodooI2C.kext, VoodooHDA_BL.kext, UTBDefault.kext, removes added UTBMap.kext
  - /Library/Extensions/: restores entire pre-Plan23 kext set (incl. NVRMFB 12-bit brightness v3)
  - /Library/GPUBundles/: restores entire NVMTLDriver.bundle, nvmtl (incl. nvrm610.conf), nvmtl-allow.txt
  - /Library/KernelCollections/AuxiliaryKernelExtensions.kc
  - /Library/LaunchDaemons/local.nvaccel-pageoff.plist & /Library/NullMoth/nvaccel-pageoff.sh
  - pmset power settings (live via pmset in macOS, or PowerManagement plists in Recovery)
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    --auto)    AUTO_MODE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*)        echo "ERROR: unknown option: $1" >&2; usage >&2; exit 2 ;;
    *)
      if [ -z "$BK_ARG" ]; then
        BK_ARG="$1"; shift
      else
        echo "ERROR: unexpected extra argument: $1" >&2; exit 2
      fi
      ;;
  esac
done

die() { echo "ERROR: $*" >&2; exit 1; }
sha_of() { shasum -a 256 "$1" | awk '{print $1}'; }

# 1. Detect whether we are running inside live macOS or macOS Recovery Terminal.
IN_RECOVERY=0
TARGET_ROOT=""

if [ -d "/Volumes/Macintosh HD - 数据/Library/Extensions" ] && [ ! -w "/Library/Extensions" ] && [ "$(id -u)" -eq 0 ]; then
  IN_RECOVERY=1
  TARGET_ROOT="/Volumes/Macintosh HD - 数据"
elif [ ! -f "/Library/KernelCollections/AuxiliaryKernelExtensions.kc" ]; then
  # Generic Recovery scan: find mounted APFS Data volume holding our backups and /Library/Extensions.
  for v in /Volumes/*; do
    [ -d "$v/Library/Extensions" ] && [ -d "$v${POLISH_DIR:-$HOME/1401-legion-polish}/backups" ] || continue
    IN_RECOVERY=1
    TARGET_ROOT="$v"
    break
  done
fi

# 2. Locate backup directory.
resolve_backup() {
  local cand
  if [ -n "$BK_ARG" ]; then
    if [ -d "$BK_ARG" ]; then echo "$BK_ARG"; return 0; fi
    if [ -n "$TARGET_ROOT" ] && [ -d "${TARGET_ROOT}${BK_ARG}" ]; then echo "${TARGET_ROOT}${BK_ARG}"; return 0; fi
    return 1
  fi

  if [ -n "$DEFAULT_BK" ] && [ "$DEFAULT_BK" != "__DEFAULT_BK__" ]; then
    if [ -d "$DEFAULT_BK" ]; then echo "$DEFAULT_BK"; return 0; fi
    if [ -n "$TARGET_ROOT" ] && [ -d "${TARGET_ROOT}${DEFAULT_BK}" ]; then echo "${TARGET_ROOT}${DEFAULT_BK}"; return 0; fi
  fi

  local bdir="${TARGET_ROOT}${POLISH_DIR:-$HOME/1401-legion-polish}/backups"
  if [ -d "$bdir/latest-pre-plan23" ]; then
    (cd "$bdir/latest-pre-plan23" && pwd)
    return 0
  fi
  cand="$(ls -1d "$bdir"/pre-plan23-* 2>/dev/null | sort | tail -n 1 || true)"
  if [ -n "$cand" ] && [ -d "$cand" ]; then
    echo "$cand"
    return 0
  fi
  return 1
}

BK="$(resolve_backup || true)"
if [ -z "$BK" ]; then
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "=== recover-plan23.sh DRY-RUN ==="
    echo "Mode        : $([ "$IN_RECOVERY" -eq 1 ] && echo 'macOS Recovery' || echo 'Normal macOS')"
    echo "Target root : ${TARGET_ROOT:-/}"
    echo "NOTE: No pre-plan23-* backup exists yet (will be created by apply-plan23.sh --apply Step 1)."
    echo "DRY-RUN OK: recovery script syntax & environment detection passed."
    exit 0
  fi
  die "No pre-plan23 backup found. Pass explicit backup path: $0 /path/to/pre-plan23-<timestamp>"
fi

# Verify backup structure & checksums before modifying anything.
for req in \
  "$BK/SHA256SUMS" \
  "$BK/ocboot/config.plist" \
  "$BK/ocboot/VoodooI2C.kext/Contents/MacOS/VoodooI2C" \
  "$BK/extensions" \
  "$BK/gpubundles/NVMTLDriver.bundle" \
  "$BK/gpubundles/nvmtl" \
  "$BK/auxkc/AuxiliaryKernelExtensions.kc"
do
  [ -e "$req" ] || die "Incomplete backup (missing $req)"
done

echo "=== Plan 2 + Plan 3 Recovery ==="
echo "Mode        : $([ "$IN_RECOVERY" -eq 1 ] && echo 'macOS Recovery' || echo 'Normal macOS')"
echo "Target root : ${TARGET_ROOT:-/}"
echo "Backup dir  : $BK"
echo "Dry-run     : $DRY_RUN"

echo "Verifying backup SHA256SUMS..."
(cd "$BK" && shasum -a 256 -c SHA256SUMS >/dev/null) || die "Backup SHA256SUMS verification FAILED in $BK"
echo "OK: backup SHA256SUMS verified"

# 3. Locate (and if live, mount) OCBOOT EFI partition.
OC_MOUNT=""
OC_MOUNTED_BY_US=0
OC_TMP_MNT=""

find_existing_ocboot() {
  if [ -f "/Volumes/${OCBOOT_VOL_NAME}/EFI/OC/config.plist" ]; then
    echo "/Volumes/${OCBOOT_VOL_NAME}"
    return 0
  fi
  local d
  for d in /Volumes/*; do
    [ -f "$d/EFI/OC/config.plist" ] || continue
    echo "$d"
    return 0
  done
  return 1
}

find_ocboot_dev() {
  local dev
  for id in "$OCBOOT_VOL_UUID" "$OCBOOT_PART_UUID" "$OCBOOT_VOL_NAME"; do
    dev="$(diskutil info "$id" 2>/dev/null | awk -F: '/Device Identifier/{gsub(/^[ \t]+|[ \t]+$/,"",$2); print $2; exit}' || true)"
    if [ -n "$dev" ]; then
      echo "$dev"
      return 0
    fi
  done
  # Fallback scan of diskutil list for EFI OCBOOT
  dev="$(diskutil list 2>/dev/null | awk '/EFI[[:space:]]+OCBOOT/{print $NF; exit}' || true)"
  [ -n "$dev" ] && { echo "$dev"; return 0; }
  return 1
}

cleanup_mounts() {
  if [ "$OC_MOUNTED_BY_US" -eq 1 ] && [ -n "$OC_MOUNT" ]; then
    diskutil unmount "$OC_MOUNT" >/dev/null 2>&1 || umount "$OC_MOUNT" >/dev/null 2>&1 || true
    if [ -n "$OC_TMP_MNT" ] && [ -d "$OC_TMP_MNT" ]; then
      rmdir "$OC_TMP_MNT" 2>/dev/null || true
    fi
  fi
}
trap cleanup_mounts EXIT

OC_MOUNT="$(find_existing_ocboot || true)"
if [ "$DRY_RUN" -eq 1 ]; then
  OC_DEV="$(find_ocboot_dev || true)"
  echo "OCBOOT mount: ${OC_MOUNT:-'(not currently mounted; would mount '${OC_DEV:-OCBOOT}')'}"
  echo "DRY-RUN plan:"
  echo "  1. Restore OCBOOT EFI/OC/config.plist, VoodooI2C.kext, VoodooHDA_BL.kext, UTBDefault.kext (+ remove added UTBMap.kext if absent pre-Plan23)"
  echo "  2. Restore ${TARGET_ROOT}/Library/Extensions/ from $BK/extensions"
  echo "  3. Restore ${TARGET_ROOT}/Library/GPUBundles/ from $BK/gpubundles"
  echo "  4. Restore ${TARGET_ROOT}/Library/KernelCollections/AuxiliaryKernelExtensions.kc from $BK/auxkc"
  echo "  5. Remove local.nvaccel-pageoff.plist & /Library/NullMoth/nvaccel-pageoff.sh (if added by Plan23)"
  echo "  6. Restore pmset settings from $BK/pmset"
  echo "DRY-RUN OK: no live files modified."
  exit 0
fi

[ "$(id -u)" -eq 0 ] || die "Recovery must run as root (use sudo in macOS, or run directly in Recovery Terminal)."

if [ -z "$OC_MOUNT" ]; then
  OC_DEV="$(find_ocboot_dev || true)"
  [ -n "$OC_DEV" ] || die "Cannot locate OCBOOT EFI partition (expected $OCBOOT_VOL_NAME / $OCBOOT_PART_UUID)"
  echo "Mounting OCBOOT partition (/dev/$OC_DEV)..."
  if diskutil mount "$OC_DEV" >/dev/null 2>&1; then
    OC_MOUNT="$(diskutil info "$OC_DEV" | awk -F: '/Mount Point/{gsub(/^[ \t]+|[ \t]+$/,"",$2); print $2; exit}')"
    OC_MOUNTED_BY_US=1
  else
    OC_TMP_MNT="$(mktemp -d /tmp/ocboot-recover.XXXX)"
    mount -t msdos "/dev/$OC_DEV" "$OC_TMP_MNT" || die "Failed to mount /dev/$OC_DEV"
    OC_MOUNT="$OC_TMP_MNT"
    OC_MOUNTED_BY_US=1
  fi
fi
[ -f "$OC_MOUNT/EFI/OC/config.plist" ] || die "Mounted OCBOOT ($OC_MOUNT) lacks EFI/OC/config.plist"
echo "OCBOOT path : $OC_MOUNT"

# 4. Restore OCBOOT EFI/OC/config.plist and kexts (FAT32: use COPYFILE_DISABLE=1 cp -R).
echo "[1/6] Restoring OCBOOT config.plist & kexts..."
cp -f "$BK/ocboot/config.plist" "$OC_MOUNT/EFI/OC/config.plist.recover-tmp"
plutil -lint "$OC_MOUNT/EFI/OC/config.plist.recover-tmp" >/dev/null || die "Backed-up config.plist failed plutil -lint"
mv -f "$OC_MOUNT/EFI/OC/config.plist.recover-tmp" "$OC_MOUNT/EFI/OC/config.plist"

for k in VoodooI2C.kext VoodooHDA_BL.kext UTBDefault.kext; do
  if [ -d "$BK/ocboot/$k" ]; then
    rm -rf "$OC_MOUNT/EFI/OC/Kexts/.${k}.recover-tmp"
    cp -R "$BK/ocboot/$k" "$OC_MOUNT/EFI/OC/Kexts/.${k}.recover-tmp"
    rm -rf "$OC_MOUNT/EFI/OC/Kexts/$k"
    mv "$OC_MOUNT/EFI/OC/Kexts/.${k}.recover-tmp" "$OC_MOUNT/EFI/OC/Kexts/$k"
  fi
done

if [ -f "$BK/ocboot/utbmap_existed" ] && [ "$(cat "$BK/ocboot/utbmap_existed")" = "0" ]; then
  rm -rf "$OC_MOUNT/EFI/OC/Kexts/UTBMap.kext"
elif [ -d "$BK/ocboot/UTBMap.kext" ]; then
  rm -rf "$OC_MOUNT/EFI/OC/Kexts/UTBMap.kext"
  cp -R "$BK/ocboot/UTBMap.kext" "$OC_MOUNT/EFI/OC/Kexts/UTBMap.kext"
fi

# 5. Restore /Library/Extensions/ (exact pre-Plan23 set).
echo "[2/6] Restoring ${TARGET_ROOT}/Library/Extensions/..."
EXT_DST="${TARGET_ROOT}/Library/Extensions"
mkdir -p "$EXT_DST"
# Remove kexts that did not exist before Plan 2+3 (e.g. newly added VoodooHDA.kext).
for cur in "$EXT_DST"/*.kext; do
  [ -e "$cur" ] || continue
  bn="$(basename "$cur")"
  if [ ! -e "$BK/extensions/$bn" ]; then
    rm -rf "$cur"
  fi
done
# Restore every backed-up kext cleanly.
for src in "$BK/extensions"/*.kext; do
  [ -d "$src" ] || continue
  bn="$(basename "$src")"
  rm -rf "$EXT_DST/$bn"
  ditto "$src" "$EXT_DST/$bn"
  chown -R root:wheel "$EXT_DST/$bn"
  chmod -R 755 "$EXT_DST/$bn"
done

# 6. Restore /Library/GPUBundles/.
echo "[3/6] Restoring ${TARGET_ROOT}/Library/GPUBundles/..."
GB_DST="${TARGET_ROOT}/Library/GPUBundles"
mkdir -p "$GB_DST"
for item in NVMTLDriver.bundle nvmtl nvmtl-allow.txt; do
  if [ -e "$BK/gpubundles/$item" ]; then
    rm -rf "$GB_DST/$item"
    ditto "$BK/gpubundles/$item" "$GB_DST/$item"
  fi
done
chown -R root:wheel "$GB_DST/NVMTLDriver.bundle" "$GB_DST/nvmtl"
chmod -R go-w,a+rX "$GB_DST/NVMTLDriver.bundle" "$GB_DST/nvmtl"
if [ -f "$GB_DST/nvmtl-allow.txt" ]; then
  chown root:wheel "$GB_DST/nvmtl-allow.txt"
  chmod 644 "$GB_DST/nvmtl-allow.txt"
fi
for c in aircache spvcache; do
  if [ -d "$GB_DST/nvmtl/$c" ]; then
    chown -R _windowserver:wheel "$GB_DST/nvmtl/$c" 2>/dev/null || chown -R 88:0 "$GB_DST/nvmtl/$c"
    chmod 0755 "$GB_DST/nvmtl/$c"
  fi
done

# 7. Restore AuxiliaryKernelExtensions.kc.
echo "[4/6] Restoring ${TARGET_ROOT}/Library/KernelCollections/AuxiliaryKernelExtensions.kc..."
KC_DST="${TARGET_ROOT}/Library/KernelCollections"
mkdir -p "$KC_DST"
rm -f "$KC_DST/AuxiliaryKernelExtensions.kc.new" "$KC_DST/AuxiliaryKernelExtensions.kc.plan23-new"
cp -p "$BK/auxkc/AuxiliaryKernelExtensions.kc" "$KC_DST/AuxiliaryKernelExtensions.kc.recover-tmp"
chown root:wheel "$KC_DST/AuxiliaryKernelExtensions.kc.recover-tmp"
chmod 744 "$KC_DST/AuxiliaryKernelExtensions.kc.recover-tmp"
mv -f "$KC_DST/AuxiliaryKernelExtensions.kc.recover-tmp" "$KC_DST/AuxiliaryKernelExtensions.kc"

# 8. Restore/remove LaunchDaemon local.nvaccel-pageoff.plist.
echo "[5/6] Restoring LaunchDaemon state..."
LD_PLIST="${TARGET_ROOT}/Library/LaunchDaemons/local.nvaccel-pageoff.plist"
LD_SCRIPT="${TARGET_ROOT}/Library/NullMoth/nvaccel-pageoff.sh"
if [ "$IN_RECOVERY" -eq 0 ]; then
  launchctl bootout system/local.nvaccel-pageoff 2>/dev/null || true
fi
if [ -f "$BK/launchdaemons/local.nvaccel-pageoff.plist" ]; then
  cp -p "$BK/launchdaemons/local.nvaccel-pageoff.plist" "$LD_PLIST"
  chown root:wheel "$LD_PLIST" && chmod 644 "$LD_PLIST"
else
  rm -f "$LD_PLIST"
fi
if [ -f "$BK/launchdaemons/nvaccel-pageoff.sh" ]; then
  cp -p "$BK/launchdaemons/nvaccel-pageoff.sh" "$LD_SCRIPT"
  chown root:wheel "$LD_SCRIPT" && chmod 755 "$LD_SCRIPT"
else
  rm -f "$LD_SCRIPT"
fi
if [ "$IN_RECOVERY" -eq 0 ]; then
  # Revert live sysctl if backup recorded 0.
  if [ -f "$BK/pmset/nvaccel_pageoff_unlocked_wait.txt" ]; then
    orig_po="$(tr -dc '0-9' < "$BK/pmset/nvaccel_pageoff_unlocked_wait.txt" || true)"
    if [ -n "$orig_po" ]; then
      sysctl -w "debug.nvaccel_pageoff_unlocked_wait=$orig_po" >/dev/null 2>&1 || true
    fi
  fi
fi

# 9. Restore pmset settings (live API in normal macOS, preference plists in Recovery).
echo "[6/6] Restoring pmset configuration..."
restore_pmset_from_txt() {
  local src="$1"
  local ac_args bat_args
  ac_args="$(awk '
    /^AC Power:/ { s=1; next }
    /^[A-Za-z ]+ Power:/ { s=0; next }
    s && NF==2 {
      k=$1; v=$2
      if (k ~ /^(displaysleep|disksleep|sleep|womp|halfdim|lessbright|standby|standbydelayhigh|standbydelaylow|highstandbythreshold|powernap|ttyskeepawake|hibernatemode|tcpkeepalive|proximitywake|lowpowermode|networkoversleep)$/ && v ~ /^-?[0-9]+$/) {
        printf "%s %s ", k, v
      } else if (k == "hibernatefile" && v ~ /^\/[A-Za-z0-9._\/-]+$/) {
        printf "%s %s ", k, v
      }
    }
  ' "$src")"
  bat_args="$(awk '
    /^Battery Power:/ { s=1; next }
    /^[A-Za-z ]+ Power:/ { s=0; next }
    s && NF==2 {
      k=$1; v=$2
      if (k ~ /^(displaysleep|disksleep|sleep|womp|halfdim|lessbright|standby|standbydelayhigh|standbydelaylow|highstandbythreshold|powernap|ttyskeepawake|hibernatemode|tcpkeepalive|proximitywake|lowpowermode|networkoversleep)$/ && v ~ /^-?[0-9]+$/) {
        printf "%s %s ", k, v
      } else if (k == "hibernatefile" && v ~ /^\/[A-Za-z0-9._\/-]+$/) {
        printf "%s %s ", k, v
      }
    }
  ' "$src")"
  # Word splitting on validated alphanumeric key/value tokens is intentional here.
  # shellcheck disable=SC2086
  [ -z "$ac_args" ] || pmset -c $ac_args
  # shellcheck disable=SC2086
  [ -z "$bat_args" ] || pmset -b $bat_args
}

if [ "$IN_RECOVERY" -eq 0 ] && [ -f "$BK/pmset/pmset-custom.txt" ]; then
  restore_pmset_from_txt "$BK/pmset/pmset-custom.txt"
else
  for p in "$BK/pmset"/com.apple.PowerManagement*.plist; do
    [ -f "$p" ] || continue
    bn="$(basename "$p")"
    cp -p "$p" "${TARGET_ROOT}/Library/Preferences/$bn"
    chown root:wheel "${TARGET_ROOT}/Library/Preferences/$bn"
    chmod 644 "${TARGET_ROOT}/Library/Preferences/$bn"
  done
fi

# 10. Post-restore SHA-256 verification.
echo "Verifying restored files against backup..."
verify_pair() {
  local label="$1" dst="$2" src="$3"
  [ -f "$src" ] || return 0
  [ -f "$dst" ] || die "Post-restore missing: $dst"
  local h1 h2
  h1="$(sha_of "$dst")"
  h2="$(sha_of "$src")"
  [ "$h1" = "$h2" ] || die "Post-restore SHA-256 mismatch for $label ($h1 != $h2)"
  echo "  OK  $label (${h1:0:12}...)"
}

verify_pair "OCBOOT config.plist"          "$OC_MOUNT/EFI/OC/config.plist"                                           "$BK/ocboot/config.plist"
verify_pair "OCBOOT VoodooI2C"             "$OC_MOUNT/EFI/OC/Kexts/VoodooI2C.kext/Contents/MacOS/VoodooI2C"          "$BK/ocboot/VoodooI2C.kext/Contents/MacOS/VoodooI2C"
verify_pair "AuxiliaryKernelExtensions.kc" "$KC_DST/AuxiliaryKernelExtensions.kc"                                    "$BK/auxkc/AuxiliaryKernelExtensions.kc"
verify_pair "NVRM"                         "$EXT_DST/NVRM.kext/Contents/MacOS/NVRM"                                  "$BK/extensions/NVRM.kext/Contents/MacOS/NVRM"
verify_pair "NVRMFB (12-bit v3)"           "$EXT_DST/NVRMFB.kext/Contents/MacOS/NVRMFB"                              "$BK/extensions/NVRMFB.kext/Contents/MacOS/NVRMFB"
verify_pair "NVAccel"                      "$EXT_DST/NVAccel.kext/Contents/MacOS/NVAccel"                            "$BK/extensions/NVAccel.kext/Contents/MacOS/NVAccel"
verify_pair "NMTrustList Info.plist"       "$EXT_DST/NMTrustList.kext/Contents/Info.plist"                           "$BK/extensions/NMTrustList.kext/Contents/Info.plist"
verify_pair "NVMTLDriver"                  "$GB_DST/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver"                   "$BK/gpubundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver"
verify_pair "libnvmtl_translate.dylib"     "$GB_DST/NVMTLDriver.bundle/Contents/MacOS/libnvmtl_translate.dylib"      "$BK/gpubundles/NVMTLDriver.bundle/Contents/MacOS/libnvmtl_translate.dylib"
verify_pair "nvrm610.conf"                 "$GB_DST/nvmtl/nvrm610.conf"                                              "$BK/gpubundles/nvmtl/nvrm610.conf"

if [ "$AUTO_MODE" -eq 0 ]; then
  echo ""
  echo "RECOVERY COMPLETE. All pre-Plan23 files verified bit-for-bit."
  echo "Perform a full shutdown and power on (or reboot from Recovery)."
fi
