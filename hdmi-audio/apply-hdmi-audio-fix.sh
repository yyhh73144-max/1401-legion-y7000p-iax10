#!/bin/bash
# Staged installer for fixing RTX 5060 HDMI/DP audio (com.nullmoth.NMXAudio on 10de:22eb)
# by migrating built-in ALC287 audio from VoodooHDA_BL.kext (OCBOOT, embeds IOAudioFamily)
# to VoodooHDA.kext (LE variant in /Library/Extensions + AuxKC, dynamically links system IOAudioFamily).
#
# Safety guarantees:
#   - Defaults to --dry-run (strictly read-only). Pass --apply explicitly (with sudo) to install.
#   - NEVER touches /Library/Extensions/NVRMFB.kext (12-bit brightness v3 patch) or NVRM.kext
#     (os_map_kernel_space patch), and asserts their SHA-256 hashes before AND after AuxKC rebuild.
#   - Runs a preflight kmutil create -n aux build in /var/tmp BEFORE touching live /Library/ or AuxKC.
#   - Never reboots automatically.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
STAGED_KEXT="$HERE/staged/VoodooHDA.kext"
STAGED_SUMS="$HERE/staged/SHA256SUMS"
PATCH_PY="$HERE/patch-oc-config.py"
EXT="/Library/Extensions"
KC="/Library/KernelCollections/AuxiliaryKernelExtensions.kc"
KB="/System/Library/KernelCollections/BootKernelExtensions.kc"
KS="/System/Library/KernelCollections/SystemKernelExtensions.kc"
KERNEL_BIN="/System/Library/Kernels/kernel"
KARG=(--allow-missing-kdk)
[ -f "$KERNEL_BIN" ] && KARG+=(--kernel "$KERNEL_BIN")
OC_CFG="/Volumes/OCBOOT/EFI/OC/config.plist"

# Live custom-patched NullMoth kexts that MUST NOT be modified or lost
EXPECTED_NVRMFB_SHA="fdd5f29b67ba0316f185acd01eb9802635227396602f8e3fb9d47e1ac8939ca6"
EXPECTED_NVRM_SHA="3e8402571f74d32d4e5e041870247557340bdab99db123c1e1649e609d173980"

MODE="dry-run"
for arg in "$@"; do
  case "$arg" in
    --apply)   MODE="apply" ;;
    --dry-run) MODE="dry-run" ;;
    -h|--help)
      echo "Usage: $0 [--dry-run | --apply]"
      echo "  --dry-run  Validate staged kext, hashes, symbol resolution, and OC config diff (default, read-only)"
      echo "  --apply    Install VoodooHDA.kext (LE), rebuild AuxKC, update OCBOOT config.plist (requires sudo)"
      exit 0 ;;
    *) echo "Unknown argument: $arg" >&2; exit 2 ;;
  esac
done

die() { echo "FAIL: $*" >&2; exit 1; }
sha_of() { shasum -a 256 "$1" | awk '{print $1}'; }

echo "=== HDMI/DP Audio Fix ($MODE) ==="

# 1. Verify staged artifacts and checksums
[ -d "$STAGED_KEXT" ] || die "Missing staged kext: $STAGED_KEXT (run build-voodoohda-le.sh first)"
[ -f "$STAGED_SUMS" ] || die "Missing checksum file: $STAGED_SUMS"
(cd "$HERE/staged" && shasum -a 256 -c "$STAGED_SUMS")
plutil -lint "$STAGED_KEXT/Contents/Info.plist" >/dev/null
codesign --verify --strict "$STAGED_KEXT" || die "codesign verify failed on $STAGED_KEXT"

# Confirm ZERO embedded IOAudio* classes in staged VoodooHDA.kext
if nm -m "$STAGED_KEXT/Contents/MacOS/VoodooHDA" | grep -v '(undefined)' | grep -qE ' (__ZN|__ZNK|__ZTV|__ZTS|__ZTI|__GLOBAL__sub_I_)[0-9]*IOAudio'; then
  die "Staged VoodooHDA.kext defines IOAudio* symbols (must be LE variant!)"
fi
echo "OK: staged VoodooHDA.kext (LE) checksum, plist, signature, and IOAudio import isolation verified"

# 2. Verify live patched NVRMFB & NVRM hashes BEFORE any action
[ -f "$EXT/NVRMFB.kext/Contents/MacOS/NVRMFB" ] || die "Missing $EXT/NVRMFB.kext"
[ -f "$EXT/NVRM.kext/Contents/MacOS/NVRM" ] || die "Missing $EXT/NVRM.kext"
[ -f "$EXT/NMXAudio.kext/Contents/MacOS/NMXAudio" ] || die "Missing $EXT/NMXAudio.kext"
cur_nvrmfb="$(sha_of "$EXT/NVRMFB.kext/Contents/MacOS/NVRMFB")"
cur_nvrm="$(sha_of "$EXT/NVRM.kext/Contents/MacOS/NVRM")"
[ "$cur_nvrmfb" = "$EXPECTED_NVRMFB_SHA" ] || die "NVRMFB SHA mismatch (got $cur_nvrmfb, expected $EXPECTED_NVRMFB_SHA)"
[ "$cur_nvrm" = "$EXPECTED_NVRM_SHA" ] || die "NVRM SHA mismatch (got $cur_nvrm, expected $EXPECTED_NVRM_SHA)"
echo "OK: live NVRMFB (12-bit brightness v3) & NVRM (os_map_kernel_space) SHA-256 verified"

# 3. Verify read-only kmutil symbol resolution against live BootKC + SystemKC
T_CHK="$(mktemp -d /tmp/vhda-le-check.XXXX)"
trap 'rm -rf "$T_CHK"' EXIT
kmutil libraries -p "$STAGED_KEXT" --undef-symbols > "$T_CHK/libs.txt" 2> "$T_CHK/libs.err" \
  || die "kmutil libraries failed: $(cat "$T_CHK/libs.err")"
nm -u "$STAGED_KEXT/Contents/MacOS/VoodooHDA" | sed 's/^ *//' | sort -u > "$T_CHK/undef.txt"
grep ' in ' "$T_CHK/libs.txt" | awk '{print $1}' | sort -u > "$T_CHK/resolved.txt"
missing="$(comm -23 "$T_CHK/undef.txt" "$T_CHK/resolved.txt")"
[ -z "$missing" ] || die "Unresolved symbols in staged VoodooHDA.kext: $missing"
echo "OK: 100% of VoodooHDA.kext undefined symbols resolve against live BootKC + SystemKC"

# 4. Verify OCBOOT config.plist is accessible
[ -f "$OC_CFG" ] || die "OpenCore config not mounted at $OC_CFG (mount OCBOOT EFI partition first)"

if [ "$MODE" = "dry-run" ]; then
  echo ""
  python3 "$PATCH_PY" --dry-run --config "$OC_CFG"
  echo ""
  echo "DRY-RUN COMPLETE: No system files, AuxKC, or OCBOOT were modified."
  echo "To apply (requires root/sudo): sudo bash \"$0\" --apply"
  exit 0
fi

# === APPLY MODE ===
[ "$(id -u)" -eq 0 ] || die "--apply requires root (run with sudo)"

# Check SIP allows unsigned kexts (matches NullMoth install.sh guard)
if csrutil status 2>/dev/null | grep -qE 'status: enabled\.|Filesystem Protections: enabled'; then
  die "SIP Filesystem Protections enabled; requires csr-active-config 0x0A43"
fi

# 5. Preflight AuxKC build in /var/tmp BEFORE modifying /Library/Extensions or live AuxKC
T_PRE="$(mktemp -d /var/tmp/hdmi-audio-preflight.XXXX)"
trap 'rm -rf "$T_CHK" "$T_PRE"' EXIT
mkdir -p "$T_PRE/repo"
for x in "$EXT"/*.kext; do
  [ -d "$x" ] || continue
  n="$(basename "$x" .kext)"
  [ "$n" = "VoodooHDA" ] && continue
  cp -R "$x" "$T_PRE/repo/" || die "Failed to stage $n for preflight"
done
cp -R "$STAGED_KEXT" "$T_PRE/repo/VoodooHDA.kext"
chown -R root:wheel "$T_PRE/repo" && chmod -R go-w "$T_PRE/repo"

echo "Running preflight kmutil create -n aux..."
kmutil create -n aux --volume-root / "${KARG[@]}" -B "$KB" -S "$KS" \
  --repository "$T_PRE/repo" -A "$T_PRE/aux.kc" -z > "$T_PRE/kmutil.log" 2>&1 \
  || { tail -n 25 "$T_PRE/kmutil.log" >&2; die "Preflight AuxKC build failed (no system files changed)"; }
[ -s "$T_PRE/aux.kc" ] || die "Preflight AuxKC build produced empty output"

INS="$(kmutil inspect -a x86_64 -A "$T_PRE/aux.kc" 2>/dev/null)" || die "Cannot inspect preflight AuxKC"
for bid in org.voodoo.driver.VoodooHDA com.nullmoth.NMXAudio com.nullmoth.NVRM com.nullmoth.NVRMFB com.nullmoth.NVAccel com.nullmoth.NVRMAGDC com.nullmoth.NMTrustList; do
  printf '%s\n' "$INS" | grep -Fq "$bid" || die "Preflight AuxKC missing expected kext: $bid"
done
echo "OK: preflight AuxKC links all required kexts (VoodooHDA LE + NMXAudio + NVRM stack)"

# 6. Timestamped backup before modifying anything
TS="$(date +%Y%m%d-%H%M%S)"
BK="$HERE/backups/$TS"
mkdir -p "$BK"
cp -p "$KC" "$BK/AuxiliaryKernelExtensions.kc"
cp -p "$OC_CFG" "$BK/config.plist.before"
[ ! -d "$EXT/VoodooHDA.kext" ] || ditto "$EXT/VoodooHDA.kext" "$BK/VoodooHDA.kext.before"
echo "OK: backed up AuxKC and config.plist to $BK"

# 7. Install VoodooHDA.kext (LE) into /Library/Extensions and atomically publish new AuxKC
NEWKC="$KC.hdmi-audio-new"
restore_ext_voodoohda() {
  rm -f "$NEWKC"
  rm -rf "$EXT/VoodooHDA.kext"
  if [ -d "$BK/VoodooHDA.kext.before" ]; then
    ditto "$BK/VoodooHDA.kext.before" "$EXT/VoodooHDA.kext" || true
    chown -R root:wheel "$EXT/VoodooHDA.kext" || true
    chmod -R 755 "$EXT/VoodooHDA.kext" || true
  fi
}

rm -rf "$EXT/VoodooHDA.kext"
ditto "$STAGED_KEXT" "$EXT/VoodooHDA.kext" || { restore_ext_voodoohda; die "Failed to copy VoodooHDA.kext to $EXT (restored)"; }
chown -R root:wheel "$EXT/VoodooHDA.kext" && chmod -R 755 "$EXT/VoodooHDA.kext" \
  || { restore_ext_voodoohda; die "Failed to set permissions on $EXT/VoodooHDA.kext (restored)"; }

rm -f "$NEWKC"
kmutil create -n aux --volume-root / "${KARG[@]}" -B "$KB" -S "$KS" \
  --repository "$EXT" -A "$NEWKC" -z > "$T_PRE/kmutil-live.log" 2>&1 \
  || { tail -n 25 "$T_PRE/kmutil-live.log" >&2; restore_ext_voodoohda; die "Live AuxKC build failed ($EXT/VoodooHDA.kext rolled back; AuxKC untouched)"; }
[ -s "$NEWKC" ] || { restore_ext_voodoohda; die "Live AuxKC build produced empty output ($EXT/VoodooHDA.kext rolled back; AuxKC untouched)"; }

INS_LIVE="$(kmutil inspect -a x86_64 -A "$NEWKC" 2>/dev/null)" \
  || { restore_ext_voodoohda; die "Cannot inspect live AuxKC ($EXT/VoodooHDA.kext rolled back; AuxKC untouched)"; }
for bid in org.voodoo.driver.VoodooHDA com.nullmoth.NMXAudio com.nullmoth.NVRM com.nullmoth.NVRMFB com.nullmoth.NVAccel com.nullmoth.NVRMAGDC com.nullmoth.NMTrustList; do
  printf '%s\n' "$INS_LIVE" | grep -Fq "$bid" \
    || { restore_ext_voodoohda; die "Live AuxKC missing $bid ($EXT/VoodooHDA.kext rolled back; AuxKC untouched)"; }
done
mv -f "$NEWKC" "$KC" || { restore_ext_voodoohda; die "Cannot publish new AuxKC ($EXT/VoodooHDA.kext rolled back; AuxKC untouched)"; }
echo "OK: published new AuxiliaryKernelExtensions.kc"

# 8. Re-verify NVRMFB & NVRM untouched
[ "$(sha_of "$EXT/NVRMFB.kext/Contents/MacOS/NVRMFB")" = "$EXPECTED_NVRMFB_SHA" ] || die "POST-CHECK: NVRMFB SHA changed!"
[ "$(sha_of "$EXT/NVRM.kext/Contents/MacOS/NVRM")" = "$EXPECTED_NVRM_SHA" ] || die "POST-CHECK: NVRM SHA changed!"
echo "OK: post-install NVRMFB & NVRM SHA-256 unchanged"

# 9. Patch OpenCore config.plist (disable VoodooHDA_BL.kext + add nmxaudio=2)
python3 "$PATCH_PY" --apply --config "$OC_CFG"
cp -p "$OC_CFG" "$BK/config.plist.after"

echo ""
echo "================================================================"
echo "DONE: Staged HDMI/DP audio fix applied cleanly."
echo "Backup saved at: $BK"
echo "Next steps:"
echo "  1. Reboot manually (sudo reboot)"
echo "  2. Verify: kmutil showloaded | grep -E 'IOAudioFamily|VoodooHDA|NMXAudio'"
echo "  3. Verify: system_profiler SPAudioDataType"
echo "  4. Rollback if needed: sudo bash \"$HERE/rollback-hdmi-audio-fix.sh\" --apply --backup \"$BK\""
echo "================================================================"
