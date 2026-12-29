#!/bin/bash
# Read-only post-cold-boot verification checklist for Plan 2 + Plan 3.
# Safe to run without sudo (prints PASS / WARN / FAIL per subsystem).
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=C.UTF-8

DEPLOY_DIR="$(cd "$(dirname "$0")" && pwd)"
POLISH_ROOT="$(cd "$DEPLOY_DIR/.." && pwd)"
BUILD_NMTRUST_PY="$DEPLOY_DIR/build-nmtrust-list.py"

PASS=0
WARN=0
FAIL=0

p_pass() { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$*"; }
p_warn() { WARN=$((WARN + 1)); printf '  [WARN] %s\n' "$*"; }
p_fail() { FAIL=$((FAIL + 1)); printf '  [FAIL] %s\n' "$*"; }
hdr()    { echo ""; echo "=== $* ==="; }
sha_of() { shasum -a 256 "$1" | awk '{print $1}'; }

BOOTARGS="$(sysctl -n kern.bootargs 2>/dev/null || true)"
BOOT_SEC="$(sysctl -n kern.boottime 2>/dev/null | sed -E 's/.*sec = ([0-9]+),.*/\1/' || echo 0)"
LOADED_KEXTS="$(kmutil showloaded 2>/dev/null || true)"

echo "Plan 2 + Plan 3 Post-Cold-Boot Verification — $(date '+%Y-%m-%d %H:%M:%S')"
echo "macOS: $(sw_vers -productVersion) ($(sw_vers -buildVersion))  Kernel: $(uname -r)"

# ------------------------------------------------------------------------------
# 1. Bluetooth (bt-fixer)
# ------------------------------------------------------------------------------
hdr "1. Bluetooth (Transport: USB, 0 crashes)"
case " $BOOTARGS " in
  *" bt-transport-override=0 "*) p_pass "kern.bootargs contains bt-transport-override=0" ;;
  *) p_fail "kern.bootargs missing bt-transport-override=0" ;;
esac

BT_PROF="$(system_profiler SPBluetoothDataType 2>/dev/null || true)"
if printf '%s\n' "$BT_PROF" | grep -q 'Transport: USB'; then
  p_pass "SPBluetoothDataType reports Transport: USB"
else
  tr_line="$(printf '%s\n' "$BT_PROF" | grep -m1 'Transport:' || echo '(none)')"
  p_fail "SPBluetoothDataType Transport is not USB ($tr_line)"
fi

if pgrep -x bluetoothd >/dev/null 2>&1; then
  p_pass "bluetoothd running (PID $(pgrep -x bluetoothd | head -1))"
else
  p_fail "bluetoothd is not running"
fi

bt_crashes=0
for f in /Library/Logs/DiagnosticReports/*bluetoothd*.ips; do
  [ -f "$f" ] || continue
  mt="$(stat -f %m "$f" 2>/dev/null || echo 0)"
  [ "$mt" -ge "$BOOT_SEC" ] && bt_crashes=$((bt_crashes + 1))
done
if [ "$bt_crashes" -eq 0 ]; then
  p_pass "0 bluetoothd crash reports since current boot"
else
  p_fail "$bt_crashes bluetoothd crash report(s) since current boot"
fi

for bid in org.watchthelight.WTLWireless.Bt as.acidanthera.BlueToolFixup org.watchthelight.LegionBtFix com.itlmt7925.btledlfix org.local.BtRpaFix; do
  if printf '%s\n' "$LOADED_KEXTS" | grep -Fq "$bid"; then
    p_pass "Loaded: $bid"
  else
    p_fail "Not loaded: $bid"
  fi
done

# ------------------------------------------------------------------------------
# 2. USB Port Map (usb-mapper: UTBMap 13+1, 0 on TDM0, 4 internal USBPortType=2)
# ------------------------------------------------------------------------------
hdr "2. USB Port Map (UTBMap: XHCI 13 + TXHC 1, 0 on TDM0, 4 internal ports)"
USB_CHECK_OUT="$(python3 - <<'PY'
import re, subprocess

def ioreg(*args):
    return subprocess.check_output(["ioreg", *args], text=True, encoding="utf-8", errors="replace")

# Check TDM0 has 0 USBToolBox children
tdm = ioreg("-r", "-n", "TDM0", "-d", "2")
if "USBToolBox" in tdm:
    print("FAIL|TDM0 still has USBToolBox attached (UTBDefault may still be active)")
else:
    print("PASS|TDM0 has 0 USBToolBox personalities attached")

# Parse XHCI and TXHC ports via AppleUSBXHCIPCI
ports_txt = ioreg("-r", "-c", "AppleUSBXHCIPCI", "-l", "-w0")
xhci_ports = 0
txhc_ports = 0
cur_ctrl = None
port_entries = []
cur_port = None

for line in ports_txt.splitlines():
    m_ctrl = re.search(r"\+-o\s+(XHCI|TXHC)@", line)
    if m_ctrl:
        cur_ctrl = m_ctrl.group(1)
        cur_port = None
        continue
    m_port = re.search(r"\+-o\s+([A-Za-z0-9_]+)@([0-9a-f]+)\s+<class AppleUSB(20|30)XHCIPort", line)
    if m_port and cur_ctrl:
        if cur_ctrl == "XHCI":
            xhci_ports += 1
        elif cur_ctrl == "TXHC":
            txhc_ports += 1
        cur_port = {"ctrl": cur_ctrl, "name": m_port.group(1), "port_hex": None, "connector": None, "port_type": None}
        port_entries.append(cur_port)
        continue
    if cur_port is not None:
        m_p = re.search(r'"port"\s*=\s*<([0-9a-f]+)>', line)
        if m_p and cur_port["port_hex"] is None:
            cur_port["port_hex"] = m_p.group(1).lower()
        m_c = re.search(r'"UsbConnector"\s*=\s*(\d+)', line)
        if m_c and cur_port["connector"] is None:
            cur_port["connector"] = int(m_c.group(1))
        m_t = re.search(r'"USBPortType"\s*=\s*(\d+)', line)
        if m_t and cur_port["port_type"] is None:
            cur_port["port_type"] = int(m_t.group(1))

if xhci_ports == 13 and txhc_ports == 1:
    print(f"PASS|Active USB port counts match 13+1 (XHCI={xhci_ports}, TXHC={txhc_ports})")
else:
    print(f"FAIL|Unexpected USB port counts (XHCI={xhci_ports} expected 13, TXHC={txhc_ports} expected 1)")

# Check 4 internal devices (HS02=0x02, HS04=0x04, HS11=0x0b, HS14=0x0e)
internal_specs = (("HS02", "02000000"), ("HS04", "04000000"), ("HS11", "0b000000"), ("HS14", "0e000000"))
int_ok = 0
int_details = []
for name, phex in internal_specs:
    matches = [p for p in port_entries if p["ctrl"] == "XHCI" and (p["name"] == name or p["port_hex"] == phex)]
    if matches and (matches[0]["port_type"] == 2 or matches[0]["connector"] == 255):
        int_ok += 1
        int_details.append(f"{name}(type={matches[0]['port_type']},conn={matches[0]['connector']})")
    else:
        int_details.append(f"{name}(WRONG:{matches})")
if int_ok == 4:
    print("PASS|All 4 internal USB ports marked internal (USBPortType=2 / UsbConnector=255): " + ", ".join(int_details))
else:
    print("FAIL|Internal USB port check failed: " + ", ".join(int_details))

ss_found = sorted({p["name"] for p in port_entries if p["ctrl"] == "XHCI" and p["name"] in ("SS02", "SS03", "SS04", "SS05")})
if ss_found == ["SS02", "SS03", "SS04", "SS05"]:
    print("PASS|PCH SuperSpeed ports SS02..SS05 recovered on XHCI")
else:
    print(f"FAIL|Missing PCH SuperSpeed ports on XHCI (found: {ss_found})")
PY
)"
while IFS='|' read -r status msg; do
  case "$status" in
    PASS) p_pass "$msg" ;;
    WARN) p_warn "$msg" ;;
    FAIL) p_fail "$msg" ;;
  esac
done <<< "$USB_CHECK_OUT"

# ------------------------------------------------------------------------------
# 3. Audio (NMXAudio + VoodooHDA LE + IOAudioFamily + AppleUSBAudio)
# ------------------------------------------------------------------------------
hdr "3. Audio (NMXAudio + VoodooHDA LE + IOAudioFamily + AppleUSBAudio)"
case " $BOOTARGS " in
  *" nmxaudio=2 "*) p_pass "kern.bootargs contains nmxaudio=2" ;;
  *) p_fail "kern.bootargs missing nmxaudio=2" ;;
esac

for bid in com.apple.iokit.IOAudioFamily org.voodoo.driver.VoodooHDA com.nullmoth.NMXAudio; do
  if printf '%s\n' "$LOADED_KEXTS" | grep -Fq "$bid"; then
    line="$(printf '%s\n' "$LOADED_KEXTS" | grep -F "$bid" | head -1 | sed 's/^ *//')"
    p_pass "Loaded: $line"
  else
    p_fail "Not loaded: $bid"
  fi
done

if printf '%s\n' "$LOADED_KEXTS" | grep -Fq '650D6071-888E-3167-B4D7-0FDDB1498D75'; then
  p_pass "Loaded VoodooHDA UUID matches staged LE build (650D6071-...)"
else
  p_warn "Loaded VoodooHDA UUID differs from staged LE UUID 650D6071-... (check kmutil showloaded)"
fi

if printf '%s\n' "$LOADED_KEXTS" | grep -Fq 'com.apple.driver.AppleUSBAudio'; then
  p_pass "Loaded: com.apple.driver.AppleUSBAudio"
else
  p_warn "com.apple.driver.AppleUSBAudio not currently loaded (normal if no USB audio device attached)"
fi

AUDIO_PROF="$(system_profiler SPAudioDataType 2>/dev/null || true)"
if printf '%s\n' "$AUDIO_PROF" | grep -qiE 'VoodooHDA|ALC287|Speaker|Headphone'; then
  p_pass "SPAudioDataType lists built-in VoodooHDA audio devices"
else
  p_fail "SPAudioDataType missing built-in VoodooHDA audio devices"
fi
if printf '%s\n' "$AUDIO_PROF" | grep -qiE 'NMXAudio|NVIDIA|HDMI|DisplayPort'; then
  p_pass "SPAudioDataType lists NMXAudio / NVIDIA HDMI/DP output"
else
  p_warn "SPAudioDataType shows no NVIDIA HDMI/DP output (expected if no external monitor is connected)"
fi

# ------------------------------------------------------------------------------
# 4. Sleep Policy (pmset -g custom)
# ------------------------------------------------------------------------------
hdr "4. Sleep Policy (pmset -g custom)"
PM_OUT="$(pmset -g custom 2>/dev/null || true)"
PM_CHECK_OUT="$(python3 - "$PM_OUT" <<'PY'
import re, sys
txt = sys.argv[1]
sections = {}
cur = None
for line in txt.splitlines():
    m = re.match(r"^([A-Za-z ]+ Power):$", line.strip())
    if m:
        cur = m.group(1); sections[cur] = {}; continue
    if cur:
        parts = line.strip().split(None, 1)
        if len(parts) == 2:
            sections[cur][parts[0]] = parts[1]

req_zero = ("hibernatemode", "standby", "powernap", "tcpkeepalive", "womp", "proximitywake", "ttyskeepawake", "networkoversleep")
errs = []
for sec in ("AC Power", "Battery Power"):
    d = sections.get(sec, {})
    for k in req_zero:
        if d.get(k) != "0":
            errs.append(f"{sec}.{k}={d.get(k)}")
if errs:
    print("FAIL|Anti-sleep-death pmset invariants violated: " + ", ".join(errs))
else:
    ac = sections.get("AC Power", {})
    bat = sections.get("Battery Power", {})
    print(f"PASS|All anti-sleep-death pmset flags = 0 (AC sleep={ac.get('sleep')} disp={ac.get('displaysleep')}; Bat sleep={bat.get('sleep')} disp={bat.get('displaysleep')})")
PY
)"
while IFS='|' read -r status msg; do
  case "$status" in
    PASS) p_pass "$msg" ;;
    WARN) p_warn "$msg" ;;
    FAIL) p_fail "$msg" ;;
  esac
done <<< "$PM_CHECK_OUT"

# ------------------------------------------------------------------------------
# 5. VoodooI2C Wake Fix & ELAN06FA Trackpad
# ------------------------------------------------------------------------------
hdr "5. VoodooI2C Wake Deadlock Fix & ELAN06FA Trackpad"
for bid in com.alexandred.VoodooI2C org.coolstar.VoodooGPIO com.alexandred.VoodooI2CServices me.kishorprins.VoodooInput com.alexandred.VoodooI2CHID org.zhen.YogaSMC; do
  if printf '%s\n' "$LOADED_KEXTS" | grep -Fq "$bid"; then
    p_pass "Loaded: $bid"
  else
    p_fail "Not loaded: $bid"
  fi
done

STAGED_I2C_BIN="$POLISH_ROOT/voodooi2c-sleep-fix/staged/VoodooI2C.kext/Contents/MacOS/VoodooI2C"
if [ -f "$STAGED_I2C_BIN" ]; then
  want_i2c_uuid="$(dwarfdump --uuid "$STAGED_I2C_BIN" 2>/dev/null | awk '{print $2; exit}' || true)"
  if [ -n "$want_i2c_uuid" ] && printf '%s\n' "$LOADED_KEXTS" | grep -Fq "$want_i2c_uuid"; then
    p_pass "Loaded VoodooI2C UUID matches patched build ($want_i2c_uuid)"
  elif printf '%s\n' "$LOADED_KEXTS" | grep -Fq '49691D8A-EA92-32CE-A2FD-24AD6DDF45A6'; then
    p_fail "Loaded VoodooI2C is STILL old unpatched UUID 49691D8A-...!"
  else
    p_warn "Loaded VoodooI2C UUID differs from staged ($want_i2c_uuid)"
  fi
fi

I2C_HID="$(ioreg -r -c VoodooI2CHIDDevice -d 1 2>/dev/null || true)"
if printf '%s\n' "$I2C_HID" | grep -q '"VendorID" = 1267' && printf '%s\n' "$I2C_HID" | grep -q '"ProductID" = 12926'; then
  p_pass "ELAN06FA I2C trackpad (04f3:327e) active under VoodooI2CHIDDevice"
else
  p_fail "ELAN06FA (04f3:327e) not active under VoodooI2CHIDDevice"
fi

# ------------------------------------------------------------------------------
# 6. NMTrust & GPU Userland (NVMTLDriver, libnvmtl_translate, nvrm610.conf)
# ------------------------------------------------------------------------------
hdr "6. NMTrust & GPU Userland (NVMTLDriver, Translator, nvrm610.conf)"
nm_routed="$(sysctl -n debug.nmtrust_routed 2>/dev/null || echo '')"
nm_hashes="$(sysctl -n debug.nmtrust_hashes 2>/dev/null || echo '')"
nm_allowed="$(sysctl -n debug.nmtrust_allowed 2>/dev/null || echo '')"
if [ "$nm_routed" = "2" ] && [ "$nm_hashes" = "16" ] && [ "${nm_allowed:-0}" -gt 0 ] 2>/dev/null; then
  p_pass "NMTrust active: routed=$nm_routed hashes=$nm_hashes allowed=$nm_allowed"
else
  p_fail "NMTrust unexpected state: routed=${nm_routed:-?} hashes=${nm_hashes:-?} allowed=${nm_allowed:-?}"
fi

if codesign --verify --deep --strict /Library/GPUBundles/NVMTLDriver.bundle >/dev/null 2>&1; then
  p_pass "NVMTLDriver.bundle deep strict codesign OK"
else
  p_fail "NVMTLDriver.bundle codesign verify FAILED"
fi

if python3 "$BUILD_NMTRUST_PY" --verify-kext /Library/Extensions/NMTrustList.kext --gpubundles /Library/GPUBundles --expected-count 16 >/dev/null 2>&1; then
  p_pass "NMTrustList.kext matches all 16 on-disk GPUBundles binaries 1:1"
else
  p_fail "NMTrustList.kext CDHash parity check FAILED"
fi

for kv in NVMTL_SURF_IMPORT_CACHE=1 NVRM_EVENT_WAIT=1 NVMTL_HAZARD=1 NVMTL_HAZARD_DISPATCH=1; do
  if grep -qxF "$kv" /Library/GPUBundles/nvmtl/nvrm610.conf 2>/dev/null; then
    p_pass "nvrm610.conf contains $kv"
  else
    p_fail "nvrm610.conf missing $kv"
  fi
done

if LC_ALL=C grep -aq 'NVMTL_FLAVOR=release' /Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver; then
  p_pass "Installed NVMTLDriver has NVMTL_FLAVOR=release"
else
  p_fail "Installed NVMTLDriver missing NVMTL_FLAVOR=release"
fi

nvmtl_uuid="$(dwarfdump --uuid /Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver 2>/dev/null | awk '{print $2; exit}' || true)"
if [ "$nvmtl_uuid" = "252602A9-9E16-388E-A0CD-E44468AE4F47" ]; then
  p_pass "Installed NVMTLDriver LC_UUID matches staged Layer-2 build ($nvmtl_uuid)"
else
  p_fail "Installed NVMTLDriver LC_UUID=${nvmtl_uuid:-?} (expected 252602A9-9E16-388E-A0CD-E44468AE4F47)"
fi

xlate_uuid="$(dwarfdump --uuid /Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/libnvmtl_translate.dylib 2>/dev/null | awk '{print $2; exit}' || true)"
if [ "$xlate_uuid" = "B8094280-8FC1-3232-8B1B-7EA0A764D408" ]; then
  p_pass "Installed libnvmtl_translate.dylib LC_UUID matches staged Layer-3 build ($xlate_uuid)"
else
  p_fail "Installed libnvmtl_translate.dylib LC_UUID=${xlate_uuid:-?} (expected B8094280-8FC1-3232-8B1B-7EA0A764D408)"
fi

# ------------------------------------------------------------------------------
# 7. GPU Kernel Kexts (NVRM, NVRMFB, NVAccel) + TGP + pageoff_unlocked_wait
# ------------------------------------------------------------------------------
hdr "7. GPU Kernel Kexts, TGP & debug.nvaccel_pageoff_unlocked_wait"

check_gpu_kext() {
  local name="$1" want_uuid="$2" want_sha="$3"
  local got_sha
  got_sha="$(sha_of "/Library/Extensions/${name}.kext/Contents/MacOS/${name}")"
  if [ "$got_sha" = "$want_sha" ] && printf '%s\n' "$LOADED_KEXTS" | grep -Fq "$want_uuid"; then
    p_pass "${name}.kext loaded UUID=${want_uuid} & on-disk SHA=${got_sha:0:12}..."
  else
    p_fail "${name}.kext mismatch (disk SHA=${got_sha:0:12} want=${want_sha:0:12}, want UUID=${want_uuid})"
  fi
}

check_gpu_kext "NVRM"    "E5802A7E-393F-3A8E-A3A8-DF5792721384" "7ff6e525665563d13ab1e44f526f41b3eb90e55a879d73dcd12efc6c510a31ee"
check_gpu_kext "NVRMFB"  "BFDEF59A-7A35-37AE-B317-FDC632BF9C42" "956fcc9c29b5754920a1c4880c7acf900b5dfef62e0b6967d7e35fe5dc583045"
check_gpu_kext "NVAccel" "B58C44F0-BFEE-3DD6-9606-51D782463C7A" "b9a9e3e2adbe5aa299fc911950081899286bc0662d7c94841afb45aeae7eca4c"

po_val="$(sysctl -n debug.nvaccel_pageoff_unlocked_wait 2>/dev/null || echo '')"
if [ "$po_val" = "1" ]; then
  p_pass "debug.nvaccel_pageoff_unlocked_wait = 1 (persisted via LaunchDaemon)"
else
  p_fail "debug.nvaccel_pageoff_unlocked_wait = ${po_val:-missing} (expected 1)"
fi

tgp_en="$(sysctl -n debug.nvrm_tgp_enable 2>/dev/null || echo '')"
tgp_st="$(sysctl -n debug.nvrm_tgp_state 2>/dev/null || echo '')"
tgp_ac="$(sysctl -n debug.nvrm_tgp_ac 2>/dev/null || echo '')"
tgp_ap="$(sysctl -n debug.nvrm_tgp_applies 2>/dev/null || echo '')"
if [ -n "$tgp_en" ]; then
  p_pass "debug.nvrm_tgp_* active: enable=$tgp_en state=$tgp_st ac=$tgp_ac applies=$tgp_ap"
else
  p_fail "debug.nvrm_tgp_* sysctls absent (check nvrmtgp=1 boot-arg)"
fi

for ba in nvrmtgp=1 nvrmgps=1 nvrmnvpcf=1 nvfbhidpi=1; do
  case " $BOOTARGS " in
    *" $ba "*) p_pass "kern.bootargs preserves $ba" ;;
    *) p_fail "kern.bootargs missing $ba" ;;
  esac
done

# Check AuxKC holds all 10 expected bundle IDs and 0 stray staging paths
AUX_INS="$(kmutil inspect -a x86_64 -A /Library/KernelCollections/AuxiliaryKernelExtensions.kc 2>/dev/null || true)"
AUX_CHECK_OUT="$(python3 - "$AUX_INS" <<'PY'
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
        found[parts[0]] = parts[2]
missing = sorted(expected - set(found))
bad = [
    f"{k}:{v}" for k, v in found.items()
    if (k != "com.apple.driver.AppleMobileDevice" and not v.startswith("/Library/Extensions/"))
    or any(x in v for x in ("/Users/", "/tmp/", "/var/tmp/", "/private/"))
]
if missing or bad:
    print(f"FAIL|AuxKC check failed (missing={missing}, bad_paths={bad})")
else:
    print(f"PASS|AuxKC holds all {len(found)} expected bundle IDs with 0 stray paths")
PY
)"
while IFS='|' read -r status msg; do
  case "$status" in
    PASS) p_pass "$msg" ;;
    FAIL) p_fail "$msg" ;;
  esac
done <<< "$AUX_CHECK_OUT"

# ------------------------------------------------------------------------------
# 8. Display & Native 12-bit Brightness (1600x1000 HiDPI @ 240Hz)
# ------------------------------------------------------------------------------
hdr "8. Display (1600x1000 HiDPI @ 240Hz) & Native 12-bit CSOT Backlight"
DISP_PROF="$(system_profiler SPDisplaysDataType 2>/dev/null || true)"
if printf '%s\n' "$DISP_PROF" | grep -q 'Resolution: 3200 x 2000' \
   && printf '%s\n' "$DISP_PROF" | grep -q 'UI Looks like: 1600 x 1000 @ 240.00Hz'; then
  p_pass "Display active: 3200x2000 (UI Looks like: 1600 x 1000 @ 240.00Hz)"
else
  p_fail "Display mode is NOT 3200x2000 / 1600x1000 @ 240.00Hz"
fi

if printf '%s\n' "$DISP_PROF" | grep -q 'Metal Support: Metal 4'; then
  p_pass "Metal Support: Metal 4 active on RTX 5060"
else
  p_fail "Metal 4 not reported in SPDisplaysDataType"
fi

if ioreg -r -c NVRMBacklightHandler -d 1 2>/dev/null | grep -q 'NVRMBacklightHandler'; then
  p_pass "NVRMBacklightHandler active in IORegistry (test brightness keys 5%..100% manually)"
else
  p_fail "NVRMBacklightHandler missing from IORegistry"
fi

echo ""
echo "================================================================"
echo "SUMMARY: PASS=$PASS  WARN=$WARN  FAIL=$FAIL"
echo "================================================================"
[ "$FAIL" -eq 0 ]
