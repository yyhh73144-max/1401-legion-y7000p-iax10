#!/bin/bash
# apply-nvmtl-v6.sh - Install, offline-dry-run, or roll back NVMTLDriver v6 (P13-P20 + bindless set-2 hazard RAW fix).
#
# Touches ONLY:
#   1. /Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver (+ deep ad-hoc codesign)
#   2. /Library/Extensions/NMTrustList.kext (rebuilt 16/16 post-sign CDHashes)
#   3. /Library/KernelCollections/AuxiliaryKernelExtensions.kc (rebuilt strictly from /Library/Extensions)
#
# Untouched: NVRM.kext, NVRMFB.kext (12-bit brightness v3), NVAccel.kext, VoodooHDA.kext,
#            libnvmtl_translate.dylib, libvulkan_nouveau.dylib, nvrm610.conf, OCBOOT.
set -euo pipefail

POLISH_DIR="${HOME}/1401-legion-polish"
STAGED_BIN="$POLISH_DIR/gpu-metal/staged/NVMTLDriver.v6"
EXPECTED_SHA="927f160940fba0cc998604530d7ee769b0309550e3c6e3730c558dbd85eb6b87"
EXPECTED_UUID="E7131288-70B3-3A1B-8DA9-4B90B1DC72C6"
EXPECTED_XLATE_UUID="B8094280-8FC1-3232-8B1B-7EA0A764D408"

BUILD_NMTRUST_PY="$POLISH_DIR/deploy/build-nmtrust-list.py"
NMTRUST_TEMPLATE="${HOME}/1401-gpu-tuning/src/nvidia-macos-driver-3.4.1/kexts/NMTrustList/Info.plist.in"

GB_DIR="/Library/GPUBundles"
EXT_DIR="/Library/Extensions"
KC_PATH="/Library/KernelCollections/AuxiliaryKernelExtensions.kc"
KB_PATH="/System/Library/KernelCollections/BootKernelExtensions.kc"
KS_PATH="/System/Library/KernelCollections/SystemKernelExtensions.kc"
KERNEL_BIN="/System/Library/Kernels/kernel"

die() { echo "ERROR: $*" >&2; exit 1; }
ok()  { echo "[OK] $*"; }
sha_of() { shasum -a 256 "$1" | awk '{print $1}'; }

validate_staged() {
  [ -f "$STAGED_BIN" ] || die "Missing staged binary: $STAGED_BIN"
  local got_sha got_uuid minos
  got_sha="$(sha_of "$STAGED_BIN")"
  [ "$got_sha" = "$EXPECTED_SHA" ] || die "Staged SHA mismatch ($got_sha != $EXPECTED_SHA)"
  got_uuid="$(dwarfdump --uuid "$STAGED_BIN" 2>/dev/null | awk '{print $2; exit}')"
  [ "$got_uuid" = "$EXPECTED_UUID" ] || die "Staged LC_UUID mismatch ($got_uuid != $EXPECTED_UUID)"
  minos="$(vtool -show-build "$STAGED_BIN" | awk '/minos/{print $2; exit}')"
  [ "$minos" = "15.0" ] || die "Unexpected minos=$minos (expected 15.0)"
  LC_ALL=C grep -aq 'NVMTL_FLAVOR=release' "$STAGED_BIN" || die "Missing NVMTL_FLAVOR=release"
  ! LC_ALL=C grep -aq 'NVMTL_FLAVOR=dev' "$STAGED_BIN" || die "Found NVMTL_FLAVOR=dev"
  ! LC_ALL=C grep -aq '/Users/' "$STAGED_BIN" || die "Found /Users/ path leak"
  ok "Staged NVMTLDriver.v6 verified (SHA ${got_sha:0:12}..., UUID $got_uuid, minos $minos, release flavor)"
}

validate_auxkc() {
  local kc="$1"
  local ins
  ins="$(kmutil inspect -a x86_64 -A "$kc" 2>/dev/null)" \
    || die "kmutil inspect failed on $kc"
  python3 - "$ins" << 'PY'
import sys
ins = sys.argv[1]
expected = {
    "com.apple.driver.AppleMobileDevice",
    "com.highpoint-tech.kext.HighPointIOP",
    "com.highpoint-tech.kext.HighPointRR",
    "com.nullmoth.NMTrustList",
    "com.nullmoth.NMXAudio",
    "com.nullmoth.NVAccel",
    "com.nullmoth.NVRM",
    "com.nullmoth.NVRMAGDC",
    "com.nullmoth.NVRMFB",
    "org.voodoo.driver.VoodooHDA",
}
found = {}
for line in ins.splitlines():
    parts = [p.strip() for p in line.split("\t") if p.strip()]
    if len(parts) >= 3 and parts[2].startswith("/"):
        found[parts[0]] = (parts[1], parts[2])
missing = sorted(expected - set(found))
bad_paths = []
for bid, (_, path) in sorted(found.items()):
    if bid == "com.apple.driver.AppleMobileDevice":
        if path != "/Library/Apple/System/Library/Extensions/AppleMobileDevice.kext":
            bad_paths.append(f"{bid} -> {path}")
    elif not path.startswith("/Library/Extensions/"):
        bad_paths.append(f"{bid} -> {path}")
    for forbidden in ("/Users/", "/tmp/", "/var/tmp/", "/private/"):
        if forbidden in path:
            bad_paths.append(f"{bid} -> {path}")
if missing or bad_paths:
    print(f"AuxKC validation failed: missing={missing} bad_paths={bad_paths}", file=sys.stderr)
    sys.exit(1)
print(f"AuxKC verified: {len(found)} kexts (10/10 expected present, 0 stray paths)")
PY
}

WORK_TMP=""
cleanup_tmp() { [ -n "$WORK_TMP" ] && rm -rf "$WORK_TMP" || true; }
trap cleanup_tmp EXIT

do_dry_run() {
  validate_staged
  WORK_TMP="$(mktemp -d /tmp/nvmtl-v6-dry.XXXXXX)"
  local tmp="$WORK_TMP"

  mkdir -p "$tmp/gpubundles"
  cp -R "$GB_DIR/NVMTLDriver.bundle" "$tmp/gpubundles/NVMTLDriver.bundle"
  chmod -R u+w "$tmp/gpubundles/NVMTLDriver.bundle"
  mkdir -p "$tmp/gpubundles/nvmtl"
  for f in "$GB_DIR/nvmtl"/*; do
    local base
    base="$(basename "$f")"
    [ "$base" = "aircache" ] || [ "$base" = "spvcache" ] && continue
    cp -R "$f" "$tmp/gpubundles/nvmtl/$base"
  done

  cp -f "$STAGED_BIN" "$tmp/gpubundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver"
  chmod 755 "$tmp/gpubundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver"
  codesign --force --sign - --deep "$tmp/gpubundles/NVMTLDriver.bundle" >/dev/null 2>&1 \
    || die "Dry-run codesign --deep failed"
  codesign --verify --deep --strict "$tmp/gpubundles/NVMTLDriver.bundle" >/dev/null 2>&1 \
    || die "Dry-run codesign --verify --deep --strict failed"
  [ "$(dwarfdump --uuid "$tmp/gpubundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver" | awk '{print $2; exit}')" = "$EXPECTED_UUID" ] \
    || die "Dry-run NVMTLDriver LC_UUID mismatch after deep sign"
  [ "$(dwarfdump --uuid "$tmp/gpubundles/NVMTLDriver.bundle/Contents/MacOS/libnvmtl_translate.dylib" | awk '{print $2; exit}')" = "$EXPECTED_XLATE_UUID" ] \
    || die "Dry-run libnvmtl_translate.dylib LC_UUID mismatch after deep sign"

  python3 "$BUILD_NMTRUST_PY" \
    --gpubundles "$tmp/gpubundles" \
    --template "$NMTRUST_TEMPLATE" \
    --output-kext "$tmp/NMTrustList.kext" \
    --expected-count 16
  python3 "$BUILD_NMTRUST_PY" \
    --verify-kext "$tmp/NMTrustList.kext" \
    --gpubundles "$tmp/gpubundles" \
    --expected-count 16 >/dev/null
  ok "Offline dry-run PASSED (NVMTLDriver.bundle deep-signed + 16/16 NMTrustList.kext verified; /Library untouched)"
}

do_apply() {
  [ "$(id -u)" -eq 0 ] || die "--apply requires root (run with sudo)"
  validate_staged

  local ts bk tmp
  ts="$(date +%Y%m%d-%H%M%S)"
  bk="$POLISH_DIR/backups/nvmtl-v6-$ts"
  WORK_TMP="$(mktemp -d /tmp/nvmtl-v6-apply.XXXXXX)"
  tmp="$WORK_TMP"

  echo "Creating backup in $bk ..."
  mkdir -p "$bk"
  ditto "$GB_DIR/NVMTLDriver.bundle" "$bk/NVMTLDriver.bundle"
  ditto "$EXT_DIR/NMTrustList.kext" "$bk/NMTrustList.kext"
  cp -p "$KC_PATH" "$bk/AuxiliaryKernelExtensions.kc"
  ok "Backed up current v5 NVMTLDriver.bundle, NMTrustList.kext, and AuxiliaryKernelExtensions.kc"

  # 1. Install NVMTLDriver.v6 & deep re-sign NVMTLDriver.bundle
  cp -f "$STAGED_BIN" "$GB_DIR/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver"
  chown root:wheel "$GB_DIR/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver"
  chmod 755 "$GB_DIR/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver"
  codesign --force --sign - --deep "$GB_DIR/NVMTLDriver.bundle" \
    || die "codesign --deep failed on $GB_DIR/NVMTLDriver.bundle"
  codesign --verify --deep --strict "$GB_DIR/NVMTLDriver.bundle" \
    || die "codesign --verify --deep --strict failed"
  [ "$(dwarfdump --uuid "$GB_DIR/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver" | awk '{print $2; exit}')" = "$EXPECTED_UUID" ] \
    || die "Installed NVMTLDriver LC_UUID mismatch"
  chown -R root:wheel "$GB_DIR/NVMTLDriver.bundle"
  chmod -R go-w,a+rX "$GB_DIR/NVMTLDriver.bundle"
  mkdir -p "$GB_DIR/nvmtl/aircache" "$GB_DIR/nvmtl/spvcache"
  chown -R _windowserver:wheel "$GB_DIR/nvmtl/aircache" "$GB_DIR/nvmtl/spvcache"
  chmod 0755 "$GB_DIR/nvmtl/aircache" "$GB_DIR/nvmtl/spvcache"
  ok "Installed & deep-signed $GB_DIR/NVMTLDriver.bundle"

  # 2. Rebuild NMTrustList.kext (16/16 post-sign CDHashes)
  python3 "$BUILD_NMTRUST_PY" \
    --gpubundles "$GB_DIR" \
    --template "$NMTRUST_TEMPLATE" \
    --output-kext "$tmp/NMTrustList.kext" \
    --expected-count 16
  rm -rf "$EXT_DIR/NMTrustList.kext"
  ditto "$tmp/NMTrustList.kext" "$EXT_DIR/NMTrustList.kext"
  chown -R root:wheel "$EXT_DIR/NMTrustList.kext"
  chmod -R 755 "$EXT_DIR/NMTrustList.kext"
  python3 "$BUILD_NMTRUST_PY" \
    --verify-kext "$EXT_DIR/NMTrustList.kext" \
    --gpubundles "$GB_DIR" \
    --expected-count 16
  ok "Rebuilt & verified $EXT_DIR/NMTrustList.kext (16/16)"

  # 3. Rebuild AuxiliaryKernelExtensions.kc strictly from /Library/Extensions
  local karg=(--allow-missing-kdk)
  [ -f "$KERNEL_BIN" ] && karg+=(--kernel "$KERNEL_BIN")
  local newkc="${KC_PATH}.new"
  rm -f "$newkc"
  echo "Rebuilding AuxiliaryKernelExtensions.kc (--repository $EXT_DIR)..."
  kmutil create -n aux -a x86_64 \
    --volume-root / \
    "${karg[@]}" \
    -B "$KB_PATH" \
    -S "$KS_PATH" \
    --repository "$EXT_DIR" \
    -A "$newkc" \
    -z > "$tmp/kmutil-aux.log" 2>&1 \
    || { tail -n 30 "$tmp/kmutil-aux.log" >&2; die "kmutil create -n aux failed"; }
  validate_auxkc "$newkc"
  chown root:wheel "$newkc"
  chmod 744 "$newkc"
  mv -f "$newkc" "$KC_PATH"
  validate_auxkc "$KC_PATH"
  ok "Atomically swapped $KC_PATH"

  echo ""
  echo "=================================================================="
  echo "NVMTLDriver v6 (P13-P20, bindless set-2 hazard RAW fix) INSTALLED CLEANLY!"
  echo "Backup:   $bk"
  echo "Rollback: sudo /bin/bash $0 --rollback \"$bk\""
  echo "Next:     Reboot so kernel loads updated NMTrustList.kext + WindowServer loads v6."
  echo "=================================================================="
}

do_rollback() {
  [ "$(id -u)" -eq 0 ] || die "--rollback requires root (run with sudo)"
  local bk="${1:?provide backup directory}"
  [ -d "$bk/NVMTLDriver.bundle" ] || die "Missing $bk/NVMTLDriver.bundle"
  [ -d "$bk/NMTrustList.kext" ] || die "Missing $bk/NMTrustList.kext"
  [ -f "$bk/AuxiliaryKernelExtensions.kc" ] || die "Missing $bk/AuxiliaryKernelExtensions.kc"

  rm -rf "$GB_DIR/NVMTLDriver.bundle"
  ditto "$bk/NVMTLDriver.bundle" "$GB_DIR/NVMTLDriver.bundle"
  chown -R root:wheel "$GB_DIR/NVMTLDriver.bundle"
  chmod -R go-w,a+rX "$GB_DIR/NVMTLDriver.bundle"
  codesign --verify --deep --strict "$GB_DIR/NVMTLDriver.bundle" || die "Restored bundle verify failed"

  rm -rf "$EXT_DIR/NMTrustList.kext"
  ditto "$bk/NMTrustList.kext" "$EXT_DIR/NMTrustList.kext"
  chown -R root:wheel "$EXT_DIR/NMTrustList.kext"
  chmod -R 755 "$EXT_DIR/NMTrustList.kext"
  python3 "$BUILD_NMTRUST_PY" --verify-kext "$EXT_DIR/NMTrustList.kext" --gpubundles "$GB_DIR" --expected-count 16

  cp -f "$bk/AuxiliaryKernelExtensions.kc" "${KC_PATH}.restore"
  chown root:wheel "${KC_PATH}.restore"
  chmod 744 "${KC_PATH}.restore"
  mv -f "${KC_PATH}.restore" "$KC_PATH"
  validate_auxkc "$KC_PATH"
  ok "Rollback from $bk COMPLETE. Reboot to restore previous version."
}

case "${1:-}" in
  --dry-run)  do_dry_run ;;
  --apply)    do_apply ;;
  --rollback) shift; do_rollback "${1:-}" ;;
  *) echo "Usage: $0 [--dry-run | --apply | --rollback <backup_dir>]"; exit 2 ;;
esac
