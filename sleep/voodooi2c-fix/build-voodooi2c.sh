#!/bin/bash
set -euo pipefail

# Reproducibly builds patched VoodooI2C.kext (v2.9.1 + S3 wake IRQ/UAF deadlock fix)
# into ./staged/VoodooI2C.kext using Apple CLT + MacKernelSDK + pinned upstream tarballs.
# Read-only with respect to /Volumes/OCBOOT, /Library/, AuxKC, and $HOME/1401-legion-trackpad/.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PATCH_FILE="${SCRIPT_DIR}/patches/voodooi2c-wake-irq-deadlock.patch"
CACHE_DIR="${SCRIPT_DIR}/src-cache"
STAGED_DIR="${SCRIPT_DIR}/staged"
LIVE_OCBOOT_KEXT="${LIVE_OCBOOT_KEXT:-/Volumes/OCBOOT/EFI/OC/Kexts/VoodooI2C.kext}"
LIVE_OCBOOT_HID="${LIVE_OCBOOT_HID:-/Volumes/OCBOOT/EFI/OC/Kexts/VoodooI2CHID.kext}"
LOCAL_RO_CACHE="$HOME/1401-legion-trackpad/local-build/voodoo-src"

# Pinned immutable upstream commits/tags and verified SHA-256 digests
VI2C_COMMIT="e3ac3ed207170c39db88d6a67a76cc9fd3a1895a"   # VoodooI2C v2.9.1
VI2C_SHA256="e4e653b83aca1aa0398a963d3d7b0793c294715d36bc3bbc68d4da1e38be0b47"
VGPIO_COMMIT="fa247b01d4bd581638b7da556a82d6449052d578"  # VoodooGPIO (headers only)
VGPIO_SHA256="fa6f3d6ed02fb666b1aa2d8326389126b54d4d6c33a6bdfa4cc7e3820d242d46"
VINPUT_TAG="1.1.6"                                       # VoodooInput 1.1.6 (headers only; matches live PlugIns)
VINPUT_SHA256="8e58af66259a9aaca8e24ba68ad92997357ea6ef2994ddbdc64b996a8bd9b0c8"
MKSDK_COMMIT="3f750085caa17ec3a7880f11c11bf4f48cd6a164"  # acidanthera/MacKernelSDK
MKSDK_SHA256="8931e622b6d16a7052cb2c2dabe16be06963a34b747f19e6cda2bbe8bc7e2557"

KEXT_NAME="VoodooI2C"
KEXT_ID="com.alexandred.VoodooI2C"
KEXT_VER="2.9.1"
TARGET_MIN="10.11"

if [ ! -f "$PATCH_FILE" ]; then
    echo "error: patch file not found: $PATCH_FILE" >&2
    exit 1
fi

if [ ! -d "${LIVE_OCBOOT_KEXT}/Contents/PlugIns" ]; then
    echo "error: live VoodooI2C.kext PlugIns not found at ${LIVE_OCBOOT_KEXT}/Contents/PlugIns" >&2
    exit 1
fi

fetch_tarball() {
    local url="$1"
    local dest="$2"
    local expected_sha="$3"
    local ro_candidate="$4"

    if [ ! -f "$dest" ] && [ -n "$ro_candidate" ] && [ -f "$ro_candidate" ]; then
        if [ "$(shasum -a 256 "$ro_candidate" | awk '{print $1}')" = "$expected_sha" ]; then
            cp "$ro_candidate" "$dest"
        fi
    fi

    if [ ! -f "$dest" ]; then
        echo "Downloading $url ..."
        curl --noproxy '*' -fsSL -o "$dest" "$url"
    fi

    local actual_sha
    actual_sha="$(shasum -a 256 "$dest" | awk '{print $1}')"
    if [ "$actual_sha" != "$expected_sha" ]; then
        echo "error: SHA-256 mismatch for $dest" >&2
        echo "  expected: $expected_sha" >&2
        echo "  actual:   $actual_sha" >&2
        exit 1
    fi
    echo "Verified $(basename "$dest") ($actual_sha)"
}

mkdir -p "$CACHE_DIR" "$STAGED_DIR"

VI2C_TGZ="${CACHE_DIR}/VoodooI2C-${VI2C_COMMIT}.tar.gz"
VGPIO_TGZ="${CACHE_DIR}/VoodooGPIO-${VGPIO_COMMIT}.tar.gz"
VINPUT_TGZ="${CACHE_DIR}/VoodooInput-${VINPUT_TAG}.tar.gz"
MKSDK_TGZ="${CACHE_DIR}/MacKernelSDK-${MKSDK_COMMIT}.tar.gz"

fetch_tarball "https://codeload.github.com/VoodooI2C/VoodooI2C/tar.gz/${VI2C_COMMIT}" \
    "$VI2C_TGZ" "$VI2C_SHA256" "${LOCAL_RO_CACHE}/VoodooI2C-${VI2C_COMMIT}.tar.gz"
fetch_tarball "https://codeload.github.com/VoodooI2C/VoodooGPIO/tar.gz/${VGPIO_COMMIT}" \
    "$VGPIO_TGZ" "$VGPIO_SHA256" "${LOCAL_RO_CACHE}/VoodooGPIO-${VGPIO_COMMIT}.tar.gz"
fetch_tarball "https://codeload.github.com/acidanthera/VoodooInput/tar.gz/refs/tags/${VINPUT_TAG}" \
    "$VINPUT_TGZ" "$VINPUT_SHA256" ""
fetch_tarball "https://codeload.github.com/acidanthera/MacKernelSDK/tar.gz/${MKSDK_COMMIT}" \
    "$MKSDK_TGZ" "$MKSDK_SHA256" "${LOCAL_RO_CACHE}/MacKernelSDK-${MKSDK_COMMIT}.tar.gz"

WORK_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/voodooi2c-build.XXXXXX")"
trap 'rm -rf "$WORK_ROOT"' EXIT
mkdir -p "${WORK_ROOT}/obj"

tar -xzf "$VI2C_TGZ" -C "$WORK_ROOT"
mv "${WORK_ROOT}"/VoodooI2C-* "${WORK_ROOT}/VoodooI2C"

rm -rf "${WORK_ROOT}/VoodooI2C/Dependencies/VoodooGPIO"
tar -xzf "$VGPIO_TGZ" -C "$WORK_ROOT"
mv "${WORK_ROOT}"/VoodooGPIO-* "${WORK_ROOT}/VoodooI2C/Dependencies/VoodooGPIO"

tar -xzf "$VINPUT_TGZ" -C "$WORK_ROOT"
mv "${WORK_ROOT}"/VoodooInput-* "${WORK_ROOT}/VoodooInput"

tar -xzf "$MKSDK_TGZ" -C "$WORK_ROOT"
mv "${WORK_ROOT}"/MacKernelSDK-* "${WORK_ROOT}/MacKernelSDK"

VI2C_ROOT="${WORK_ROOT}/VoodooI2C"
echo "Applying patch: ${PATCH_FILE}"
patch -p1 --forward -d "$VI2C_ROOT" < "$PATCH_FILE"

cat > "${WORK_ROOT}/kmod_info.c" <<EOF
#include <mach/mach_types.h>
extern kern_return_t _start(kmod_info_t *ki, void *data);
extern kern_return_t _stop(kmod_info_t *ki, void *data);
__attribute__((visibility("default")))
KMOD_EXPLICIT_DECL(${KEXT_ID}, "${KEXT_VER}", _start, _stop)
__private_extern__ kmod_start_func_t *_realmain = 0;
__private_extern__ kmod_stop_func_t *_antimain = 0;
__private_extern__ int _kext_apple_cc = __APPLE_CC__;
EOF

SDK="$(xcrun --sdk macosx --show-sdk-path)"
RES="$(clang -print-resource-dir)"
MKSDK_HDR="${WORK_ROOT}/MacKernelSDK/Headers"
KERNEL_HDR="${SDK}/System/Library/Frameworks/Kernel.framework/Headers"
VINPUT_HDR="${WORK_ROOT}/VoodooInput/VoodooInput"

# Keep default visibility (matching stock VoodooI2C.xcodeproj GCC_SYMBOLS_PRIVATE_EXTERN=NO)
# so all 308 symbols expected by satellites (VoodooI2CHID, LegionI2CArrowLake) remain exported.
COMMON_FLAGS=(
    -arch x86_64
    "-mmacosx-version-min=${TARGET_MIN}"
    -mkernel
    -mno-red-zone
    -nostdinc
    -fno-builtin
    -fno-common
    -fno-stack-protector
    -DKERNEL
    -DKERNEL_PRIVATE
    -DDRIVER_PRIVATE
    -DAPPLE
    -DNeXT
    -isystem "${RES}/include"
    -I"${MKSDK_HDR}"
    -I"${KERNEL_HDR}"
    -I"${VINPUT_HDR}"
    -I"${VI2C_ROOT}/Dependencies"
    -I"${VI2C_ROOT}/Dependencies/VoodooGPIO/VoodooGPIO"
    -I"${VI2C_ROOT}/Dependencies/VoodooI2CACPIResourcesParser"
    -I"${VI2C_ROOT}/Dependencies/VoodooI2CServices/VoodooI2CServices"
    -I"${VI2C_ROOT}/Multitouch Support"
    -I"${VI2C_ROOT}/VoodooI2C/VoodooI2C"
    -O2
    -g0
    -Wall
    -Werror=return-type
    -Werror=uninitialized
    -Wno-deprecated-declarations
    -Wno-inconsistent-missing-override
    -Wno-unused-parameter
    -Wno-sign-conversion
    -Wno-implicit-int-conversion
    -Wno-macro-redefined
    -Wno-non-c-typedef-for-linkage
    -Wno-shadow
)

CXX_FLAGS=(
    "${COMMON_FLAGS[@]}"
    -fapple-kext
    -std=gnu++14
    -nostdinc++
    -fno-exceptions
    -fno-rtti
    -fno-use-cxa-atexit
    -fno-register-global-dtors-with-atexit
)

# Exact 14 translation units from VoodooI2C.xcodeproj PBXSourcesBuildPhase
SRCS=(
    "Dependencies/helpers.cpp"
    "Dependencies/VoodooI2CACPIResourcesParser/VoodooI2CACPIResourcesParser.cpp"
    "Multitouch Support/VoodooI2CDigitiserStylus.cpp"
    "Multitouch Support/VoodooI2CDigitiserTransducer.cpp"
    "Multitouch Support/VoodooI2CMultitouchEngine.cpp"
    "Multitouch Support/VoodooI2CMultitouchInterface.cpp"
    "Multitouch Support/Native/VoodooI2CNativeEngine.cpp"
    "VoodooI2C/VoodooI2C/VoodooI2CController/VoodooI2CACPIController.cpp"
    "VoodooI2C/VoodooI2C/VoodooI2CController/VoodooI2CController.cpp"
    "VoodooI2C/VoodooI2C/VoodooI2CController/VoodooI2CControllerDriver.cpp"
    "VoodooI2C/VoodooI2C/VoodooI2CController/VoodooI2CControllerNub.cpp"
    "VoodooI2C/VoodooI2C/VoodooI2CController/VoodooI2CPCIController.cpp"
    "VoodooI2C/VoodooI2C/VoodooI2CController/VoodooI2CPCILakeController.cpp"
    "VoodooI2C/VoodooI2C/VoodooI2CDevice/VoodooI2CDeviceNub.cpp"
)

OBJS=()
echo "Compiling ${#SRCS[@]} C++ units + kmod_info.c ..."
for rel in "${SRCS[@]}"; do
    base="$(basename "${rel%.cpp}")"
    obj="${WORK_ROOT}/obj/${base}.o"
    clang++ "${CXX_FLAGS[@]}" -c "${VI2C_ROOT}/${rel}" -o "$obj"
    OBJS+=("$obj")
done

clang "${COMMON_FLAGS[@]}" -std=gnu11 -c "${WORK_ROOT}/kmod_info.c" -o "${WORK_ROOT}/obj/kmod_info.o"
OBJS+=("${WORK_ROOT}/obj/kmod_info.o")

KEXT_OUT="${STAGED_DIR}/${KEXT_NAME}.kext"
rm -rf "$KEXT_OUT"
mkdir -p "${KEXT_OUT}/Contents/MacOS" "${KEXT_OUT}/Contents/PlugIns"

BIN_TMP="${WORK_ROOT}/obj/${KEXT_NAME}"
clang++ -arch x86_64 "-mmacosx-version-min=${TARGET_MIN}" -nostdlib \
    -Xlinker -kext -Xlinker -export_dynamic \
    "${OBJS[@]}" \
    -L"${SDK}/usr/lib" -lkmodc++ -lkmod "${RES}/lib/darwin/libclang_rt.cc_kext.a" \
    -o "$BIN_TMP"

# Ad-hoc sign the standalone Mach-O binary before placing into the bundle (embedded LC_CODE_SIGNATURE,
# matching bundled VoodooGPIO/VoodooI2CServices/VoodooInput) so PlugIns remain 100% byte-identical.
codesign --force --sign - --identifier "${KEXT_ID}" --timestamp=none "$BIN_TMP"
codesign --verify --strict "$BIN_TMP"

BIN="${KEXT_OUT}/Contents/MacOS/${KEXT_NAME}"
mv "$BIN_TMP" "$BIN"

# Expand Info.plist from upstream 2.9.1 source and verify zero unexpanded macros
python3 - "${VI2C_ROOT}/VoodooI2C/VoodooI2C/Info.plist" "${KEXT_OUT}/Contents/Info.plist" \
    "$KEXT_NAME" "$KEXT_ID" "$KEXT_VER" "$TARGET_MIN" <<'PY'
import plistlib, sys
src, dst, name, bid, ver, min_os = sys.argv[1:]
with open(src, "r", encoding="utf-8") as fh:
    text = fh.read()
repls = {
    "$(DEVELOPMENT_LANGUAGE)": "en",
    "$(EXECUTABLE_NAME)": name,
    "$(PRODUCT_BUNDLE_IDENTIFIER)": bid,
    "$(PRODUCT_NAME)": name,
    "$(MARKETING_VERSION)": ver,
    "$(CURRENT_PROJECT_VERSION)": ver,
    "$(MODULE_VERSION)": ver,
    "$(MACOSX_DEPLOYMENT_TARGET)": min_os,
}
for k, v in repls.items():
    text = text.replace(k, v)
if "$(" in text or "${" in text:
    raise SystemExit("error: unexpanded placeholder left in Info.plist")
data = plistlib.loads(text.encode("utf-8"))
data["CFBundleSupportedPlatforms"] = ["MacOSX"]
data["LSMinimumSystemVersion"] = min_os
with open(dst, "wb") as fh:
    fh.write(plistlib.dumps(data, fmt=plistlib.FMT_XML, sort_keys=False))
PY
plutil -lint "${KEXT_OUT}/Contents/Info.plist" >/dev/null

# Copy PlugIns byte-identical from live OCBOOT (read-only) without copying Finder metadata
COPYFILE_DISABLE=1 cp -pR "${LIVE_OCBOOT_KEXT}/Contents/PlugIns/." "${KEXT_OUT}/Contents/PlugIns/"
find "$KEXT_OUT" -name '._*' -delete 2>/dev/null || true

# Verify embedded ad-hoc Mach-O signature metadata
codesign -dv "$BIN" 2>&1 | grep -q "Identifier=${KEXT_ID}" || { echo "error: unexpected codesign identifier" >&2; exit 1; }

echo "=== Verification Gates ==="

# Gate 1: Mach-O format and _kmod_info
otool -hv "$BIN" | grep -q KEXTBUNDLE || { echo "error: not MH_KEXT_BUNDLE" >&2; exit 1; }
nm "$BIN" | grep -q ' _kmod_info$' || { echo "error: missing _kmod_info" >&2; exit 1; }

# Gate 2: Zero ___x86_return_thunk and zero forbidden C++ runtime symbols
nm -u "$BIN" | sort -u > "${WORK_ROOT}/undefined.txt"
if grep -q '___x86_return_thunk' "${WORK_ROOT}/undefined.txt"; then
    echo "error: forbidden ___x86_return_thunk reference found" >&2
    exit 1
fi
if grep -E '^_{2,3}(cxa_|Unwind|gxx_)|^__ZTV.*__cxxabiv' "${WORK_ROOT}/undefined.txt"; then
    echo "error: forbidden C++ runtime symbol referenced" >&2
    exit 1
fi
echo "Gate 1-2 OK: MH_KEXT_BUNDLE x86_64, _kmod_info present, 0 ___x86_return_thunk, $(wc -l < "${WORK_ROOT}/undefined.txt" | tr -d ' ') undefined symbols"

# Gate 3: Exported symbol parity against live VoodooI2C.kext 2.9.1
LIVE_BIN="${LIVE_OCBOOT_KEXT}/Contents/MacOS/VoodooI2C"
if [ -f "$LIVE_BIN" ]; then
    nm -gU "$LIVE_BIN" | awk '{print $3}' | sort -u > "${WORK_ROOT}/live_exports.txt"
    nm -gU "$BIN" | awk '{print $3}' | sort -u > "${WORK_ROOT}/staged_exports.txt"
    comm -23 "${WORK_ROOT}/live_exports.txt" "${WORK_ROOT}/staged_exports.txt" > "${WORK_ROOT}/missing_exports.txt"
    if [ -s "${WORK_ROOT}/missing_exports.txt" ]; then
        echo "error: missing exported symbols compared to live VoodooI2C.kext:" >&2
        cat "${WORK_ROOT}/missing_exports.txt" >&2
        exit 1
    fi
    echo "Gate 3 OK: exported symbols $(wc -l < "${WORK_ROOT}/staged_exports.txt" | tr -d ' ')/$(wc -l < "${WORK_ROOT}/live_exports.txt" | tr -d ' ') (0 missing vs live 2.9.1)"
fi

# Gate 4: kmutil libraries resolution against Apple KPI + PlugIns
kmutil libraries -p "$KEXT_OUT" --undef-symbols > "${WORK_ROOT}/libraries.txt" 2> "${WORK_ROOT}/libraries.err" || true
grep ' in ' "${WORK_ROOT}/libraries.txt" | awk '{print $1}' | sort -u > "${WORK_ROOT}/resolved_apple.txt" || true
comm -23 "${WORK_ROOT}/undefined.txt" "${WORK_ROOT}/resolved_apple.txt" > "${WORK_ROOT}/non_apple_undef.txt"

# Collect symbols exported by bundled PlugIns (VoodooGPIO, VoodooI2CServices)
: > "${WORK_ROOT}/plugin_exports.txt"
for plug_bin in \
    "${KEXT_OUT}/Contents/PlugIns/VoodooGPIO.kext/Contents/MacOS/VoodooGPIO" \
    "${KEXT_OUT}/Contents/PlugIns/VoodooI2CServices.kext/Contents/MacOS/VoodooI2CServices"; do
    if [ -f "$plug_bin" ]; then
        nm -gU "$plug_bin" | awk '{print $3}' >> "${WORK_ROOT}/plugin_exports.txt"
    fi
done
sort -u -o "${WORK_ROOT}/plugin_exports.txt" "${WORK_ROOT}/plugin_exports.txt"
comm -23 "${WORK_ROOT}/non_apple_undef.txt" "${WORK_ROOT}/plugin_exports.txt" > "${WORK_ROOT}/unresolved.txt"
if [ -s "${WORK_ROOT}/unresolved.txt" ]; then
    echo "error: unresolved undefined symbols in staged VoodooI2C.kext:" >&2
    cat "${WORK_ROOT}/unresolved.txt" >&2
    exit 1
fi
echo "Gate 4 OK: 0 unresolved symbols via kmutil libraries + bundled PlugIns"

# Gate 5: Verify live VoodooI2CHID.kext non-KPI imports all resolve against staged VoodooI2C.kext
if [ -f "${LIVE_OCBOOT_HID}/Contents/MacOS/VoodooI2CHID" ]; then
    nm -u "${LIVE_OCBOOT_HID}/Contents/MacOS/VoodooI2CHID" | grep 'VoodooI2C' | sort -u > "${WORK_ROOT}/hid_imports.txt" || true
    comm -23 "${WORK_ROOT}/hid_imports.txt" "${WORK_ROOT}/staged_exports.txt" > "${WORK_ROOT}/hid_missing.txt"
    if [ -s "${WORK_ROOT}/hid_missing.txt" ]; then
        echo "error: live VoodooI2CHID.kext imports missing from staged VoodooI2C.kext:" >&2
        cat "${WORK_ROOT}/hid_missing.txt" >&2
        exit 1
    fi
    echo "Gate 5 OK: all $(wc -l < "${WORK_ROOT}/hid_imports.txt" | tr -d ' ') live VoodooI2CHID.kext VoodooI2C imports satisfied"
fi

# Gate 6: Verify PlugIns are 100% byte-identical to live OCBOOT PlugIns
python3 - "${LIVE_OCBOOT_KEXT}/Contents/PlugIns" "${KEXT_OUT}/Contents/PlugIns" <<'PY'
import hashlib, os, sys
src_root, dst_root = sys.argv[1:]
def tree_hashes(root):
    res = {}
    for dp, _, fns in os.walk(root):
        for fn in fns:
            if fn.startswith("._"):
                continue
            p = os.path.join(dp, fn)
            rel = os.path.relpath(p, root)
            h = hashlib.sha256()
            with open(p, "rb") as fh:
                for chunk in iter(lambda: fh.read(65536), b""):
                    h.update(chunk)
            res[rel] = h.hexdigest()
    return res
s = tree_hashes(src_root)
d = tree_hashes(dst_root)
if s != d:
    raise SystemExit(f"error: PlugIns mismatch vs live OCBOOT: diff keys={set(s) ^ set(d)}")
print(f"Gate 6 OK: all {len(d)} PlugIns files byte-identical to live OCBOOT")
PY

# Generate staged/SHA256SUMS relative to staged/
(
    cd "$STAGED_DIR"
    find "${KEXT_NAME}.kext" -type f | LC_ALL=C sort | while IFS= read -r relpath; do
        shasum -a 256 "$relpath"
    done
) > "${STAGED_DIR}/SHA256SUMS"

# Verify staged/SHA256SUMS immediately
(cd "$STAGED_DIR" && shasum -a 256 -c SHA256SUMS >/dev/null)

echo "=== Build Complete ==="
echo "Staged bundle : ${KEXT_OUT}"
echo "SHA256SUMS    : ${STAGED_DIR}/SHA256SUMS ($(wc -l < "${STAGED_DIR}/SHA256SUMS" | tr -d ' ') files)"
echo "Binary SHA-256: $(shasum -a 256 "$BIN" | awk '{print $1}')"
echo "Binary LC_UUID: $(otool -l "$BIN" | awk '/cmd LC_UUID/{f=1} f&&/uuid/{print $2; exit}')"
