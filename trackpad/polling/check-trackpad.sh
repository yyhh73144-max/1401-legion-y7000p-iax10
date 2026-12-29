#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIG_PATH="$REPO_ROOT/diagnostics/current-oc-config.plist"

usage() {
    cat <<'EOF'
Usage: check-trackpad.sh [--config <path>]

Read-only status check for ELAN06FA I2C trackpad, interrupt mode,
boot-args polling flag, SSDT-TPD0-APIC state, YogaSMC/IdeaVPC, and hidutil.
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --config)
            if [ "$#" -lt 2 ]; then
                echo "error: --config requires a path" >&2
                exit 2
            fi
            CONFIG_PATH="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

echo "=== boot-args (live NVRAM) ==="
BOOT_ARGS="$(nvram boot-args 2>/dev/null | sed 's/^boot-args[[:space:]]*//' || true)"
echo "${BOOT_ARGS:-<empty or unreadable>}"
HAS_POLLING_ARG=0
case " $BOOT_ARGS " in
    *" -vi2c-force-polling "*) HAS_POLLING_ARG=1 ;;
esac
echo "has -vi2c-force-polling: $HAS_POLLING_ARG"

echo ""
echo "=== SSDT-TPD0-APIC.aml & config.plist status ==="
if [ -f "$CONFIG_PATH" ]; then
    python3 - "$CONFIG_PATH" <<'PY'
import plistlib, sys
path = sys.argv[1]
with open(path, "rb") as fh:
    cfg = plistlib.load(fh)
entries = [e for e in cfg.get("ACPI", {}).get("Add", []) if e.get("Path") == "SSDT-TPD0-APIC.aml"]
if entries:
    e = entries[0]
    print(f"config={path}")
    print(f"SSDT-TPD0-APIC.aml Enabled={e.get('Enabled')} | Comment={e.get('Comment', '')}")
else:
    print(f"config={path}: SSDT-TPD0-APIC.aml not present in ACPI/Add")
xosi = [e for e in cfg.get("ACPI", {}).get("Add", []) if e.get("Path") == "SSDT-XOSI.aml"]
if xosi:
    print(f"SSDT-XOSI.aml Enabled={xosi[0].get('Enabled')}")
ba = cfg.get("NVRAM", {}).get("Add", {}).get("7C436110-AB2A-4BBB-A880-FE41995C9F82", {}).get("boot-args", "")
print(f"config boot-args has -vi2c-force-polling: {'-vi2c-force-polling' in ba.split()}")
PY
else
    echo "config not found: $CONFIG_PATH (skipped)"
fi

echo ""
echo "=== IOReg: TPD0 (Interrupt Mode / APIC vs Polling) ==="
TPD0_OUT="$(ioreg -r -n TPD0 -d 2 2>/dev/null || true)"
printf '%s\n' "${TPD0_OUT:-<TPD0 not found>}" | grep -E 'TPD0|"name"|"IOName"|"Interrupt Mode"|"IOInterruptControllers"|"IOInterruptSpecifiers"|"i2cAddress"|"sclHz"|"addrWidth"|"_STA"|VoodooI2CHIDDevice|VoodooI2CPrecisionTouchpad' || true

INTERRUPT_MODE="$(printf '%s\n' "$TPD0_OUT" | sed -n 's/.*"Interrupt Mode" = "\([^"]*\)".*/\1/p' | head -n 1)"
if [ "$HAS_POLLING_ARG" -eq 1 ] && [ "$INTERRUPT_MODE" = "APIC" ]; then
    echo ""
    echo "NOTE: -vi2c-force-polling is set, yet Interrupt Mode is still APIC."
    echo "      VoodooI2C 2.9.1 validateAPICInterrupt() returns early on GSI <= 0x2f"
    echo "      (0x20 from DSDT TPD0._CRS SBFI) before checking -vi2c-force-polling."
fi

echo ""
echo "=== IOReg: VoodooI2C / ELAN06FA / QuietTimeAfterTyping ==="
ioreg -r -c VoodooI2CPrecisionTouchpadHIDEventDriver -d 1 2>/dev/null | grep -E 'VoodooI2CPrecisionTouchpadHIDEventDriver|"VendorID"|"ProductID"|"Transport"|"QuietTimeAfterTyping"|"ReportInterval"|"CFBundleIdentifier"' || echo "<driver not found>"

echo ""
echo "=== IOReg: I2C1 controller ==="
ioreg -r -n I2C1 -d 2 2>/dev/null | grep -E 'I2C1|"name"|"device-id"|"vendor-id"|"acpi-path"|VoodooI2CPCILakeController|I2CClkRate' || echo "<I2C1 not found>"

echo ""
echo "=== IOReg: YogaSMC / IdeaVPC touchpad state ==="
ioreg -r -c IdeaVPC -d 1 2>/dev/null | grep -E 'IdeaVPC|"VersionInfo"|"Capability"|"VPCconfig"|"FnlockMode"|"YogaWMISupported"' || echo "<IdeaVPC not found>"

echo ""
echo "=== Loaded kexts (trackpad stack) ==="
kmutil showloaded --list-only 2>/dev/null | grep -E 'VoodooI2C|VoodooGPIO|VoodooInput|LegionI2C|YogaSMC' || echo "<none matched>"

echo ""
echo "=== hidutil list (ELAN06FA / VoodooI2C) ==="
hidutil list 2>/dev/null | grep -E '^Services:|^Devices:|^VendorID|0x4f3|0x327e|VoodooI2C' || true
