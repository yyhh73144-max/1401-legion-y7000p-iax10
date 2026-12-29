#!/bin/bash
set -euo pipefail

# 从固定提交源码 + MacKernelSDK + VoodooI2C 2.9.1 头文件编译 ABI 兼容的 VoodooI2CHID.kext。
# 仅输出到已 gitignore 的 local-build/out/VoodooI2CHID.kext，绝不修改 EFI / /Library/Extensions / AuxKC。

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PATCH_FILE="$SCRIPT_DIR/voodooi2chid-elan06fa.patch"
WORK_ROOT="$REPO_ROOT/local-build/voodoo-build"
CACHE_DIR="$REPO_ROOT/local-build/voodoo-src"
OUT_DIR="$REPO_ROOT/local-build/out"

# 固定上游不可变提交与 tarball SHA-256
VI2C_COMMIT="e3ac3ed207170c39db88d6a67a76cc9fd3a1895a"   # VoodooI2C v2.9.1 (仅用头文件以匹配已安装二进制 ABI)
VI2C_SHA256="e4e653b83aca1aa0398a963d3d7b0793c294715d36bc3bbc68d4da1e38be0b47"
VHID_COMMIT="d3d80aa0d6b92bf776746258c5b1e7eafdf32bfb"   # VoodooI2CHID HEAD (含 latency/surface/button switch)
VHID_SHA256="417b35e90c1f2e6ad1005f0c721ad5de073308f595f0eb8ffbdaae10fc76293e"
VGPIO_COMMIT="fa247b01d4bd581638b7da556a82d6449052d578"  # VoodooGPIO (仅用于 VoodooI2CDeviceNub.hpp 前置头文件)
VGPIO_SHA256="fa6f3d6ed02fb666b1aa2d8326389126b54d4d6c33a6bdfa4cc7e3820d242d46"
MKSDK_COMMIT="3f750085caa17ec3a7880f11c11bf4f48cd6a164"  # acidanthera/MacKernelSDK
MKSDK_SHA256="8931e622b6d16a7052cb2c2dabe16be06963a34b747f19e6cda2bbe8bc7e2557"

KEXT_NAME="VoodooI2CHID"
KEXT_ID="com.alexandred.VoodooI2CHID"
KEXT_SHORT_VER="1.0"
KEXT_VER="2"
TARGET_MIN="13.0"

fetch_tarball() {
    local url="$1"
    local dest="$2"
    local expected_sha="$3"
    if [ ! -f "$dest" ]; then
        echo "Downloading $url ..."
        curl --noproxy '*' -fsSL -o "$dest" "$url"
    fi
    local actual_sha
    actual_sha="$(shasum -a 256 "$dest" | awk '{print $1}')"
    if [ "$expected_sha" != "PIN_ON_FIRST_RUN" ] && [ "$actual_sha" != "$expected_sha" ]; then
        echo "error: SHA-256 mismatch for $dest" >&2
        echo "  expected: $expected_sha" >&2
        echo "  actual:   $actual_sha" >&2
        exit 1
    fi
    echo "Verified $dest ($actual_sha)"
}

mkdir -p "$CACHE_DIR" "$OUT_DIR"

VI2C_TGZ="$CACHE_DIR/VoodooI2C-${VI2C_COMMIT}.tar.gz"
VHID_TGZ="$CACHE_DIR/VoodooI2CHID-${VHID_COMMIT}.tar.gz"
VGPIO_TGZ="$CACHE_DIR/VoodooGPIO-${VGPIO_COMMIT}.tar.gz"
MKSDK_TGZ="$CACHE_DIR/MacKernelSDK-${MKSDK_COMMIT}.tar.gz"

# 复用已下载且 commit 匹配的缓存 tarball（若不存在则下载并校验）
if [ ! -f "$VHID_TGZ" ] && [ -f "$CACHE_DIR/VoodooI2CHID-master.tar.gz" ]; then
    if [ "$(shasum -a 256 "$CACHE_DIR/VoodooI2CHID-master.tar.gz" | awk '{print $1}')" = "$VHID_SHA256" ]; then
        cp "$CACHE_DIR/VoodooI2CHID-master.tar.gz" "$VHID_TGZ"
    fi
fi
if [ ! -f "$VGPIO_TGZ" ] && [ -f "$CACHE_DIR/VoodooGPIO-check.tar.gz" ]; then
    if [ "$(shasum -a 256 "$CACHE_DIR/VoodooGPIO-check.tar.gz" | awk '{print $1}')" = "$VGPIO_SHA256" ]; then
        cp "$CACHE_DIR/VoodooGPIO-check.tar.gz" "$VGPIO_TGZ"
    fi
fi
if [ ! -f "$MKSDK_TGZ" ] && [ -f "$CACHE_DIR/MacKernelSDK.tar.gz" ]; then
    if [ "$(shasum -a 256 "$CACHE_DIR/MacKernelSDK.tar.gz" | awk '{print $1}')" = "$MKSDK_SHA256" ]; then
        cp "$CACHE_DIR/MacKernelSDK.tar.gz" "$MKSDK_TGZ"
    fi
fi

fetch_tarball "https://codeload.github.com/VoodooI2C/VoodooI2C/tar.gz/${VI2C_COMMIT}" "$VI2C_TGZ" "$VI2C_SHA256"
fetch_tarball "https://codeload.github.com/VoodooI2C/VoodooI2CHID/tar.gz/${VHID_COMMIT}" "$VHID_TGZ" "$VHID_SHA256"
fetch_tarball "https://codeload.github.com/VoodooI2C/VoodooGPIO/tar.gz/${VGPIO_COMMIT}" "$VGPIO_TGZ" "$VGPIO_SHA256"
fetch_tarball "https://codeload.github.com/acidanthera/MacKernelSDK/tar.gz/${MKSDK_COMMIT}" "$MKSDK_TGZ" "$MKSDK_SHA256"

rm -rf "$WORK_ROOT"
mkdir -p "$WORK_ROOT/obj"

tar -xzf "$VI2C_TGZ" -C "$WORK_ROOT"
mv "$WORK_ROOT"/VoodooI2C-* "$WORK_ROOT/VoodooI2C"

rm -rf "$WORK_ROOT/VoodooI2C/Dependencies/VoodooGPIO"
tar -xzf "$VGPIO_TGZ" -C "$WORK_ROOT"
mv "$WORK_ROOT"/VoodooGPIO-* "$WORK_ROOT/VoodooI2C/Dependencies/VoodooGPIO"

tar -xzf "$MKSDK_TGZ" -C "$WORK_ROOT"
mv "$WORK_ROOT"/MacKernelSDK-* "$WORK_ROOT/MacKernelSDK"

rm -rf "$WORK_ROOT/VoodooI2C/VoodooI2C Satellites/VoodooI2CHID"
tar -xzf "$VHID_TGZ" -C "$WORK_ROOT"
mv "$WORK_ROOT"/VoodooI2CHID-* "$WORK_ROOT/VoodooI2C/VoodooI2C Satellites/VoodooI2CHID"

HID_ROOT="$WORK_ROOT/VoodooI2C/VoodooI2C Satellites/VoodooI2CHID"
patch -p1 -d "$HID_ROOT" < "$PATCH_FILE"

# 生成最小 kmod_info.c（无 Xcode 模板时由 CLT 独立编译）
cat > "$WORK_ROOT/kmod_info.c" <<EOF
#include <mach/mach_types.h>
extern kern_return_t _start(kmod_info_t *ki, void *data);
extern kern_return_t _stop(kmod_info_t *ki, void *data);
__attribute__((visibility("default")))
KMOD_EXPLICIT_DECL(${KEXT_ID}, "${KEXT_SHORT_VER}", _start, _stop)
__private_extern__ kmod_start_func_t *_realmain = 0;
__private_extern__ kmod_stop_func_t *_antimain = 0;
__private_extern__ int _kext_apple_cc = __APPLE_CC__;
EOF

SDK="$(xcrun --sdk macosx --show-sdk-path)"
RES="$(clang -print-resource-dir)"
MKSDK_HDR="$WORK_ROOT/MacKernelSDK/Headers"
KERNEL_HDR="$SDK/System/Library/Frameworks/Kernel.framework/Headers"

COMMON_FLAGS=(
    -arch x86_64
    "-mmacosx-version-min=${TARGET_MIN}"
    -mkernel
    -nostdinc
    -fno-builtin
    -fno-common
    -fno-stack-protector
    -DKERNEL
    -DKERNEL_PRIVATE
    -DDRIVER_PRIVATE
    -DAPPLE
    -DNeXT
    -D__MAC_OS_X_VERSION_MIN_REQUIRED=130000
    -isystem "$RES/include"
    -I"$MKSDK_HDR"
    -I"$KERNEL_HDR"
    -I"$HID_ROOT/VoodooI2CHID"
    -O2
    -g0
    -Wno-deprecated-declarations
    -Wno-inconsistent-missing-override
    -Wno-unused-parameter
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
    -fvisibility=hidden
    -fvisibility-inlines-hidden
)

SRCS=(
    "VoodooI2CHID/VoodooI2CHIDDevice.cpp"
    "VoodooI2CHID/VoodooI2CHIDTransducerWrapper.cpp"
    "VoodooI2CHID/VoodooI2CMultitouchHIDEventDriver.cpp"
    "VoodooI2CHID/VoodooI2CPrecisionTouchpadHIDEventDriver.cpp"
    "VoodooI2CHID/VoodooI2CStylusHIDEventDriver.cpp"
    "VoodooI2CHID/VoodooI2CTouchscreenHIDEventDriver.cpp"
    "VoodooI2CHID/Overrides/VoodooI2CHIDDeviceOverride.cpp"
    "VoodooI2CHID/Overrides/VoodooI2CHIDSYNA3602Device.cpp"
    "VoodooI2CHID/Sensors/VoodooI2CAccelerometerSensor.cpp"
    "VoodooI2CHID/Sensors/VoodooI2CDeviceOrientationSensor.cpp"
    "VoodooI2CHID/Sensors/VoodooI2CSensor.cpp"
    "VoodooI2CHID/Sensors/VoodooI2CSensorHubEnabler.cpp"
    "VoodooI2CHID/Sensors/VoodooI2CSensorHubEventDriver.cpp"
)

OBJS=()
for rel in "${SRCS[@]}"; do
    base="$(basename "${rel%.cpp}")"
    obj="$WORK_ROOT/obj/${base}.o"
    clang++ "${CXX_FLAGS[@]}" -c "$HID_ROOT/$rel" -o "$obj"
    OBJS+=("$obj")
done

clang "${COMMON_FLAGS[@]}" -std=gnu11 -c "$WORK_ROOT/kmod_info.c" -o "$WORK_ROOT/obj/kmod_info.o"
OBJS+=("$WORK_ROOT/obj/kmod_info.o")

KEXT_OUT="$OUT_DIR/${KEXT_NAME}.kext"
rm -rf "$KEXT_OUT"
mkdir -p "$KEXT_OUT/Contents/MacOS"

BIN="$KEXT_OUT/Contents/MacOS/$KEXT_NAME"
clang++ -arch x86_64 "-mmacosx-version-min=${TARGET_MIN}" -nostdlib -Xlinker -kext -Xlinker -export_dynamic \
    "${OBJS[@]}" -L"$SDK/usr/lib" -lkmodc++ -lkmod "$RES/lib/darwin/libclang_rt.cc_kext.a" \
    -o "$BIN"

# 展开 Info.plist 变量并验证无残留宏
python3 - "$HID_ROOT/VoodooI2CHID/Info.plist" "$KEXT_OUT/Contents/Info.plist" "$KEXT_NAME" "$KEXT_ID" "$KEXT_SHORT_VER" "$KEXT_VER" <<'PY'
import plistlib, sys
src, dst, name, bid, short_ver, ver = sys.argv[1:]
with open(src, "r", encoding="utf-8") as fh:
    text = fh.read()
text = (
    text.replace("$(EXECUTABLE_NAME)", name)
        .replace("$(PRODUCT_NAME)", name)
        .replace("$(PRODUCT_BUNDLE_IDENTIFIER)", bid)
)
if "$(" in text or "${" in text:
    raise SystemExit("error: unexpanded placeholder left in Info.plist")
data = plistlib.loads(text.encode("utf-8"))
data["CFBundleShortVersionString"] = short_ver
data["CFBundleVersion"] = ver
with open(dst, "wb") as fh:
    fh.write(plistlib.dumps(data, fmt=plistlib.FMT_XML, sort_keys=False))
PY
plutil -lint "$KEXT_OUT/Contents/Info.plist" >/dev/null

# adhoc 签名并严格校验
codesign --force --sign - --timestamp=none "$KEXT_OUT"
codesign --verify --deep --strict "$KEXT_OUT"

# 离线 ABI 与符号校验
otool -hv "$BIN" | grep -q KEXTBUNDLE || { echo "error: not MH_KEXT_BUNDLE" >&2; exit 1; }
nm "$BIN" | grep -q ' _kmod_info$' || { echo "error: missing _kmod_info" >&2; exit 1; }
nm -u "$BIN" | sort -u > "$WORK_ROOT/undefined.txt"
echo "Undefined symbols total: $(wc -l < "$WORK_ROOT/undefined.txt" | tr -d ' ')"

if grep -E '^_{2,3}(cxa_|Unwind|gxx_)|^__ZTV.*__cxxabiv' "$WORK_ROOT/undefined.txt"; then
    echo "error: forbidden C++ runtime symbol referenced" >&2
    exit 1
fi

# 用 kmutil libraries 核对 Apple KPI；剩余非 Apple 符号必须全部由本地 VoodooI2C.kext 2.9.1 导出
# （且不应比已加载原版 VoodooI2CHID 1.0 多出任何未解析的 _RESERVED* 槽位）。
VI2C_BIN="$REPO_ROOT/diagnostics/VoodooI2C.kext/Contents/MacOS/VoodooI2C"
STOCK_HID_BIN="$REPO_ROOT/diagnostics/VoodooI2CHID.kext/Contents/MacOS/VoodooI2CHID"
kmutil libraries -p "$KEXT_OUT" --undef-symbols > "$WORK_ROOT/libraries.txt" 2> "$WORK_ROOT/libraries.err" || true
grep ' in ' "$WORK_ROOT/libraries.txt" | awk '{print $1}' | sort -u > "$WORK_ROOT/resolved_apple.txt" || true
comm -23 "$WORK_ROOT/undefined.txt" "$WORK_ROOT/resolved_apple.txt" > "$WORK_ROOT/non_apple_undef.txt"

if [ -f "$VI2C_BIN" ]; then
    nm -gU "$VI2C_BIN" | awk '{print $3}' | sort -u > "$WORK_ROOT/vi2c_exports.txt"
    comm -23 "$WORK_ROOT/non_apple_undef.txt" "$WORK_ROOT/vi2c_exports.txt" > "$WORK_ROOT/unresolved.txt"
    if [ -f "$STOCK_HID_BIN" ]; then
        nm -u "$STOCK_HID_BIN" | sort -u > "$WORK_ROOT/stock_undef.txt"
        comm -23 "$WORK_ROOT/unresolved.txt" "$WORK_ROOT/stock_undef.txt" > "$WORK_ROOT/new_unresolved.txt"
        if [ -s "$WORK_ROOT/new_unresolved.txt" ]; then
            echo "error: new unresolved symbols not present in stock VoodooI2CHID 1.0:" >&2
            cat "$WORK_ROOT/new_unresolved.txt" >&2
            exit 1
        fi
        RESERVED_MATCH="$(wc -l < "$WORK_ROOT/unresolved.txt" | tr -d ' ')"
        echo "Symbol check: OK (all non-KPI symbols exported by VoodooI2C 2.9.1; ${RESERVED_MATCH} _RESERVED* slots identical to stock 1.0)"
    elif [ -s "$WORK_ROOT/unresolved.txt" ]; then
        echo "error: unresolved symbols against system KPI + VoodooI2C 2.9.1:" >&2
        cat "$WORK_ROOT/unresolved.txt" >&2
        exit 1
    else
        echo "Symbol check: OK (all $(wc -l < "$WORK_ROOT/non_apple_undef.txt" | tr -d ' ') non-KPI symbols exported by VoodooI2C 2.9.1)"
    fi
else
    echo "warning: $VI2C_BIN missing; non-KPI symbols listed in $WORK_ROOT/non_apple_undef.txt"
fi

echo "Built: $KEXT_OUT"
echo "Binary SHA-256: $(shasum -a 256 "$BIN" | awk '{print $1}')"
echo "LC_UUID: $(otool -l "$BIN" | awk '/cmd LC_UUID/{f=1} f&&/uuid/{print $2; exit}')"
