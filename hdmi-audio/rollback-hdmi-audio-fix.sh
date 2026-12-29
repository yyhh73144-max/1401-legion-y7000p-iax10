#!/bin/bash
# Instant rollback script for apply-hdmi-audio-fix.sh.
# Defaults to --dry-run (strictly read-only). Pass --apply explicitly (with sudo) to roll back.
# Removes /Library/Extensions/VoodooHDA.kext (LE), restores/rebuilds AuxKC while preserving
# NVRMFB (12-bit brightness v3) & NVRM (os_map_kernel_space), and re-enables VoodooHDA_BL.kext.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PATCH_PY="$HERE/patch-oc-config.py"
EXT="/Library/Extensions"
KC="/Library/KernelCollections/AuxiliaryKernelExtensions.kc"
KB="/System/Library/KernelCollections/BootKernelExtensions.kc"
KS="/System/Library/KernelCollections/SystemKernelExtensions.kc"
KERNEL_BIN="/System/Library/Kernels/kernel"
KARG=(--allow-missing-kdk)
[ -f "$KERNEL_BIN" ] && KARG+=(--kernel "$KERNEL_BIN")
OC_CFG="/Volumes/OCBOOT/EFI/OC/config.plist"

EXPECTED_NVRMFB_SHA="fdd5f29b67ba0316f185acd01eb9802635227396602f8e3fb9d47e1ac8939ca6"
EXPECTED_NVRM_SHA="3e8402571f74d32d4e5e041870247557340bdab99db123c1e1649e609d173980"

MODE="dry-run"
BK=""
while [ $# -gt 0 ]; do
  case "$1" in
    --apply)   MODE="apply"; shift ;;
    --dry-run) MODE="dry-run"; shift ;;
    --backup)  BK="${2:?--backup requires a directory}"; shift 2 ;;
    -h|--help)
      echo "Usage: $0 [--dry-run | --apply] [--backup <backup-dir>]"
      exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

die() { echo "FAIL: $*" >&2; exit 1; }
sha_of() { shasum -a 256 "$1" | awk '{print $1}'; }

echo "=== HDMI/DP Audio Rollback ($MODE) ==="
[ -f "$OC_CFG" ] || die "OpenCore config not mounted at $OC_CFG"

if [ "$MODE" = "dry-run" ]; then
  echo "Would remove: $EXT/VoodooHDA.kext (if present)"
  if [ -n "$BK" ] && [ -f "$BK/AuxiliaryKernelExtensions.kc" ]; then
    echo "Would restore AuxKC from: $BK/AuxiliaryKernelExtensions.kc"
  else
    echo "Would rebuild AuxKC cleanly without VoodooHDA.kext (preserving NVRMFB & NVRM)"
  fi
  echo ""
  python3 "$PATCH_PY" --dry-run --rollback --config "$OC_CFG"
  echo ""
  echo "DRY-RUN COMPLETE: No system files, AuxKC, or OCBOOT were modified."
  exit 0
fi

[ "$(id -u)" -eq 0 ] || die "--apply requires root (run with sudo)"

# Verify live NVRMFB & NVRM before rollback
[ "$(sha_of "$EXT/NVRMFB.kext/Contents/MacOS/NVRMFB")" = "$EXPECTED_NVRMFB_SHA" ] || die "NVRMFB SHA mismatch before rollback"
[ "$(sha_of "$EXT/NVRM.kext/Contents/MacOS/NVRM")" = "$EXPECTED_NVRM_SHA" ] || die "NVRM SHA mismatch before rollback"

rm -rf "$EXT/VoodooHDA.kext"

if [ -n "$BK" ] && [ -f "$BK/AuxiliaryKernelExtensions.kc" ]; then
  cp -p "$BK/AuxiliaryKernelExtensions.kc" "$KC.rollback-new"
  mv -f "$KC.rollback-new" "$KC"
  echo "OK: restored AuxiliaryKernelExtensions.kc from $BK"
else
  NEWKC="$KC.rollback-new"
  rm -f "$NEWKC"
  kmutil create -n aux --volume-root / "${KARG[@]}" -B "$KB" -S "$KS" --repository "$EXT" -A "$NEWKC" -z \
    || { rm -f "$NEWKC"; die "Rollback AuxKC rebuild failed"; }
  [ -s "$NEWKC" ] || die "Rollback AuxKC rebuild produced empty output"
  mv -f "$NEWKC" "$KC"
  echo "OK: rebuilt AuxiliaryKernelExtensions.kc without VoodooHDA.kext"
fi

if [ -n "$BK" ] && [ -f "$BK/config.plist.before" ]; then
  plutil -lint "$BK/config.plist.before" >/dev/null || die "Backup config.plist failed lint"
  cp -p "$BK/config.plist.before" "$OC_CFG.rollback-new"
  mv -f "$OC_CFG.rollback-new" "$OC_CFG"
  echo "OK: restored $OC_CFG from $BK/config.plist.before"
else
  python3 "$PATCH_PY" --apply --rollback --config "$OC_CFG"
fi

[ "$(sha_of "$EXT/NVRMFB.kext/Contents/MacOS/NVRMFB")" = "$EXPECTED_NVRMFB_SHA" ] || die "POST-CHECK: NVRMFB SHA changed!"
[ "$(sha_of "$EXT/NVRM.kext/Contents/MacOS/NVRM")" = "$EXPECTED_NVRM_SHA" ] || die "POST-CHECK: NVRM SHA changed!"
echo "OK: rollback complete (NVRMFB & NVRM untouched). Reboot manually to restore previous state."
