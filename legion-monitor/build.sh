#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="${PROJECT_DIR}/build"
APP_BUNDLE="${BUILD_DIR}/LegionMonitor.app"
INSTALL_APP="/Applications/LegionMonitor.app"
CLI_LINK="${HOME}/.local/bin/legion-charge"
LEGACY_APP="/Applications/LegionCharge.app"

rm -rf "${BUILD_DIR}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources" "${HOME}/.local/bin"

MODEL_SRCS=("${PROJECT_DIR}"/Sources/Models/*.swift)
CORE_SRCS=("${PROJECT_DIR}"/Sources/Core/*.swift)
STATE_SRCS=("${PROJECT_DIR}"/Sources/State/*.swift)
UI_SRCS=()
while IFS= read -r -d '' f; do
  UI_SRCS+=("$f")
done < <(find "${PROJECT_DIR}/Sources/UI" -name '*.swift' -print0 | sort -z)

OGKM_DIR="${LEGION_OGKM_DIR:-/Users/mfxiao/1401-gpu-tuning/src/open-gpu-kernel-modules-620.70.06}"
BRIDGE_DIR="${PROJECT_DIR}/Sources/NvrmBridge"

echo "[1/4] Running unit tests..."
swiftc -swift-version 6 -O -parse-as-library \
  -lsqlite3 \
  "${MODEL_SRCS[@]}" \
  "${PROJECT_DIR}/Sources/Core/SysctlReader.swift" \
  "${PROJECT_DIR}/Sources/Core/Formatters.swift" \
  "${PROJECT_DIR}/Sources/Core/PrivilegedHelperManager.swift" \
  "${PROJECT_DIR}/Sources/Core/EcPowerCollector.swift" \
  "${PROJECT_DIR}/Sources/Core/SmcFanReader.swift" \
  "${PROJECT_DIR}/Sources/Core/HybridGpuCollector.swift" \
  "${PROJECT_DIR}/Sources/Core/LayoutStore.swift" \
  "${PROJECT_DIR}/Sources/Core/HistoryStore.swift" \
  "${PROJECT_DIR}/Tests/LegionMonitorTests.swift" \
  -o "${BUILD_DIR}/LegionMonitorTests"
"${BUILD_DIR}/LegionMonitorTests"

echo "[2/4] Compiling NV00DE RUSD bridge & LegionMonitor.app (Swift 6, x86_64)..."
clang -c -O2 -target x86_64-apple-macosx14.0 \
  -I"${BRIDGE_DIR}" \
  -I"${OGKM_DIR}/src/common/sdk/nvidia/inc" \
  -I"${OGKM_DIR}/src/nvidia/arch/nvalloc/unix/include" \
  "${BRIDGE_DIR}/nvrm_rusd.c" \
  -o "${BUILD_DIR}/nvrm_rusd.o"

swiftc -swift-version 6 -O -parse-as-library \
  -target x86_64-apple-macosx14.0 \
  -import-objc-header "${BRIDGE_DIR}/nvrm_rusd.h" \
  -lsqlite3 \
  -framework AppKit -framework SwiftUI -framework Charts \
  -framework IOKit -framework ServiceManagement -framework UniformTypeIdentifiers \
  "${BUILD_DIR}/nvrm_rusd.o" \
  "${MODEL_SRCS[@]}" \
  "${CORE_SRCS[@]}" \
  "${STATE_SRCS[@]}" \
  "${UI_SRCS[@]}" \
  "${PROJECT_DIR}/Sources/AppMain.swift" \
  -o "${APP_BUNDLE}/Contents/MacOS/LegionMonitor"

cp "${PROJECT_DIR}/Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
printf 'APPL????' > "${APP_BUNDLE}/Contents/PkgInfo"

echo "[3/4] Ad-hoc deep signing..."
codesign --force --deep --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

if [[ "${1:-}" == "--build-only" ]]; then
  echo "DONE (build-only): ${APP_BUNDLE}"
  exit 0
fi

echo "[4/4] Installing to ${INSTALL_APP} and updating ${CLI_LINK}..."
for proc in LegionMonitor LegionCharge; do
  if pgrep -x "${proc}" >/dev/null 2>&1; then
    pkill -x "${proc}" || true
    sleep 0.4
  fi
done
rm -rf "${INSTALL_APP}"
cp -R "${APP_BUNDLE}" "${INSTALL_APP}"
codesign --verify --deep --strict "${INSTALL_APP}"

if [[ -d "${LEGACY_APP}" ]]; then
  rm -rf "${LEGACY_APP}"
  echo "Retired legacy ${LEGACY_APP}"
fi

cat > "${CLI_LINK}" << 'EOF'
#!/usr/bin/env bash
exec /Applications/LegionMonitor.app/Contents/MacOS/LegionMonitor "$@"
EOF
chmod +x "${CLI_LINK}"

echo "DONE: ${INSTALL_APP} and ${CLI_LINK} installed."
