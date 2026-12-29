#!/usr/bin/env bash
# =============================================================================
# check-audio.sh — Read-only audio health check for Legion Y7000P 2025 (IAX10)
# macOS 26.7.3 Tahoe + 1401/NullMoth + VoodooHDA_BL + Intel SST DMIC prototype
#
# Usage:
#   scripts/check-audio.sh [--save-diagnostics] [--help]
#
# Safety: Strictly read-only by default. Never uses sudo, never modifies
# /Volumes/OCBOOT, /Library/Extensions, AuxKC, or NVRAM, and never reboots.
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PY="${PYTHON3:-/usr/bin/python3}"
SAVE_DIAG=0

usage() {
  cat <<'EOF'
Usage: scripts/check-audio.sh [--save-diagnostics] [--help]

Options:
  --save-diagnostics  Save local diagnostic snapshots into diagnostics/ (gitignored).
                      Never commit diagnostics/ (may contain SMBIOS serials/UUIDs/MACs).
  -h, --help          Show this help message.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --save-diagnostics) SAVE_DIAG=1 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

section() { printf '\n=== %s ===\n' "$1"; }

section "System & 1401 / NullMoth"
if command -v sw_vers >/dev/null 2>&1; then
  sw_vers
fi
printf 'Kernel: %s\n' "$(uname -r) ($(uname -m))"
if [ -r /Library/NullMoth/driver-version ]; then
  printf 'NullMoth driver-version: %s\n' "$(tr -d '\r\n' </Library/NullMoth/driver-version)"
else
  printf 'NullMoth driver-version: (not found)\n'
fi
if [ -r /Library/NullMoth/os-major ]; then
  printf 'NullMoth os-major: %s\n' "$(tr -d '\r\n' </Library/NullMoth/os-major)"
fi
if [ -r /Library/NullMoth/lastgood.log ]; then
  printf 'lastgood.log: %s\n' "$(tail -n 1 /Library/NullMoth/lastgood.log)"
fi
if [ -r /Library/NullMoth/bootguard.log ]; then
  printf 'bootguard.log (latest): %s\n' "$(tail -n 1 /Library/NullMoth/bootguard.log)"
fi

section "Audio & NullMoth NVRAM Flags"
if command -v nvram >/dev/null 2>&1; then
  BA_RAW="$(nvram boot-args 2>/dev/null | cut -f2- || true)"
  AUDIO_ARGS="$(printf '%s\n' "$BA_RAW" | tr ' ' '\n' | grep -E '^(voodoo-|alc|nmxaudio)' | tr '\n' ' ' || true)"
  printf 'Audio boot-args tokens: %s\n' "${AUDIO_ARGS:-(none)}"
  CSR_RAW="$(nvram csr-active-config 2>/dev/null | cut -f2- || true)"
  printf 'csr-active-config (raw): %s\n' "${CSR_RAW:-(not set)}"
else
  printf '(nvram command unavailable)\n'
fi

section "Loaded Audio & NullMoth Kexts"
if command -v kmutil >/dev/null 2>&1; then
  kmutil showloaded --list-only 2>/dev/null \
    | grep -iE 'VoodooHDA|NMXAudio|AppleHDA|AppleALC|SimpleHDA|IOAudioFamily|NVRM|NVAccel|NMTrust' \
    || printf '(no matching kexts loaded)\n'
  if [ -f /Library/KernelCollections/AuxiliaryKernelExtensions.kc ]; then
    AUX_NMX="$(kmutil inspect -a x86_64 -A /Library/KernelCollections/AuxiliaryKernelExtensions.kc 2>/dev/null | grep -i 'NMXAudio' || true)"
    printf 'AuxKC NMXAudio entry: %s\n' "${AUX_NMX:-(absent)}"
  fi
else
  printf '(kmutil unavailable)\n'
fi

section "CoreAudio Devices (SPAudioDataType)"
if command -v system_profiler >/dev/null 2>&1; then
  system_profiler SPAudioDataType 2>/dev/null || printf '(system_profiler failed)\n'
fi

section "Current Volume Settings"
if command -v osascript >/dev/null 2>&1; then
  osascript -e 'get volume settings' 2>/dev/null || printf '(osascript unavailable)\n'
fi

section "PCI Audio Controller Bindings (HDAS 8086:7f50 & NVIDIA 10de:22eb)"
if command -v ioreg >/dev/null 2>&1 && [ -x "$PY" ]; then
  "$PY" - <<'PYEOF'
import re, subprocess

def inspect_node(name):
    out = subprocess.run(["ioreg", "-rn", name, "-d", "2"], capture_output=True, text=True).stdout
    if not out.strip():
        print(f"  {name}: (not found in IORegistry)")
        return
    print(f"  [{name}]")
    for line in out.splitlines():
        if re.search(r'"(vendor-id|device-id|subsystem-vendor-id|subsystem-id|class-code|driver-child-bundle|acpi-path|pcidebug)"|^\s*\|\s*\+-o\s+|^\s*\+-o\s+', line):
            print("   ", line.strip())

inspect_node("HDAS")
inspect_node("pci10de,22eb")
PYEOF
else
  printf '(ioreg or python3 unavailable)\n'
fi

section "Live VoodooHDA msgbuf Summary"
MSGBUF_BIN="$REPO_ROOT/tools/vhda_msgbuf"
if [ -x "$MSGBUF_BIN" ]; then
  TMP_MSG="$(mktemp -t vhda_msgbuf.XXXXXX)"
  TMP_ERR="$(mktemp -t vhda_msgbuf_err.XXXXXX)"
  trap 'rm -f "$TMP_MSG" "$TMP_ERR"' EXIT
  if "$MSGBUF_BIN" >"$TMP_MSG" 2>"$TMP_ERR"; then
    printf 'msgbuf: %s (%s lines)\n' "$(tr '\n' ' ' <"$TMP_ERR")" "$(wc -l <"$TMP_MSG" | tr -d ' ')"
    grep -a -iE 'codec|subsystem|layout|error|warn|collision|duplicate|overlap|disable|speaker|mic|boost|mute|volume|fix|pin|patch' "$TMP_MSG" \
      | tr -d '\000' | head -n 45 || printf '(no key summary lines matched)\n'
  else
    printf 'vhda_msgbuf returned non-zero: %s\n' "$(cat "$TMP_ERR" | tr '\n' ' ')"
  fi
  rm -f "$TMP_MSG" "$TMP_ERR"
  trap - EXIT
else
  printf '(tools/vhda_msgbuf not compiled; compile with: make build)\n'
fi

section "Local DMIC Firmware Status"
FW_DIR="$REPO_ROOT/local-firmware"
FW_TOOL="$REPO_ROOT/dmic/tools/extract_firmware.py"
FW_MANIFEST="$REPO_ROOT/dmic/firmware-manifest.json"
if [ -d "$FW_DIR" ] && [ -f "$FW_TOOL" ] && [ -f "$FW_MANIFEST" ] && [ -x "$PY" ]; then
  "$PY" "$FW_TOOL" --check --dest "$FW_DIR" 2>&1 || printf '(firmware check reported non-zero)\n'
elif [ -d "$FW_DIR" ]; then
  COUNT="$(find "$FW_DIR" -type f | wc -l | tr -d ' ')"
  printf 'local-firmware/: present (%s files); run make fw-check once manifest/extractor exist.\n' "$COUNT"
else
  printf 'local-firmware/: not extracted yet (run scripts/extract-dmic-fw.sh --help).\n'
fi

if [ "$SAVE_DIAG" -eq 1 ]; then
  section "Saving Local Diagnostics Snapshot (gitignored)"
  DIAG_DIR="$REPO_ROOT/diagnostics"
  mkdir -p "$DIAG_DIR"
  system_profiler SPAudioDataType >"$DIAG_DIR/spaudio.txt" 2>/dev/null || true
  osascript -e 'get volume settings' >"$DIAG_DIR/volume-settings.txt" 2>/dev/null || true
  kmutil showloaded --list-only >"$DIAG_DIR/kexts-loaded.txt" 2>/dev/null || true
  ioreg -rn HDAS -d 4 >"$DIAG_DIR/ioreg-audio-pci.txt" 2>/dev/null || true
  ioreg -rn pci10de,22eb -d 2 >>"$DIAG_DIR/ioreg-audio-pci.txt" 2>/dev/null || true
  ioreg -rc VoodooHDADevice -l >"$DIAG_DIR/ioreg-voodoohda.txt" 2>/dev/null || true
  if [ -x "$MSGBUF_BIN" ]; then
    "$MSGBUF_BIN" >"$DIAG_DIR/vhda_msgbuf.txt" 2>"$DIAG_DIR/vhda_msgbuf.err" || true
  fi
  printf 'Saved read-only snapshots to %s\n' "$DIAG_DIR"
  printf 'REMINDER: diagnostics/ is gitignored; review for privacy before sharing.\n'
fi
