#!/bin/bash
# Single-transaction Plan 2 + Plan 3 deployment suite for Lenovo Legion Y7000P 2025 (IAX10).
# Defaults to --dry-run (strictly read-only on live system). Pass --apply as root to execute.
# Compatible with macOS stock /bin/bash 3.2; strict set -euo pipefail + automatic rollback trap.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=C.UTF-8
export COPYFILE_DISABLE=1

DEPLOY_DIR="$(cd "$(dirname "$0")" && pwd)"
POLISH_ROOT="$(cd "$DEPLOY_DIR/.." && pwd)"

PATCH_OC_PY="$DEPLOY_DIR/patch-oc-unified.py"
BUILD_NMTRUST_PY="$DEPLOY_DIR/build-nmtrust-list.py"
RECOVER_TEMPLATE="$DEPLOY_DIR/recover-plan23.sh"

# Staged artifact paths
STAGED_SLEEP_SH="$POLISH_ROOT/sleep/apply-sleep-policy.sh"
STAGED_UTBMAP="$POLISH_ROOT/usb/UTBMap.kext"
STAGED_USB_VERIFY="$POLISH_ROOT/usb/verify_usb_map.py"
STAGED_VHDA_DIR="$POLISH_ROOT/hdmi-audio/staged"
STAGED_VHDA_KEXT="$STAGED_VHDA_DIR/VoodooHDA.kext"
STAGED_METAL_DIR="$POLISH_ROOT/gpu-metal/staged"
STAGED_KERNEL_DIR="$POLISH_ROOT/gpu-kernel/staged"
STAGED_I2C_DIR="$POLISH_ROOT/voodooi2c-sleep-fix/staged"
STAGED_I2C_KEXT="$STAGED_I2C_DIR/VoodooI2C.kext"
NMTRUST_TEMPLATE="<NULLMOTH_3.4.1_SRC>/kexts/NMTrustList/Info.plist.in"

# Live system paths
OCBOOT_DIR="/Volumes/OCBOOT"
OC_CFG="$OCBOOT_DIR/EFI/OC/config.plist"
OC_KEXTS="$OCBOOT_DIR/EFI/OC/Kexts"
EXT_DIR="/Library/Extensions"
GB_DIR="/Library/GPUBundles"
NVRM_CONF="$GB_DIR/nvmtl/nvrm610.conf"
KC_PATH="/Library/KernelCollections/AuxiliaryKernelExtensions.kc"
KB_PATH="/System/Library/KernelCollections/BootKernelExtensions.kc"
KS_PATH="/System/Library/KernelCollections/SystemKernelExtensions.kc"
KERNEL_BIN="/System/Library/Kernels/kernel"
LAUNCHD_PLIST="/Library/LaunchDaemons/local.nvaccel-pageoff.plist"
LAUNCHD_SCRIPT="/Library/NullMoth/nvaccel-pageoff.sh"
SHARED_RECOVER="/Users/Shared/recover-plan23.sh"
BACKUP_PARENT="$POLISH_ROOT/backups"

# Known-good SHA-256 anchors
EXPECTED_LIVE_NVRMFB_SHA="fdd5f29b67ba0316f185acd01eb9802635227396602f8e3fb9d47e1ac8939ca6"
EXPECTED_STAGED_NVRM_SHA="7ff6e525665563d13ab1e44f526f41b3eb90e55a879d73dcd12efc6c510a31ee"
EXPECTED_STAGED_NVRMFB_SHA="956fcc9c29b5754920a1c4880c7acf900b5dfef62e0b6967d7e35fe5dc583045"
EXPECTED_STAGED_NVACCEL_SHA="b9a9e3e2adbe5aa299fc911950081899286bc0662d7c94841afb45aeae7eca4c"
EXPECTED_STAGED_VHDA_SHA="11b1d3be8e9e4def6158a54f0796e791ac6ee7840fe41e48771ee4c17cf07a00"
EXPECTED_STAGED_NVMTL_SHA="3fa60384559981a2d89a74710d49c5f5547b64ed56527b80142de6c42420a56a"
EXPECTED_STAGED_XLATE_SHA="af965b3c45be817da6ffec8583bea2faa9285318b5a9bed1291d5a3f377b039d"

# Expected AuxKC bundle IDs: 9 baseline + org.voodoo.driver.VoodooHDA = 10 total (validated in validate_auxkc_inspect)

MODE="dry-run"
ALLOW_PENDING_I2C=0
TRANSACTION_ACTIVE=0
BK_DIR=""
WORK_TMP=""

usage() {
  cat <<'EOF'
Usage: apply-plan23.sh [--dry-run | --apply] [--allow-pending-voodooi2c]

Options:
  --dry-run                  Full read-only preflight + isolated scratch test (default)
  --apply                    Execute single-transaction live deployment (requires sudo)
  --allow-pending-voodooi2c  (dry-run ONLY) Allow dry-run before voodooi2c-sleep-fix/staged/SHA256SUMS is ready
  -h, --help                 Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) MODE="dry-run"; shift ;;
    --apply)   MODE="apply"; shift ;;
    --allow-pending-voodooi2c) ALLOW_PENDING_I2C=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ "$MODE" = "apply" ] && [ "$ALLOW_PENDING_I2C" -eq 1 ]; then
  echo "ERROR: --allow-pending-voodooi2c is strictly forbidden with --apply" >&2
  exit 2
fi

die() { echo "FAIL: $*" >&2; exit 1; }
step() { echo ""; echo "=== $* ==="; }
ok() { echo "  OK  $*"; }
sha_of() { shasum -a 256 "$1" | awk '{print $1}'; }

on_exit() {
  local rc=$?
  trap - EXIT INT TERM HUP
  if [ "$TRANSACTION_ACTIVE" -eq 1 ]; then
    echo "" >&2
    echo "!!! FAILURE DETECTED DURING LIVE TRANSACTION (exit=$rc) — RUNNING AUTOMATIC ROLLBACK !!!" >&2
    if [ -x "$SHARED_RECOVER" ] && [ -n "$BK_DIR" ]; then
      if /bin/bash "$SHARED_RECOVER" --auto "$BK_DIR"; then
        echo "!!! ROLLBACK SUCCEEDED: live system restored from $BK_DIR !!!" >&2
      else
        echo "!!! CRITICAL: AUTOMATIC ROLLBACK ENCOUNTERED ERRORS — MANUAL RECOVERY: sudo $SHARED_RECOVER $BK_DIR !!!" >&2
      fi
    else
      echo "!!! CRITICAL: Recovery script missing; manual backup preserved at $BK_DIR !!!" >&2
    fi
    [ -n "$WORK_TMP" ] && rm -rf "$WORK_TMP" || true
    [ "$rc" -ne 0 ] && exit "$rc" || exit 1
  fi
  [ -n "$WORK_TMP" ] && rm -rf "$WORK_TMP" || true
  exit "$rc"
}
trap on_exit EXIT
trap 'echo "Interrupted by signal" >&2; exit 130' INT TERM HUP

# Helper: idempotently ensure NVMTL_SURF_IMPORT_CACHE=1 in an nvrm610.conf file
# while preserving NVRM_EVENT_WAIT=1, NVMTL_HAZARD=1, NVMTL_HAZARD_DISPATCH=1.
patch_nvrm_conf_file() {
  local conf_path="$1"
  python3 - "$conf_path" <<'PY'
import sys
from pathlib import Path

p = Path(sys.argv[1])
lines = p.read_text(encoding="utf-8").splitlines()
key = "NVMTL_SURF_IMPORT_CACHE"
target = f"{key}=1"

# Update in-place if key already present; deduplicate if repeated.
found = False
out = []
for line in lines:
    if line.strip().startswith(f"{key}="):
        if not found:
            out.append(target)
            found = True
        continue
    out.append(line)

if not found:
    inserted = False
    for idx, line in enumerate(out):
        if line.strip() == "# --- end my settings ---":
            out.insert(idx, target)
            inserted = True
            break
    if not inserted:
        if "# --- my settings, kept on update ---" not in [l.strip() for l in out]:
            out.append("# --- my settings, kept on update ---")
        out.append(target)

p.write_text("\n".join(out) + "\n", encoding="utf-8")

# Verify required keys are preserved with exact values and no duplicates.
final_lines = [l.strip() for l in p.read_text(encoding="utf-8").splitlines()]
for req in (
    "NVRM_EVENT_WAIT=1",
    "NVMTL_HAZARD=1",
    "NVMTL_HAZARD_DISPATCH=1",
    "NVMTL_SURF_IMPORT_CACHE=1",
):
    if req not in final_lines:
        raise SystemExit(f"ERROR: required setting missing after patch: {req}")
if sum(1 for l in final_lines if l.startswith(f"{key}=")) != 1:
    raise SystemExit(f"ERROR: duplicate {key} entries in {p}")
PY
}

# Helper: render LaunchDaemon script & plist for debug.nvaccel_pageoff_unlocked_wait=1.
write_pageoff_launchd_files() {
  local script_dst="$1" plist_dst="$2"
  cat > "$script_dst" <<'EOF'
#!/bin/bash
# Persists debug.nvaccel_pageoff_unlocked_wait=1 across reboots once NVAccel.kext registers the OID.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
OID="debug.nvaccel_pageoff_unlocked_wait"
n=0
until sysctl -n "$OID" >/dev/null 2>&1; do
  n=$((n + 1))
  [ "$n" -le 60 ] || exit 0
  sleep 2
done
sysctl -w "${OID}=1" >/dev/null
EOF
  cat > "$plist_dst" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>local.nvaccel-pageoff</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/bash</string>
		<string>${LAUNCHD_SCRIPT}</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
</dict>
</plist>
EOF
  plutil -lint "$plist_dst" >/dev/null || die "Generated LaunchDaemon plist invalid: $plist_dst"
  /bin/bash -n "$script_dst" || die "Generated pageoff script syntax error: $script_dst"
}

# Helper: render recover-plan23.sh with baked DEFAULT_BK path.
render_recover_script() {
  local dst="$1" bk_path="$2"
  python3 - "$RECOVER_TEMPLATE" "$dst" "$bk_path" <<'PY'
import sys
from pathlib import Path
tpl = Path(sys.argv[1]).read_text(encoding="utf-8")
if "__DEFAULT_BK__" not in tpl:
    raise SystemExit("ERROR: __DEFAULT_BK__ placeholder missing from recover-plan23.sh template")
Path(sys.argv[2]).write_text(tpl.replace("__DEFAULT_BK__", sys.argv[3], 1), encoding="utf-8")
PY
  chmod 755 "$dst"
  /bin/bash -n "$dst" || die "Rendered recovery script failed bash -n: $dst"
}

# Helper: check Mach-O binary has 0 ___x86_return_thunk undefined references.
assert_zero_return_thunk() {
  local bin="$1"
  local cnt
  cnt="$(nm -u "$bin" 2>/dev/null | grep -c 'x86_return_thunk' || true)"
  [ "$cnt" -eq 0 ] || die "Found $cnt x86_return_thunk refs in $bin"
}

# Helper: verify kmutil libraries resolves 100% of undefined symbols for a kext against live BootKC+SystemKC.
verify_kmutil_libraries() {
  local kext="$1" bin="$2" label="$3"
  local tmp_out="$WORK_TMP/kmlib-${label}"
  mkdir -p "$tmp_out"
  kmutil libraries -p "$kext" --undef-symbols > "$tmp_out/libs.txt" 2> "$tmp_out/libs.err" \
    || die "kmutil libraries failed for $label: $(cat "$tmp_out/libs.err")"
  nm -u "$bin" | sed 's/^ *//' | sort -u > "$tmp_out/undef.txt"
  grep ' in ' "$tmp_out/libs.txt" | awk '{print $1}' | sort -u > "$tmp_out/resolved.txt"
  local missing
  missing="$(comm -23 "$tmp_out/undef.txt" "$tmp_out/resolved.txt")"
  [ -z "$missing" ] || die "Unresolved symbols in $label: $missing"
  local n_res
  n_res="$(wc -l < "$tmp_out/undef.txt" | tr -d ' ')"
  ok "kmutil libraries ($label): ${n_res}/${n_res} symbols resolved"
}

# Helper: validate kmutil inspect output for exact bundle IDs and strict path containment.
validate_auxkc_inspect() {
  local kc_file="$1" expect_voodoohda="$2"
  local ins
  ins="$(kmutil inspect -a x86_64 -A "$kc_file" 2>/dev/null)" || die "kmutil inspect failed on $kc_file"

  python3 - "$ins" "$expect_voodoohda" <<'PY'
import sys

ins = sys.argv[1]
expect_vhda = sys.argv[2] == "1"

expected_ids = {
    "com.apple.driver.AppleMobileDevice",
    "com.highpoint-tech.kext.HighPointIOP",
    "com.highpoint-tech.kext.HighPointRR",
    "com.nullmoth.NMTrustList",
    "com.nullmoth.NMXAudio",
    "com.nullmoth.NVAccel",
    "com.nullmoth.NVRM",
    "com.nullmoth.NVRMAGDC",
    "com.nullmoth.NVRMFB",
}
if expect_vhda:
    expected_ids.add("org.voodoo.driver.VoodooHDA")

found = {}
for line in ins.splitlines():
    parts = [p.strip() for p in line.split("\t") if p.strip()]
    if len(parts) >= 3 and parts[2].startswith("/"):
        found[parts[0]] = (parts[1], parts[2])

missing = sorted(expected_ids - set(found))
if missing:
    raise SystemExit(f"ERROR: AuxKC missing expected bundle IDs: {missing}")

bad_paths = []
for bid, (ver, path) in sorted(found.items()):
    if bid == "com.apple.driver.AppleMobileDevice":
        if path != "/Library/Apple/System/Library/Extensions/AppleMobileDevice.kext":
            bad_paths.append(f"{bid} -> {path}")
    else:
        if not path.startswith("/Library/Extensions/"):
            bad_paths.append(f"{bid} -> {path}")
    for forbidden in ("/Users/", "/tmp/", "/var/tmp/", "/private/"):
        if forbidden in path:
            bad_paths.append(f"{bid} (staging leak) -> {path}")

if bad_paths:
    raise SystemExit(f"ERROR: AuxKC contains kexts outside /Library/Extensions/: {bad_paths}")

print(f"AuxKC validated: {len(found)} kexts present, 0 stray paths.")
for bid in sorted(found):
    ver, path = found[bid]
    print(f"    {bid:40s} {ver:8s} {path}")
PY
}

# ==============================================================================
# PRE-FLIGHT CHECKS (READ-ONLY)
# ==============================================================================
step "Pre-flight checks (mode=$MODE)"

[ "$(uname -s)" = "Darwin" ] || die "Must run on macOS"
[ "$(uname -m)" = "x86_64" ] || die "Expected x86_64 host"
WORK_TMP="$(mktemp -d /tmp/plan23-work.XXXX)"

for tool in plutil python3 shasum codesign kmutil pmset ditto nm otool file diskutil; do
  command -v "$tool" >/dev/null 2>&1 || die "Missing required tool: $tool"
done

for helper in "$PATCH_OC_PY" "$BUILD_NMTRUST_PY" "$RECOVER_TEMPLATE" "$STAGED_SLEEP_SH" "$STAGED_USB_VERIFY" "$NMTRUST_TEMPLATE"; do
  [ -f "$helper" ] || die "Missing required file: $helper"
done
/bin/bash -n "$STAGED_SLEEP_SH" || die "Syntax error in $STAGED_SLEEP_SH"
/bin/bash -n "$RECOVER_TEMPLATE" || die "Syntax error in $RECOVER_TEMPLATE"
python3 -m py_compile "$PATCH_OC_PY" "$BUILD_NMTRUST_PY" || die "Python syntax check failed"
ok "Deployment helpers & scripts syntax verified"

# 1. Verify staged artifact SHA256SUMS across all tracks
step "Pre-flight 1/5: Staged artifact SHA-256 & binary integrity"

# gpu-kernel
[ -f "$STAGED_KERNEL_DIR/SHA256SUMS" ] || die "Missing $STAGED_KERNEL_DIR/SHA256SUMS"
shasum -a 256 -c "$STAGED_KERNEL_DIR/SHA256SUMS" >/dev/null || die "gpu-kernel SHA256SUMS failed"
NVRM_STAGED_KEXT="$STAGED_KERNEL_DIR/nvrm-build/NVRM.kext"
NVRMFB_STAGED_KEXT="$STAGED_KERNEL_DIR/nvrmfb-build/NVRMFB.kext"
NVACCEL_STAGED_KEXT="$STAGED_KERNEL_DIR/nvaccel-build/NVAccel.kext"
[ "$(sha_of "$NVRM_STAGED_KEXT/Contents/MacOS/NVRM")" = "$EXPECTED_STAGED_NVRM_SHA" ] || die "Staged NVRM SHA mismatch"
[ "$(sha_of "$NVRMFB_STAGED_KEXT/Contents/MacOS/NVRMFB")" = "$EXPECTED_STAGED_NVRMFB_SHA" ] || die "Staged NVRMFB SHA mismatch"
[ "$(sha_of "$NVACCEL_STAGED_KEXT/Contents/MacOS/NVAccel")" = "$EXPECTED_STAGED_NVACCEL_SHA" ] || die "Staged NVAccel SHA mismatch"
assert_zero_return_thunk "$NVRM_STAGED_KEXT/Contents/MacOS/NVRM"
assert_zero_return_thunk "$NVRMFB_STAGED_KEXT/Contents/MacOS/NVRMFB"
assert_zero_return_thunk "$NVACCEL_STAGED_KEXT/Contents/MacOS/NVAccel"
# Prove native 12-bit CSOT 0e77:1659 brightness v3 is compiled in (NEVER run patch_nvrmfb.py on it!)
LC_ALL=C grep -aq 'CSOT 0e77:1659 eDP panel detected -> 12-bit AUX brightness curve (61..4095)' \
  "$NVRMFB_STAGED_KEXT/Contents/MacOS/NVRMFB" || die "Staged NVRMFB missing native 12-bit CSOT brightness marker"
ok "gpu-kernel staged kexts verified (NVRM/NVRMFB[native 12-bit]/NVAccel, 0 return thunks)"

# gpu-metal
[ -f "$STAGED_METAL_DIR/SHA256SUMS" ] || die "Missing $STAGED_METAL_DIR/SHA256SUMS"
(cd "$STAGED_METAL_DIR" && shasum -a 256 -c SHA256SUMS >/dev/null) || die "gpu-metal SHA256SUMS failed"
[ "$(sha_of "$STAGED_METAL_DIR/NVMTLDriver")" = "$EXPECTED_STAGED_NVMTL_SHA" ] || die "Staged NVMTLDriver SHA mismatch"
[ "$(sha_of "$STAGED_METAL_DIR/libnvmtl_translate.dylib")" = "$EXPECTED_STAGED_XLATE_SHA" ] || die "Staged libnvmtl_translate.dylib SHA mismatch"
LC_ALL=C grep -aq 'NVMTL_FLAVOR=release' "$STAGED_METAL_DIR/NVMTLDriver" || die "Staged NVMTLDriver lacks NVMTL_FLAVOR=release"
! LC_ALL=C grep -aq 'NVMTL_FLAVOR=dev' "$STAGED_METAL_DIR/NVMTLDriver" || die "Staged NVMTLDriver has dev flavor marker"
codesign --verify --strict "$STAGED_METAL_DIR/NVMTLDriver" >/dev/null 2>&1 || die "Staged NVMTLDriver codesign invalid"
codesign --verify --strict "$STAGED_METAL_DIR/libnvmtl_translate.dylib" >/dev/null 2>&1 || die "Staged libnvmtl_translate.dylib codesign invalid"
ok "gpu-metal staged binaries verified (NVMTLDriver release + libnvmtl_translate.dylib, ad-hoc signed)"

# hdmi-audio (VoodooHDA LE)
[ -f "$STAGED_VHDA_DIR/SHA256SUMS" ] || die "Missing $STAGED_VHDA_DIR/SHA256SUMS"
(cd "$STAGED_VHDA_DIR" && shasum -a 256 -c SHA256SUMS >/dev/null) || die "hdmi-audio SHA256SUMS failed"
[ "$(sha_of "$STAGED_VHDA_KEXT/Contents/MacOS/VoodooHDA")" = "$EXPECTED_STAGED_VHDA_SHA" ] || die "Staged VoodooHDA SHA mismatch"
assert_zero_return_thunk "$STAGED_VHDA_KEXT/Contents/MacOS/VoodooHDA"
plutil -lint "$STAGED_VHDA_KEXT/Contents/Info.plist" >/dev/null || die "Staged VoodooHDA Info.plist invalid"
codesign --verify --strict "$STAGED_VHDA_KEXT" >/dev/null 2>&1 || die "Staged VoodooHDA.kext codesign invalid"
if nm -m "$STAGED_VHDA_KEXT/Contents/MacOS/VoodooHDA" | grep -v '(undefined)' | grep -qE ' (__ZN|__ZNK|__ZTV|__ZTS|__ZTI|__GLOBAL__sub_I_)[0-9]*IOAudio'; then
  die "Staged VoodooHDA.kext unexpectedly defines IOAudio* symbols (must be LE variant)"
fi
ok "hdmi-audio staged VoodooHDA.kext (LE) verified (0 IOAudio defs, 0 return thunks, signed)"

# usb (UTBMap.kext)
[ -f "$STAGED_UTBMAP/Contents/Info.plist" ] || die "Missing $STAGED_UTBMAP/Contents/Info.plist"
plutil -lint "$STAGED_UTBMAP/Contents/Info.plist" >/dev/null || die "Staged UTBMap.kext Info.plist invalid"
python3 "$STAGED_USB_VERIFY" >/dev/null || die "verify_usb_map.py failed"
ok "usb staged UTBMap.kext verified (plutil + verify_usb_map.py passed)"

# voodooi2c-sleep-fix (VoodooI2C.kext + PlugIns)
I2C_READY=0
if [ -f "$STAGED_I2C_DIR/SHA256SUMS" ] && [ -d "$STAGED_I2C_KEXT" ]; then
  (cd "$STAGED_I2C_DIR" && shasum -a 256 -c SHA256SUMS >/dev/null) || die "voodooi2c-sleep-fix SHA256SUMS failed"
  [ -f "$STAGED_I2C_KEXT/Contents/MacOS/VoodooI2C" ] || die "Missing staged VoodooI2C binary"
  plutil -lint "$STAGED_I2C_KEXT/Contents/Info.plist" >/dev/null || die "Staged VoodooI2C Info.plist invalid"
  assert_zero_return_thunk "$STAGED_I2C_KEXT/Contents/MacOS/VoodooI2C"
  for pin in VoodooGPIO VoodooI2CServices VoodooInput; do
    pdir="$STAGED_I2C_KEXT/Contents/PlugIns/${pin}.kext"
    [ -f "$pdir/Contents/Info.plist" ] && [ -f "$pdir/Contents/MacOS/$pin" ] \
      || die "Staged VoodooI2C.kext missing intact PlugIn: ${pin}.kext"
    plutil -lint "$pdir/Contents/Info.plist" >/dev/null || die "Invalid PlugIn plist: ${pin}.kext"
  done
  I2C_READY=1
  ok "voodooi2c-sleep-fix staged VoodooI2C.kext + 3 PlugIns verified (SHA256SUMS + 0 return thunks)"
elif [ "$MODE" = "dry-run" ] && [ "$ALLOW_PENDING_I2C" -eq 1 ]; then
  echo "  WARN  voodooi2c-sleep-fix/staged/SHA256SUMS not yet present (--allow-pending-voodooi2c active in dry-run)"
else
  die "Missing $STAGED_I2C_DIR/SHA256SUMS or $STAGED_I2C_KEXT (required before live --apply; wait for sleep-hardener)"
fi

# 2. Verify live OCBOOT mount & config.plist validity
step "Pre-flight 2/5: Live OCBOOT & system baseline checks"
[ -d "$OCBOOT_DIR/EFI/OC" ] || die "OCBOOT is not mounted at $OCBOOT_DIR"
[ -f "$OC_CFG" ] || die "Missing $OC_CFG"
plutil -lint "$OC_CFG" >/dev/null || die "Live $OC_CFG failed plutil -lint"
for k in VoodooI2C.kext VoodooHDA_BL.kext UTBDefault.kext USBToolBox.kext BtRpaFix.kext; do
  [ -d "$OC_KEXTS/$k" ] || die "Missing live OCBOOT kext: $OC_KEXTS/$k"
done
LIVE_OC_CFG_SHA="$(sha_of "$OC_CFG")"
ok "OCBOOT mounted & config.plist valid (SHA ${LIVE_OC_CFG_SHA:0:12}...)"

# 3. Verify live NVRMFB SHA (known-good 12-bit brightness v3 build)
[ -f "$EXT_DIR/NVRMFB.kext/Contents/MacOS/NVRMFB" ] || die "Missing live $EXT_DIR/NVRMFB.kext"
LIVE_NVRMFB_SHA="$(sha_of "$EXT_DIR/NVRMFB.kext/Contents/MacOS/NVRMFB")"
[ "$LIVE_NVRMFB_SHA" = "$EXPECTED_LIVE_NVRMFB_SHA" ] \
  || die "Live NVRMFB SHA mismatch (got $LIVE_NVRMFB_SHA, expected $EXPECTED_LIVE_NVRMFB_SHA)"
ok "Live NVRMFB matches known-good 12-bit brightness v3 build (${LIVE_NVRMFB_SHA:0:12}...)"

# 4. Verify live AuxKC baseline & nvrm610.conf
[ -f "$KC_PATH" ] || die "Missing live $KC_PATH"
[ -f "$NVRM_CONF" ] || die "Missing live $NVRM_CONF"
LIVE_KC_SHA="$(sha_of "$KC_PATH")"
LIVE_CONF_SHA="$(sha_of "$NVRM_CONF")"
validate_auxkc_inspect "$KC_PATH" 0
ok "Live AuxKC baseline verified (9 kexts, SHA ${LIVE_KC_SHA:0:12}...)"

# 5. Verify kmutil libraries resolution for all staged Mach-O kexts
step "Pre-flight 3/5: Kext symbol resolution against live BootKC + SystemKC"
verify_kmutil_libraries "$NVRM_STAGED_KEXT" "$NVRM_STAGED_KEXT/Contents/MacOS/NVRM" "NVRM"
verify_kmutil_libraries "$NVRMFB_STAGED_KEXT" "$NVRMFB_STAGED_KEXT/Contents/MacOS/NVRMFB" "NVRMFB"
verify_kmutil_libraries "$NVACCEL_STAGED_KEXT" "$NVACCEL_STAGED_KEXT/Contents/MacOS/NVAccel" "NVAccel"
verify_kmutil_libraries "$STAGED_VHDA_KEXT" "$STAGED_VHDA_KEXT/Contents/MacOS/VoodooHDA" "VoodooHDA"

# ==============================================================================
# DRY-RUN SIMULATION (100% ISOLATED IN /tmp; ZERO LIVE WRITES)
# ==============================================================================
if [ "$MODE" = "dry-run" ]; then
  step "Pre-flight 4/5: Isolated dry-run of config.plist, sleep, nvrm610.conf, LaunchDaemon, NMTrustList"

  # Test patch-oc-unified.py on a temp copy of live config.plist + round-trip verification
  cp "$OC_CFG" "$WORK_TMP/config.plist"
  python3 "$PATCH_OC_PY" --input "$WORK_TMP/config.plist" --output "$WORK_TMP/config.plist.patched"
  plutil -lint "$WORK_TMP/config.plist.patched" >/dev/null
  # Second pass must be a no-op (idempotent)
  python3 "$PATCH_OC_PY" --input "$WORK_TMP/config.plist.patched" --dry-run | grep -Fq "Already in target Plan 2 + Plan 3 state" \
    || die "patch-oc-unified.py failed idempotency check"
  ok "patch-oc-unified.py round-trip & idempotency PASSED on live config.plist copy"

  # Test sleep policy dry-run
  /bin/bash "$STAGED_SLEEP_SH" --mode no-idle-sleep --dry-run >/dev/null
  ok "apply-sleep-policy.sh --mode no-idle-sleep --dry-run PASSED"

  # Test nvrm610.conf idempotent patching on a temp copy
  cp "$NVRM_CONF" "$WORK_TMP/nvrm610.conf"
  patch_nvrm_conf_file "$WORK_TMP/nvrm610.conf"
  conf_after_1="$(sha_of "$WORK_TMP/nvrm610.conf")"
  patch_nvrm_conf_file "$WORK_TMP/nvrm610.conf"
  conf_after_2="$(sha_of "$WORK_TMP/nvrm610.conf")"
  [ "$conf_after_1" = "$conf_after_2" ] || die "nvrm610.conf patch not idempotent"
  ok "nvrm610.conf patch verified (diff below):"
  diff -u "$NVRM_CONF" "$WORK_TMP/nvrm610.conf" || true

  # Test LaunchDaemon generation & plutil -lint
  write_pageoff_launchd_files "$WORK_TMP/nvaccel-pageoff.sh" "$WORK_TMP/local.nvaccel-pageoff.plist"
  ok "local.nvaccel-pageoff.plist & helper script validated"

  # Test offline NVMTLDriver.bundle --deep signing + 16-hash NMTrustList dry-build
  mkdir -p "$WORK_TMP/gpubundles/nvmtl"
  cp -R "$GB_DIR/NVMTLDriver.bundle" "$WORK_TMP/gpubundles/NVMTLDriver.bundle"
  for f in "$GB_DIR/nvmtl"/*; do
    bn="$(basename "$f")"
    case "$bn" in aircache|spvcache) continue ;; esac
    cp -PR "$f" "$WORK_TMP/gpubundles/nvmtl/$bn"
  done
  chmod -R u+w "$WORK_TMP/gpubundles"
  cp -f "$STAGED_METAL_DIR/libnvmtl_translate.dylib" \
    "$WORK_TMP/gpubundles/NVMTLDriver.bundle/Contents/MacOS/libnvmtl_translate.dylib"
  cp -f "$STAGED_METAL_DIR/NVMTLDriver" \
    "$WORK_TMP/gpubundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver"
  chmod 755 \
    "$WORK_TMP/gpubundles/NVMTLDriver.bundle/Contents/MacOS/libnvmtl_translate.dylib" \
    "$WORK_TMP/gpubundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver"
  codesign --force --sign - --deep "$WORK_TMP/gpubundles/NVMTLDriver.bundle" >/dev/null 2>&1 \
    || die "Dry-run codesign --deep failed on NVMTLDriver.bundle"
  codesign --verify --deep --strict "$WORK_TMP/gpubundles/NVMTLDriver.bundle" >/dev/null 2>&1 \
    || die "Dry-run codesign --verify --deep --strict failed on NVMTLDriver.bundle"
  [ "$(dwarfdump --uuid "$WORK_TMP/gpubundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver" 2>/dev/null | awk '{print $2; exit}')" = "4BA00611-2375-36D9-896E-AFBFDD418584" ] \
    || die "Dry-run NVMTLDriver LC_UUID mismatch after deep signing"
  [ "$(dwarfdump --uuid "$WORK_TMP/gpubundles/NVMTLDriver.bundle/Contents/MacOS/libnvmtl_translate.dylib" 2>/dev/null | awk '{print $2; exit}')" = "B8094280-8FC1-3232-8B1B-7EA0A764D408" ] \
    || die "Dry-run libnvmtl_translate.dylib LC_UUID mismatch after deep signing"
  python3 "$BUILD_NMTRUST_PY" \
    --gpubundles "$WORK_TMP/gpubundles" \
    --template "$NMTRUST_TEMPLATE" \
    --output-kext "$WORK_TMP/NMTrustList.kext" \
    --expected-count 16
  ok "Offline NVMTLDriver.bundle deep re-sign + 16-hash NMTrustList dry-build PASSED"

  # Test rendered recovery script syntax & dry-run
  render_recover_script "$WORK_TMP/recover-plan23.sh" "$BACKUP_PARENT/pre-plan23-DRYRUN"
  /bin/bash "$WORK_TMP/recover-plan23.sh" --dry-run >/dev/null
  ok "Rendered recover-plan23.sh bash -n & --dry-run PASSED"

  # Assert ZERO live mutation occurred
  step "Pre-flight 5/5: Live system immutability proof"
  [ "$(sha_of "$OC_CFG")" = "$LIVE_OC_CFG_SHA" ] || die "Live OCBOOT config.plist changed during dry-run!"
  [ "$(sha_of "$EXT_DIR/NVRMFB.kext/Contents/MacOS/NVRMFB")" = "$LIVE_NVRMFB_SHA" ] || die "Live NVRMFB changed during dry-run!"
  [ "$(sha_of "$NVRM_CONF")" = "$LIVE_CONF_SHA" ] || die "Live nvrm610.conf changed during dry-run!"
  [ "$(sha_of "$KC_PATH")" = "$LIVE_KC_SHA" ] || die "Live AuxKC changed during dry-run!"
  ok "All live system SHA-256 hashes confirmed 100% UNCHANGED"

  echo ""
  echo "================================================================"
  echo "DRY-RUN PASSED (VoodooI2C ready=${I2C_READY}). Zero live changes made."
  echo "To execute live deployment: sudo /bin/bash \"$DEPLOY_DIR/apply-plan23.sh\" --apply"
  echo "================================================================"
  exit 0
fi

# ==============================================================================
# LIVE APPLY MODE (SINGLE TRANSACTION WITH AUTOMATIC ROLLBACK)
# ==============================================================================
[ "$(id -u)" -eq 0 ] || die "--apply requires root (run with sudo)"

# SIP Filesystem Protections guard (matches NullMoth install.sh)
SIPS="$(csrutil status 2>/dev/null || true)"
if printf '%s\n' "$SIPS" | grep -qE 'status: enabled\.|Filesystem Protections: enabled'; then
  die "SIP Filesystem Protections enabled; requires csr-active-config 0x0A43 before live apply"
fi

# ------------------------------------------------------------------------------
# STEP 1: FULL BACKUP + OFFLINE RECOVERY SCRIPT
# ------------------------------------------------------------------------------
step "Step 1/5: Full pre-Plan23 backup + installing /Users/Shared/recover-plan23.sh"

TS="$(date '+%Y%m%d-%H%M%S')"
BK_DIR="$BACKUP_PARENT/pre-plan23-$TS"
mkdir -p "$BK_DIR/ocboot" "$BK_DIR/extensions" "$BK_DIR/gpubundles" "$BK_DIR/auxkc" "$BK_DIR/pmset" "$BK_DIR/launchdaemons"

# Backup OCBOOT touched files
cp -p "$OC_CFG" "$BK_DIR/ocboot/config.plist"
for k in VoodooI2C.kext VoodooHDA_BL.kext UTBDefault.kext; do
  [ -d "$OC_KEXTS/$k" ] && cp -Rp "$OC_KEXTS/$k" "$BK_DIR/ocboot/$k"
done
if [ -d "$OC_KEXTS/UTBMap.kext" ]; then
  echo "1" > "$BK_DIR/ocboot/utbmap_existed"
  cp -Rp "$OC_KEXTS/UTBMap.kext" "$BK_DIR/ocboot/UTBMap.kext"
else
  echo "0" > "$BK_DIR/ocboot/utbmap_existed"
fi

# Backup entire /Library/Extensions/ and /Library/GPUBundles/
ditto "$EXT_DIR" "$BK_DIR/extensions"
ditto "$GB_DIR" "$BK_DIR/gpubundles"

# Backup AuxKC*
for kc in "$KC_PATH"*; do
  [ -f "$kc" ] || continue
  cp -p "$kc" "$BK_DIR/auxkc/"
done
kmutil inspect -a x86_64 -A "$KC_PATH" > "$BK_DIR/auxkc/kmutil-inspect.txt" 2>&1 || true

# Backup pmset & PowerManagement plists + current pageoff sysctl
pmset -g custom > "$BK_DIR/pmset/pmset-custom.txt"
pmset -g sched  > "$BK_DIR/pmset/pmset-sched.txt" 2>&1 || true
pmset -g live   > "$BK_DIR/pmset/pmset-live.txt"  2>&1 || true
sysctl -n debug.nvaccel_pageoff_unlocked_wait > "$BK_DIR/pmset/nvaccel_pageoff_unlocked_wait.txt" 2>/dev/null || echo "0" > "$BK_DIR/pmset/nvaccel_pageoff_unlocked_wait.txt"
for pl in /Library/Preferences/com.apple.PowerManagement.plist /Library/Preferences/com.apple.PowerManagement.*.plist; do
  [ -f "$pl" ] && cp -p "$pl" "$BK_DIR/pmset/"
done

# Backup LaunchDaemon if pre-existing
[ -f "$LAUNCHD_PLIST" ] && cp -p "$LAUNCHD_PLIST" "$BK_DIR/launchdaemons/" || true
[ -f "$LAUNCHD_SCRIPT" ] && cp -p "$LAUNCHD_SCRIPT" "$BK_DIR/launchdaemons/" || true

# Generate & immediately verify backup SHA256SUMS
(
  cd "$BK_DIR"
  {
    shasum -a 256 "ocboot/config.plist"
    shasum -a 256 "ocboot/VoodooI2C.kext/Contents/MacOS/VoodooI2C"
    shasum -a 256 "auxkc/AuxiliaryKernelExtensions.kc"
    shasum -a 256 "extensions/NVRM.kext/Contents/MacOS/NVRM"
    shasum -a 256 "extensions/NVRMFB.kext/Contents/MacOS/NVRMFB"
    shasum -a 256 "extensions/NVAccel.kext/Contents/MacOS/NVAccel"
    shasum -a 256 "extensions/NMTrustList.kext/Contents/Info.plist"
    shasum -a 256 "gpubundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver"
    shasum -a 256 "gpubundles/NVMTLDriver.bundle/Contents/MacOS/libnvmtl_translate.dylib"
    shasum -a 256 "gpubundles/nvmtl/nvrm610.conf"
    shasum -a 256 "pmset/pmset-custom.txt"
  } > SHA256SUMS
  shasum -a 256 -c SHA256SUMS >/dev/null
)
ln -sfn "$BK_DIR" "$BACKUP_PARENT/latest-pre-plan23"
ok "Full backup verified at $BK_DIR"

# Install offline recovery script (leaving /Users/Shared/recover-gpu.sh untouched!)
render_recover_script "$SHARED_RECOVER.tmp" "$BK_DIR"
chown root:wheel "$SHARED_RECOVER.tmp"
chmod 755 "$SHARED_RECOVER.tmp"
mv -f "$SHARED_RECOVER.tmp" "$SHARED_RECOVER"
ok "Installed offline recovery script at $SHARED_RECOVER (recover-gpu.sh untouched)"

# Activate transaction rollback guard for Steps 2-5
TRANSACTION_ACTIVE=1

# ------------------------------------------------------------------------------
# STEP 2: IMMEDIATE TUNABLES (pmset, nvrm610.conf, pageoff sysctl + LaunchDaemon)
# ------------------------------------------------------------------------------
step "Step 2/5: Immediate tunables (sleep policy, nvrm610.conf, pageoff unlocked wait)"

/bin/bash "$STAGED_SLEEP_SH" --mode no-idle-sleep
ok "Applied sleep policy (--mode no-idle-sleep)"

patch_nvrm_conf_file "$NVRM_CONF"
chown root:wheel "$NVRM_CONF"
chmod 644 "$NVRM_CONF"
ok "Updated $NVRM_CONF with NVMTL_SURF_IMPORT_CACHE=1 (existing settings preserved)"

sysctl -w debug.nvaccel_pageoff_unlocked_wait=1 >/dev/null
[ "$(sysctl -n debug.nvaccel_pageoff_unlocked_wait)" = "1" ] || die "Failed to set debug.nvaccel_pageoff_unlocked_wait=1"
mkdir -p /Library/NullMoth /Library/LaunchDaemons
write_pageoff_launchd_files "$LAUNCHD_SCRIPT.tmp" "$LAUNCHD_PLIST.tmp"
chown root:wheel "$LAUNCHD_SCRIPT.tmp" && chmod 755 "$LAUNCHD_SCRIPT.tmp" && mv -f "$LAUNCHD_SCRIPT.tmp" "$LAUNCHD_SCRIPT"
chown root:wheel "$LAUNCHD_PLIST.tmp" && chmod 644 "$LAUNCHD_PLIST.tmp" && mv -f "$LAUNCHD_PLIST.tmp" "$LAUNCHD_PLIST"
launchctl bootout system/local.nvaccel-pageoff 2>/dev/null || true
launchctl bootstrap system "$LAUNCHD_PLIST" 2>/dev/null || true
ok "Enabled debug.nvaccel_pageoff_unlocked_wait=1 live & persisted via $LAUNCHD_PLIST"

# ------------------------------------------------------------------------------
# STEP 3: COORDINATED OCBOOT UPDATE
# ------------------------------------------------------------------------------
step "Step 3/5: Coordinated OCBOOT update (UTBMap, VoodooI2C, unified config.plist)"

# Install UTBMap.kext onto FAT32 OCBOOT without AppleDouble junk
rm -rf "$OC_KEXTS/.UTBMap.kext.new"
cp -R "$STAGED_UTBMAP" "$OC_KEXTS/.UTBMap.kext.new"
plutil -lint "$OC_KEXTS/.UTBMap.kext.new/Contents/Info.plist" >/dev/null
rm -rf "$OC_KEXTS/UTBMap.kext"
mv "$OC_KEXTS/.UTBMap.kext.new" "$OC_KEXTS/UTBMap.kext"
[ "$(sha_of "$OC_KEXTS/UTBMap.kext/Contents/Info.plist")" = "$(sha_of "$STAGED_UTBMAP/Contents/Info.plist")" ] \
  || die "UTBMap.kext Info.plist copy verification failed"
ok "Installed $OC_KEXTS/UTBMap.kext"

# Replace VoodooI2C.kext with verified wake-deadlock fix build (preserving all 3 PlugIns)
rm -rf "$OC_KEXTS/.VoodooI2C.kext.new"
cp -R "$STAGED_I2C_KEXT" "$OC_KEXTS/.VoodooI2C.kext.new"
[ "$(sha_of "$OC_KEXTS/.VoodooI2C.kext.new/Contents/MacOS/VoodooI2C")" = "$(sha_of "$STAGED_I2C_KEXT/Contents/MacOS/VoodooI2C")" ] \
  || die "VoodooI2C binary verification failed after copy"
for pin in VoodooGPIO VoodooI2CServices VoodooInput; do
  [ -f "$OC_KEXTS/.VoodooI2C.kext.new/Contents/PlugIns/${pin}.kext/Contents/MacOS/$pin" ] \
    || die "VoodooI2C PlugIn missing after copy: ${pin}.kext"
done
rm -rf "$OC_KEXTS/VoodooI2C.kext"
mv "$OC_KEXTS/.VoodooI2C.kext.new" "$OC_KEXTS/VoodooI2C.kext"
ok "Replaced $OC_KEXTS/VoodooI2C.kext (all 3 PlugIns intact)"

# Apply unified config.plist patch
python3 "$PATCH_OC_PY" --input "$OC_CFG" --in-place --allow-ocboot --diff-out "$BK_DIR/ocboot/config.plist.applied.diff"
plutil -lint "$OC_CFG" >/dev/null
ok "Updated & linted $OC_CFG"

# ------------------------------------------------------------------------------
# STEP 4: /Library/GPUBundles/ + RE-SIGN + NMTrustList.kext (16 HASHES)
# ------------------------------------------------------------------------------
step "Step 4/5: Installing NVMTLDriver + libnvmtl_translate.dylib, re-signing bundle, rebuilding NMTrustList.kext"

cp -f "$STAGED_METAL_DIR/libnvmtl_translate.dylib" "$GB_DIR/NVMTLDriver.bundle/Contents/MacOS/libnvmtl_translate.dylib"
cp -f "$STAGED_METAL_DIR/NVMTLDriver" "$GB_DIR/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver"
chown root:wheel \
  "$GB_DIR/NVMTLDriver.bundle/Contents/MacOS/libnvmtl_translate.dylib" \
  "$GB_DIR/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver"
chmod 755 \
  "$GB_DIR/NVMTLDriver.bundle/Contents/MacOS/libnvmtl_translate.dylib" \
  "$GB_DIR/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver"

# Re-sign NVMTLDriver.bundle FIRST so all sealed resources & Mach-O CDHashes are finalized
codesign --force --sign - --deep "$GB_DIR/NVMTLDriver.bundle" \
  || die "codesign --deep failed on $GB_DIR/NVMTLDriver.bundle"
codesign --verify --deep --strict "$GB_DIR/NVMTLDriver.bundle" \
  || die "codesign --verify --deep --strict failed on $GB_DIR/NVMTLDriver.bundle"
[ "$(dwarfdump --uuid "$GB_DIR/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver" 2>/dev/null | awk '{print $2; exit}')" = "4BA00611-2375-36D9-896E-AFBFDD418584" ] \
  || die "Installed NVMTLDriver LC_UUID mismatch after signing"
[ "$(dwarfdump --uuid "$GB_DIR/NVMTLDriver.bundle/Contents/MacOS/libnvmtl_translate.dylib" 2>/dev/null | awk '{print $2; exit}')" = "B8094280-8FC1-3232-8B1B-7EA0A764D408" ] \
  || die "Installed libnvmtl_translate.dylib LC_UUID mismatch after signing"

# Enforce exact NullMoth ownership & permissions (keeping _windowserver ownership on shader caches)
chown -R root:wheel "$GB_DIR/NVMTLDriver.bundle" "$GB_DIR/nvmtl" "$GB_DIR/nvmtl-allow.txt"
chmod -R go-w,a+rX "$GB_DIR/NVMTLDriver.bundle" "$GB_DIR/nvmtl"
chmod 644 "$GB_DIR/nvmtl-allow.txt"
mkdir -p "$GB_DIR/nvmtl/aircache" "$GB_DIR/nvmtl/spvcache"
chown -R _windowserver:wheel "$GB_DIR/nvmtl/aircache" "$GB_DIR/nvmtl/spvcache"
chmod 0755 "$GB_DIR/nvmtl/aircache" "$GB_DIR/nvmtl/spvcache"
sudo -u _windowserver /bin/test -r "$GB_DIR/nvmtl-allow.txt" \
  || die "_windowserver cannot read $GB_DIR/nvmtl-allow.txt"
ok "Installed & deep-signed NVMTLDriver.bundle with verified permissions"

# Build NMTrustList.kext hashing the FINAL post-sign binaries on disk & verify 16/16 parity
python3 "$BUILD_NMTRUST_PY" \
  --gpubundles "$GB_DIR" \
  --template "$NMTRUST_TEMPLATE" \
  --output-kext "$WORK_TMP/NMTrustList.kext" \
  --expected-count 16
rm -rf "$EXT_DIR/NMTrustList.kext"
ditto "$WORK_TMP/NMTrustList.kext" "$EXT_DIR/NMTrustList.kext"
chown -R root:wheel "$EXT_DIR/NMTrustList.kext"
chmod -R 755 "$EXT_DIR/NMTrustList.kext"
python3 "$BUILD_NMTRUST_PY" \
  --verify-kext "$EXT_DIR/NMTrustList.kext" \
  --gpubundles "$GB_DIR" \
  --expected-count 16
ok "Built & verified $EXT_DIR/NMTrustList.kext (16/16 post-sign CDHashes matched)"

# ------------------------------------------------------------------------------
# STEP 5: /Library/Extensions/ + SINGLE AuxiliaryKernelExtensions.kc REBUILD
# ------------------------------------------------------------------------------
step "Step 5/5: Installing kexts into /Library/Extensions/ + rebuilding AuxiliaryKernelExtensions.kc"

install_le_kext() {
  local src="$1" name="$2" expected_sha="$3" stamp_ver="$4"
  local dst="$EXT_DIR/${name}.kext"
  rm -rf "$dst"
  ditto "$src" "$dst"
  if [ -n "$stamp_ver" ]; then
    # Keep 3.4.1 Info.plist version parity with live NullMoth release kexts (never modifying staged sources)
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $stamp_ver" "$dst/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $stamp_ver" "$dst/Contents/Info.plist"
  fi
  plutil -lint "$dst/Contents/Info.plist" >/dev/null || die "Invalid Info.plist after install: $dst"
  chown -R root:wheel "$dst"
  chmod -R 755 "$dst"
  local got_sha
  got_sha="$(sha_of "$dst/Contents/MacOS/$name")"
  [ "$got_sha" = "$expected_sha" ] || die "Installed $name binary SHA mismatch ($got_sha != $expected_sha)"
  ok "Installed $dst (SHA ${got_sha:0:12}...)"
}

install_le_kext "$STAGED_VHDA_KEXT"    "VoodooHDA" "$EXPECTED_STAGED_VHDA_SHA"    ""
codesign --verify --strict "$EXT_DIR/VoodooHDA.kext" || die "Installed VoodooHDA.kext codesign verify failed"
install_le_kext "$NVRM_STAGED_KEXT"    "NVRM"      "$EXPECTED_STAGED_NVRM_SHA"    ""
# NEVER run patch_nvrmfb.py on staged NVRMFB.kext — native 12-bit brightness v3 is already compiled in!
install_le_kext "$NVRMFB_STAGED_KEXT"  "NVRMFB"    "$EXPECTED_STAGED_NVRMFB_SHA"  "3.4.1"
install_le_kext "$NVACCEL_STAGED_KEXT" "NVAccel"   "$EXPECTED_STAGED_NVACCEL_SHA" "3.4.1"

# Refresh KextPolicy cdhash for already-approved signed kexts (non-fatal, mirrors NullMoth install.sh)
KPDB="/var/db/SystemPolicyConfiguration/KextPolicy"
if [ -f "$KPDB" ] && [ -x /usr/bin/sqlite3 ]; then
  for k in VoodooHDA NVRM NVRMFB NVAccel; do
    p="$EXT_DIR/${k}.kext"
    id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$p/Contents/Info.plist" 2>/dev/null || true)"
    [ -n "$id" ] || continue
    [ "$(/usr/bin/sqlite3 "$KPDB" "select allowed from kext_policy where ifnull(team_id,'')='' and bundle_id='$id'" 2>/dev/null || true)" = "1" ] || continue
    ch="$(codesign -dvvv "$p" 2>&1 | awk -F= '/^CDHash=/{print $2; exit}' || true)"
    printf '%s' "$ch" | grep -Eq '^[0-9a-f]{40}$' || continue
    /usr/bin/sqlite3 "$KPDB" "update kext_load_history_v3 set cdhash='$ch' where path='$p' and bundle_id='$id' and ifnull(team_id,'')=''" 2>/dev/null || true
  done
fi

# Build AuxKC using ONLY --repository /Library/Extensions (NEVER a staging directory!)
KARG=(--allow-missing-kdk)
[ -f "$KERNEL_BIN" ] && KARG+=(--kernel "$KERNEL_BIN")
NEWKC="${KC_PATH}.new"
rm -f "$NEWKC"

echo "Running kmutil create -n aux -a x86_64 (--repository $EXT_DIR)..."
kmutil create -n aux -a x86_64 \
  --volume-root / \
  "${KARG[@]}" \
  -B "$KB_PATH" \
  -S "$KS_PATH" \
  --repository "$EXT_DIR" \
  -A "$NEWKC" \
  -z > "$WORK_TMP/kmutil-aux.log" 2>&1 \
  || { tail -n 30 "$WORK_TMP/kmutil-aux.log" >&2; die "kmutil create -n aux failed"; }
[ -s "$NEWKC" ] || die "kmutil create produced empty $NEWKC"

# Validate all 10 expected bundle IDs & 0 paths outside /Library/Extensions/
if ! validate_auxkc_inspect "$NEWKC" 1; then
  # Retry once naming every /Library/Extensions/*.kext explicitly (still strictly /Library/Extensions)
  PARGS=()
  for x in "$EXT_DIR"/*.kext; do
    [ -d "$x" ] && PARGS+=(-p "$x")
  done
  rm -f "$NEWKC"
  kmutil create -n aux -a x86_64 \
    --volume-root / \
    "${KARG[@]}" \
    -B "$KB_PATH" \
    -S "$KS_PATH" \
    --repository "$EXT_DIR" \
    ${PARGS[@]+"${PARGS[@]}"} \
    -A "$NEWKC" \
    -z > "$WORK_TMP/kmutil-aux-explicit.log" 2>&1 \
    || { tail -n 30 "$WORK_TMP/kmutil-aux-explicit.log" >&2; die "kmutil create explicit retry failed"; }
  validate_auxkc_inspect "$NEWKC" 1 || die "AuxKC validation failed after explicit retry"
fi

# Atomic swap into live AuxiliaryKernelExtensions.kc
chown root:wheel "$NEWKC"
chmod 744 "$NEWKC"
mv -f "$NEWKC" "$KC_PATH"
validate_auxkc_inspect "$KC_PATH" 1 >/dev/null
ok "Atomically installed and validated $KC_PATH (10/10 kexts, 0 stray paths)"

# Commit transaction!
TRANSACTION_ACTIVE=0

echo ""
echo "========================================================================"
echo "PLAN 2 + PLAN 3 DEPLOYMENT COMPLETE (committed cleanly)."
echo "Backup directory : $BK_DIR"
echo "Offline recovery : sudo $SHARED_RECOVER"
echo ""
echo "NEXT STEPS:"
echo "  1. Perform a FULL COLD SHUTDOWN (sudo shutdown -h now), wait 10s, power on."
echo "     (Cold shutdown clears any MT7925 USB Bluetooth firmware wedge.)"
echo "  2. After login, run: /bin/bash \"$DEPLOY_DIR/post-boot-verify.sh\""
echo "  3. Test brightness 5%..100% + DPMS sleep/wake + manual S3 sleep/wake."
echo "     Once S3 wake is confirmed clean, you may switch sleep mode:"
echo "     sudo /bin/bash \"$STAGED_SLEEP_SH\" --mode balanced"
echo "========================================================================"
