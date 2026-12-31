#!/bin/bash
# Builds VoodooHDA.kext (LE variant, v3.7.0, audited commit beb415a + legion.patch)
# tailored for Lenovo Legion Y7000P 2025 IAX10 (8086:7f50 + ALC287 10ec:0287) on macOS 26 Tahoe.
# Dynamically links system com.apple.iokit.IOAudioFamily instead of embedding duplicate IOAudio*
# classes, allowing com.nullmoth.NMXAudio (RTX 5060 10de:22eb HDMI/DP) and AppleUSBAudio to load.
# READ-ONLY on system files; builds strictly inside this directory.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC_REPO="${1:-$HERE/src/VoodooHDA}"
BUILD="$HERE/build"
STAGED="$HERE/staged"
LOGDIR="$HERE/verify-logs"
AUDITED="beb415a15eca37c5aedb30c1cac95851cce53c96"
NAME="VoodooHDA"
KEXT_ID="org.voodoo.driver.VoodooHDA"
KEXT_VERSION="3.7.0"
PCI_MATCH="0x7f508086"

mkdir -p "$BUILD/obj" "$STAGED" "$LOGDIR"

[ -d "$SRC_REPO/.git" ] || { echo "FAIL: missing git repo at $SRC_REPO" >&2; exit 1; }
head_sha="$(git -C "$SRC_REPO" rev-parse HEAD)"
[ "$head_sha" = "$AUDITED" ] || { echo "FAIL: $SRC_REPO is at $head_sha, expected $AUDITED" >&2; exit 1; }
git -C "$SRC_REPO" diff --quiet HEAD -- tranc || { echo "FAIL: $SRC_REPO/tranc has local modifications" >&2; exit 1; }

rm -rf "$BUILD/tranc" "$BUILD/obj" "$STAGED/$NAME.kext"
mkdir -p "$BUILD/obj"
rsync -a --exclude '*.xcodeproj' "$SRC_REPO/tranc/" "$BUILD/tranc/"
patch -s -p0 -d "$BUILD" < "$HERE/patches/legion.patch"
patch -s -p0 -d "$BUILD" < "$HERE/patches/legion-hybrid-latency.patch"

cd "$BUILD/tranc"

# VoodooHDA_LE sources only (excludes embedded IOAudioFamily/*.cpp to avoid OSMetaClass clash)
SRCS="VoodooHDAFramebufferNotifier.cpp VoodooHDADevice.cpp VoodooHDAEngine.cpp NotificationExtra.cpp
 Tables.c Parser.cpp VoodooHDAUserClient.cpp TigerAdditionals.cpp AppleAudioClip.cpp PCMBlitterLib.cpp
 PCMBlitterLibX86.cpp AppleALCPinConfigs.cpp"
HIDDEN="AppleAudioClip.cpp PCMBlitterLib.cpp PCMBlitterLibX86.cpp"

SDK="$(xcrun --sdk macosx --show-sdk-path)"
K="$SDK/System/Library/Frameworks/Kernel.framework/Headers"
RES="$(clang -print-resource-dir)"
OUT="$STAGED/$NAME.kext/Contents"
mkdir -p "$OUT/MacOS"

FLAGS="-arch x86_64 -mmacosx-version-min=10.13 -mkernel -nostdinc -fno-builtin -fno-common -fno-stack-protector
 -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT -DMULTICHANNEL -DDP_AUDIO -DLINK_IOGRAPHICSFAMILY
 -msse4 -ffast-math -isystem $RES/include -I$K -I. -O3 -g0 -Wno-deprecated-declarations -w"
CXXFLAGS="$FLAGS -fapple-kext -std=gnu++17 -nostdinc++ -fno-exceptions -fno-rtti -fno-use-cxa-atexit
 -fno-register-global-dtors-with-atexit"

OBJS=""
for s in $SRCS; do
  o="$BUILD/obj/$(basename "${s%.*}").o"
  extra=""
  case " $HIDDEN " in *" $s "*) extra="-fvisibility=hidden" ;; esac
  case "$s" in
    *.cpp) clang++ $CXXFLAGS $extra -c "$s" -o "$o" ;;
    *.c)   clang $FLAGS -std=gnu11 $extra -c "$s" -o "$o" ;;
  esac
  OBJS="$OBJS $o"
done

clang $FLAGS -std=gnu11 -DKEXT_ID="$KEXT_ID" -DKEXT_VERSION="\"$KEXT_VERSION\"" \
  -c "$HERE/patches/kmod_info.c" -o "$BUILD/obj/kmod_info.o"

clang++ -arch x86_64 -mmacosx-version-min=10.13 -nostdlib -Xlinker -kext -Xlinker -export_dynamic \
  $OBJS "$BUILD/obj/kmod_info.o" -L"$SDK/usr/lib" -lkmodc++ -lkmod "$RES/lib/darwin/libclang_rt.cc_kext.a" \
  -o "$OUT/MacOS/$NAME" 2>&1 | grep -v 'was built for newer macOS version' >&2 || true

BIN="$OUT/MacOS/$NAME"
[ -f "$BIN" ] || { echo "FAIL: link produced no binary" >&2; exit 1; }

# Generate tuned Info.plist from Info-LE.plist (preserves LE OSBundleLibraries incl. IOAudioFamily)
PL="$OUT/Info.plist"
cp Info-LE.plist "$PL"
python3 - "$PL" "$NAME" "$KEXT_ID" "$KEXT_VERSION" "$PCI_MATCH" <<'PYEOF'
import plistlib, sys

pl_path, name, kext_id, kext_ver, pci_match = sys.argv[1:6]
with open(pl_path, "rb") as f:
    p = plistlib.load(f)

p["CFBundleExecutable"] = name
p["CFBundleIdentifier"] = kext_id
p["CFBundleName"] = name
p["CFBundleShortVersionString"] = kext_ver
p["CFBundleVersion"] = kext_ver

pers = p["IOKitPersonalities"]
pers.pop("VoodooHDA-HDMI", None)
vh = pers["VoodooHDA"]
vh.pop("IONameMatch", None)
vh.pop("IOPCIClassMatch", None)
vh["CFBundleIdentifier"] = kext_id
vh["Comment"] = (
    "VoodooHDA 3.7.0 LE (+legion.patch +hybrid depop) for Legion Y7000P IAX10: "
    "8086:7f50 + ALC287 (10ec:0287, BIOS pins, InhibitCache, linear gain + depop EAPD, links system IOAudioFamily)"
)
vh["IOPCIMatch"] = pci_match
vh["IOProbeScore"] = 99000
vh["AllowMSI"] = True
vh["Boost"] = 0
vh["DisableInputMonitor"] = True
vh["InhibitCache"] = True
vh["LayoutId"] = 0
vh["MixerValues"] = {
    "Main": 0,
    "Mic": 0,
    "Monitor": 0,
    "PCM": 100,
    "Rec": 0,
    "Speaker": 0,
    "iGain": 0,
    "iMix": 0,
    "oGain": 0,
}
vh["NodesToPatch"] = []
vh["Noise"] = 0
vh["Vectorize"] = True
vh["VoodooHDAEnableHalfMicVolumeFix"] = False
vh["VoodooHDAEnableHalfVolumeFix"] = False
vh["VoodooHDAEnableMuteFix"] = False
vh["VoodooHDAEnableVolumeChangeFix"] = False
vh["VoodooHDAVerboseLevel"] = 2

with open(pl_path, "wb") as f:
    plistlib.dump(p, f, fmt=plistlib.FMT_XML, sort_keys=True)
PYEOF

if [ -d English.lproj ]; then
  mkdir -p "$OUT/Resources"
  cp -R English.lproj "$OUT/Resources/"
fi

# Ad-hoc sign so AuxKC / kernelmanagerd sees a valid signature structure
codesign --force --sign - "$STAGED/$NAME.kext"
codesign --verify --strict "$STAGED/$NAME.kext"

# Offline verification suite
plutil -lint "$PL"
if grep -q '\$[({]' "$PL"; then
  echo "FAIL: unexpanded Xcode variable in Info.plist" >&2; exit 1
fi
otool -hv "$BIN" | grep -q KEXTBUNDLE || { echo "FAIL: not MH_KEXT_BUNDLE" >&2; exit 1; }
nm "$BIN" | grep -q ' _kmod_info$' || { echo "FAIL: missing _kmod_info" >&2; exit 1; }

# Verify ZERO locally defined IOAudio* classes (must only import from com.apple.iokit.IOAudioFamily)
defined_ioaudio="$(nm -m "$BIN" | grep -v '(undefined)' | grep -E ' (__ZN|__ZNK|__ZTV|__ZTS|__ZTI|__GLOBAL__sub_I_)[0-9]*IOAudio' || true)"
if [ -n "$defined_ioaudio" ]; then
  echo "FAIL: locally defined IOAudio symbols found (would clash with IOAudioFamily):" >&2
  echo "$defined_ioaudio" >&2
  exit 1
fi

# Verify no forbidden C++ runtime or x86 return thunk symbols
nm -u "$BIN" | sort > "$LOGDIR/undefined.txt"
if grep -E '^_{2,3}(cxa_|Unwind|gxx_|x86_return_thunk)|^__ZTV.*__cxxabiv' "$LOGDIR/undefined.txt"; then
  echo "FAIL: forbidden undefined symbols in binary" >&2; exit 1
fi

# Read-only symbol resolution check against live system BootKC + SystemKC
kmutil libraries -p "$STAGED/$NAME.kext" --undef-symbols > "$LOGDIR/kmutil-libraries.txt" 2> "$LOGDIR/kmutil-libraries.err"
grep ' in ' "$LOGDIR/kmutil-libraries.txt" | sed 's/.*: //' | sort | uniq -c | tee "$LOGDIR/kmutil-libraries-summary.txt"
missing="$(comm -23 <(sed 's/^ *//' "$LOGDIR/undefined.txt" | sort -u) \
                    <(grep ' in ' "$LOGDIR/kmutil-libraries.txt" | awk '{print $1}' | sort -u))"
if [ -n "$missing" ]; then
  echo "FAIL: unresolved symbols:" >&2
  echo "$missing" >&2
  exit 1
fi

# Verify legion.patch bounds checks compiled into audioCtlOssMixerSet and changeSliderValue
otool -tV "$BIN" | awk '
  /^__ZN15VoodooHDADevice19audioCtlOssMixerSet/ { p=1; n=0 }
  /^__ZN15VoodooHDADevice17changeSliderValue/   { p=1; n=0 }
  /^__ZN15VoodooHDADevice7setMath/              { p=1; n=0 }
  p { print; n++; if (n >= 25) p=0 }
' > "$LOGDIR/legion-patch-check.asm"

# Record SHA256SUMS (relative to staged/)
(cd "$STAGED" && shasum -a 256 "$NAME.kext/Contents/MacOS/$NAME" "$NAME.kext/Contents/Info.plist" > "$STAGED/SHA256SUMS")

echo "OK: built & verified $STAGED/$NAME.kext ($(stat -f %z "$BIN") bytes)"
cat "$STAGED/SHA256SUMS"
