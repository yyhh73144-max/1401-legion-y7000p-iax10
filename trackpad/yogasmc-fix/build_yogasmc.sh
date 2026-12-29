#!/usr/bin/env bash
set -euo pipefail

# 使用 macOS Command Line Tools + MacKernelSDK + Lilu/VirtualSMC 头文件从源码构建
# 已应用 ideavpc-fnf10.patch 的 YogaSMC.kext（x86_64 Release），不安装、不使用 sudo。

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_ROOT="${1:-${PROJECT_ROOT}/local-build}"
DL_DIR="${BUILD_ROOT}/downloads"
SRC_DIR="${BUILD_ROOT}/src"
WORK_DIR="${BUILD_ROOT}/work-yogasmc"
OBJ_DIR="${BUILD_ROOT}/obj-yogasmc"
OUT_DIR="${BUILD_ROOT}/out"
PATCH_FILE="${SCRIPT_DIR}/ideavpc-fnf10.patch"

YOGASMC_COMMIT="0a7a35e1d9aa816137a2d8d5c3ab92a2c6a52121" # tag 1.5.3
YOGASMC_SHA256="56e16db35d010af094710138e706b1a6f190e072d7b52c7484968bd1416ca766"
MACKSDK_COMMIT="3f750085caa17ec3a7880f11c11bf4f48cd6a164"
MACKSDK_SHA256="8931e622b6d16a7052cb2c2dabe16be06963a34b747f19e6cda2bbe8bc7e2557"
LILU_COMMIT="dc01cb583295ceded4f42a6310a15e3abac1c025" # tag 1.7.1
LILU_SHA256="f375341cccd7fce5bde49c5349d4c200214988a4e91666bf2319cf58db821d17"
VSMC_COMMIT="dbd1ae1ee5adc7f2debd9311bf28ca2902d1bfcc" # tag 1.3.7
VSMC_SHA256="930c26200dfcd7d8dfde83c69babe4e272990bcc8df560f5880c5a6965c72640"

KEXT_NAME="YogaSMC"
KEXT_ID="org.zhen.YogaSMC"
KEXT_VERSION="1.5.3"
MIN_MACOS="10.9"

ensure_tarball() {
  local name="$1" url="$2" expected_sha="$3" extracted_dir="$4"
  local tgz="${DL_DIR}/${name}.tar.gz"
  mkdir -p "${DL_DIR}" "${SRC_DIR}"
  if [[ ! -f "${tgz}" ]]; then
    echo "下载 ${name} ..."
    curl --noproxy '*' -fSL --max-time 90 "${url}" -o "${tgz}"
  fi
  local actual_sha
  actual_sha="$(shasum -a 256 "${tgz}" | awk '{print $1}')"
  if [[ "${actual_sha}" != "${expected_sha}" ]]; then
    echo "错误: ${name} SHA-256 不匹配 (actual=${actual_sha}, expected=${expected_sha})" >&2
    exit 1
  fi
  if [[ ! -d "${SRC_DIR}/${extracted_dir}" ]]; then
    tar -xzf "${tgz}" -C "${SRC_DIR}"
  fi
}

ensure_tarball "YogaSMC-1.5.3" \
  "https://codeload.github.com/zhen-zen/YogaSMC/tar.gz/${YOGASMC_COMMIT}" \
  "${YOGASMC_SHA256}" "YogaSMC-${YOGASMC_COMMIT}"
ensure_tarball "MacKernelSDK-3f750085" \
  "https://codeload.github.com/acidanthera/MacKernelSDK/tar.gz/${MACKSDK_COMMIT}" \
  "${MACKSDK_SHA256}" "MacKernelSDK-${MACKSDK_COMMIT}"
ensure_tarball "Lilu-1.7.1" \
  "https://codeload.github.com/acidanthera/Lilu/tar.gz/${LILU_COMMIT}" \
  "${LILU_SHA256}" "Lilu-${LILU_COMMIT}"
ensure_tarball "VirtualSMC-1.3.7" \
  "https://codeload.github.com/acidanthera/VirtualSMC/tar.gz/${VSMC_COMMIT}" \
  "${VSMC_SHA256}" "VirtualSMC-${VSMC_COMMIT}"

YOGA_SRC="${SRC_DIR}/YogaSMC-${YOGASMC_COMMIT}"
MACKSDK="${SRC_DIR}/MacKernelSDK-${MACKSDK_COMMIT}"
LILU_INC="${SRC_DIR}/Lilu-${LILU_COMMIT}/Lilu"
VSMC_INC="${SRC_DIR}/VirtualSMC-${VSMC_COMMIT}"

rm -rf "${WORK_DIR}" "${OBJ_DIR}" "${OUT_DIR}/${KEXT_NAME}.kext"
mkdir -p "${WORK_DIR}" "${OBJ_DIR}" "${OUT_DIR}/${KEXT_NAME}.kext/Contents/MacOS"

cp -R "${YOGA_SRC}/YogaSMC" "${WORK_DIR}/YogaSMC"
(cd "${WORK_DIR}" && patch -p1 < "${PATCH_FILE}")

SDK="$(xcrun --sdk macosx --show-sdk-path)"
RES="$(clang -print-resource-dir)"
echo "使用 SDK: ${SDK}"

# 与 YogaSMC.xcodeproj Release 阶段一致的 18 个源文件
SRCS=(
  "YogaSMC/YogaVPC/DYVPC.cpp"
  "YogaSMC/YogaVPC/IdeaVPC.cpp"
  "YogaSMC/YogaVPC/ThinkVPC.cpp"
  "YogaSMC/YogaSMC/IdeaSMC.cpp"
  "YogaSMC/YogaWMI.cpp"
  "YogaSMC/YogaVPC/YogaHIDD.cpp"
  "YogaSMC/YogaWMI/DYWMI.cpp"
  "YogaSMC/KeyImplementations.cpp"
  "YogaSMC/YogaSMCUserClient.cpp"
  "YogaSMC/YogaWMI/IdeaWMI.cpp"
  "YogaSMC/YogaSMC/ThinkSMC.cpp"
  "YogaSMC/YogaBaseService.cpp"
  "YogaSMC/YogaSMC/DYSMC.cpp"
  "YogaSMC/bmfdec.c"
  "YogaSMC/WMI.cpp"
  "YogaSMC/YogaVPC.cpp"
  "YogaSMC/bmfparser.cpp"
  "YogaSMC/YogaSMC.cpp"
)

COMMON_FLAGS=(
  -arch x86_64
  -mmacosx-version-min="${MIN_MACOS}"
  -mkernel
  -nostdinc
  -fno-builtin
  -fno-common
  -fno-stack-protector
  -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT
  -DMODULE_VERSION="${KEXT_VERSION}"
  -DPRODUCT_NAME="${KEXT_NAME}"
  -isystem "${RES}/include"
  -I"${MACKSDK}/Headers"
  -I"${LILU_INC}"
  -I"${VSMC_INC}"
  -I"${WORK_DIR}/YogaSMC"
  -I"${WORK_DIR}/YogaSMC/YogaSMC"
  -I"${WORK_DIR}/YogaSMC/YogaVPC"
  -I"${WORK_DIR}/YogaSMC/YogaWMI"
  -O2 -g0
  -Wno-deprecated-declarations
  -Wno-unused-command-line-argument
  -Wno-documentation
  -Wno-sign-conversion
  -Wno-shadow
)

CXXFLAGS=(
  "${COMMON_FLAGS[@]}"
  -fapple-kext
  -std=gnu++14
  -nostdinc++
  -fno-exceptions
  -fno-rtti
  -fno-use-cxa-atexit
  -fno-register-global-dtors-with-atexit
)

CFLAGS=(
  "${COMMON_FLAGS[@]}"
  -std=gnu11
)

OBJS=()
for rel in "${SRCS[@]}"; do
  base="$(basename "${rel}")"
  obj="${OBJ_DIR}/${base%.*}.o"
  case "${rel}" in
    *.cpp) clang++ "${CXXFLAGS[@]}" -c "${WORK_DIR}/${rel}" -o "${obj}" ;;
    *.c)   clang "${CFLAGS[@]}" -c "${WORK_DIR}/${rel}" -o "${obj}" ;;
  esac
  OBJS+=("${obj}")
done

cat > "${WORK_DIR}/kmod_info.c" <<'EOF'
#include <mach/mach_types.h>

extern kern_return_t YogaSMC_kern_start(kmod_info_t *ki, void *data);
extern kern_return_t YogaSMC_kern_stop(kmod_info_t *ki, void *data);

__attribute__((visibility("default")))
KMOD_EXPLICIT_DECL(org.zhen.YogaSMC, "1.5.3", YogaSMC_kern_start, YogaSMC_kern_stop)
__private_extern__ kmod_start_func_t *_realmain = 0;
__private_extern__ kmod_stop_func_t *_antimain = 0;
__private_extern__ int _kext_apple_cc = __APPLE_CC__;
EOF

clang "${CFLAGS[@]}" -c "${WORK_DIR}/kmod_info.c" -o "${OBJ_DIR}/kmod_info.o"
OBJS+=("${OBJ_DIR}/kmod_info.o")

BIN="${OUT_DIR}/${KEXT_NAME}.kext/Contents/MacOS/${KEXT_NAME}"
clang++ -arch x86_64 -mmacosx-version-min="${MIN_MACOS}" -nostdlib \
  -Xlinker -kext -Xlinker -export_dynamic \
  "${OBJS[@]}" \
  -L"${SDK}/usr/lib" -L"${MACKSDK}/Library/x86_64" \
  -lkmodc++ -lkmod "${RES}/lib/darwin/libclang_rt.cc_kext.a" \
  -o "${BIN}"

# 基于源码 YogaSMC/Info.plist 展开变量（与 diagnostics 1.5.3 personalities 完全一致）
PL="${OUT_DIR}/${KEXT_NAME}.kext/Contents/Info.plist"
python3 - "${WORK_DIR}/YogaSMC/Info.plist" "${PL}" "${KEXT_NAME}" "${KEXT_ID}" "${KEXT_VERSION}" "${MIN_MACOS}" <<'PY'
import plistlib, sys
src, dst, name, bid, ver, min_os = sys.argv[1:]
p = plistlib.load(open(src, "rb"))
repl = {
    "$(DEVELOPMENT_LANGUAGE)": "en",
    "$(EXECUTABLE_NAME)": name,
    "$(PRODUCT_BUNDLE_IDENTIFIER)": bid,
    "$(PRODUCT_BUNDLE_PACKAGE_TYPE)": "KEXT",
    "$(PRODUCT_NAME)": name,
    "$(MODULE_VERSION)": ver,
    "$(CURRENT_PROJECT_VERSION)": ver,
    "$(MACOSX_DEPLOYMENT_TARGET)": min_os,
}
def expand(obj):
    if isinstance(obj, str):
        for k, v in repl.items():
            obj = obj.replace(k, v)
        return obj
    if isinstance(obj, list):
        return [expand(x) for x in obj]
    if isinstance(obj, dict):
        return {k: expand(v) for k, v in obj.items()}
    return obj
p = expand(p)
p["CFBundleSupportedPlatforms"] = ["MacOSX"]
p["LSMinimumSystemVersion"] = min_os
with open(dst, "wb") as f:
    plistlib.dump(p, f, sort_keys=True)
PY
plutil -lint "${PL}" >/dev/null
if grep -q '\$[({]' "${PL}"; then
  echo "错误: Info.plist 仍含未展开变量" >&2
  exit 1
fi

codesign -f -s - "${OUT_DIR}/${KEXT_NAME}.kext"
codesign --verify --deep --strict "${OUT_DIR}/${KEXT_NAME}.kext"

echo "=== 离线校验 ==="
otool -hv "${BIN}" > "${BUILD_ROOT}/yogasmc-hv.txt"
grep -q KEXTBUNDLE "${BUILD_ROOT}/yogasmc-hv.txt" && echo "filetype: MH_KEXT_BUNDLE" || { echo "FAIL: 非 MH_KEXT_BUNDLE" >&2; exit 1; }
nm "${BIN}" > "${BUILD_ROOT}/yogasmc-syms.txt"
grep -q ' _kmod_info$' "${BUILD_ROOT}/yogasmc-syms.txt" && echo "kmod_info: present" || { echo "FAIL: 缺少 kmod_info" >&2; exit 1; }
grep -q ' _YogaSMC_kern_start$' "${BUILD_ROOT}/yogasmc-syms.txt" && echo "YogaSMC_kern_start: present" || { echo "FAIL: 缺少 YogaSMC_kern_start" >&2; exit 1; }
grep -q ' _YogaSMC_kern_stop$' "${BUILD_ROOT}/yogasmc-syms.txt" && echo "YogaSMC_kern_stop: present" || { echo "FAIL: 缺少 YogaSMC_kern_stop" >&2; exit 1; }
nm -u "${BIN}" | sort -u > "${BUILD_ROOT}/yogasmc-undefined.txt"
echo "未定义符号数: $(wc -l < "${BUILD_ROOT}/yogasmc-undefined.txt" | tr -d ' ')"

if grep -E '^_{2,3}(cxa_|Unwind|gxx_)|^__ZTV.*__cxxabiv' "${BUILD_ROOT}/yogasmc-undefined.txt"; then
  echo "FAIL: 存在内核不提供的 C++ 运行时符号" >&2
  exit 1
fi

# 只读检查系统 KernelCollections 符号解析（Lilu/VirtualSMC 由 OpenCore 运行时注入，单独列示）
if kmutil libraries -p "${OUT_DIR}/${KEXT_NAME}.kext" --undef-symbols > "${BUILD_ROOT}/yogasmc-libraries.txt" 2> "${BUILD_ROOT}/yogasmc-libraries.err"; then
  echo "kmutil libraries 汇总:"
  grep ' in ' "${BUILD_ROOT}/yogasmc-libraries.txt" | sed 's/.*: //' | sort | uniq -c
  comm -23 "${BUILD_ROOT}/yogasmc-undefined.txt" \
    <(grep ' in ' "${BUILD_ROOT}/yogasmc-libraries.txt" | awk '{print $1}' | sort -u) \
    > "${BUILD_ROOT}/yogasmc-non-apple-undef.txt"
  echo "未由 Apple KPI 解析的符号（应仅为 Lilu/VirtualSMC）:"
  cat "${BUILD_ROOT}/yogasmc-non-apple-undef.txt"
else
  echo "警告: kmutil libraries 返回非零，详见 ${BUILD_ROOT}/yogasmc-libraries.err" >&2
fi

echo "构建完成: ${OUT_DIR}/${KEXT_NAME}.kext"
echo "二进制大小: $(stat -f %z "${BIN}") bytes"
echo "SHA-256: $(shasum -a 256 "${BIN}" | awk '{print $1}')"
