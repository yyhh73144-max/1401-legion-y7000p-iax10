#!/usr/bin/env bash
set -euo pipefail

# 安装已构建/已修补的 YogaSMC.kext 到 OpenCore EFI（无 sudo、无自动重启）

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BACKUP_ROOT="${PROJECT_ROOT}/backups"

KEXT_SRC=""
EFI_OC=""
DRY_RUN=0

usage() {
  cat <<'EOF'
用法: install-yogasmc.sh [--kext <YogaSMC.kext>] [--efi <EFI/OC 路径>] [--dry-run]

说明:
  - 默认查找 ../local-build/out/YogaSMC.kext、./build/YogaSMC.kext 或 ./YogaSMC-patched.kext；不存在或未构建则拒绝安装。
  - 动态探测已挂载的 OCBOOT/EFI/OC（也可通过环境变量 OCBOOT_EFI 或 --efi 指定）。
  - 安装前备份原 YogaSMC.kext 与 config.plist 到 backups/yogasmc-<时间戳>/。
  - 不使用 sudo，不自动重启。
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --kext)
      [[ $# -ge 2 ]] || { echo "错误: --kext 缺少参数" >&2; exit 1; }
      KEXT_SRC="$2"
      shift 2
      ;;
    --efi)
      [[ $# -ge 2 ]] || { echo "错误: --efi 缺少参数" >&2; exit 1; }
      EFI_OC="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "错误: 未知参数 $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

discover_efi_oc() {
  if [[ -n "${EFI_OC}" ]]; then
    printf '%s\n' "${EFI_OC}"
    return 0
  fi
  if [[ -n "${OCBOOT_EFI:-}" && -d "${OCBOOT_EFI}" ]]; then
    printf '%s\n' "${OCBOOT_EFI}"
    return 0
  fi
  local vol
  for vol in /Volumes/OCBOOT/EFI/OC /Volumes/*/EFI/OC; do
    if [[ -d "${vol}" && -f "${vol}/config.plist" ]]; then
      if [[ "${vol}" == "/Volumes/OCBOOT/EFI/OC" ]] || [[ -d "${vol}/Kexts/YogaSMC.kext" ]]; then
        printf '%s\n' "${vol}"
        return 0
      fi
    fi
  done
  return 1
}

if [[ -z "${KEXT_SRC}" ]]; then
  for cand in "${PROJECT_ROOT}/local-build/out/YogaSMC.kext" "${SCRIPT_DIR}/build/YogaSMC.kext" "${SCRIPT_DIR}/YogaSMC-patched.kext"; do
    if [[ -d "${cand}" ]]; then
      KEXT_SRC="${cand}"
      break
    fi
  done
fi

if [[ -z "${KEXT_SRC}" || ! -d "${KEXT_SRC}" ]]; then
  echo "错误: 未找到已构建或已修补的 YogaSMC.kext（请先构建或通过 --kext 指定）" >&2
  exit 1
fi

INFO_PLIST="${KEXT_SRC}/Contents/Info.plist"
KEXT_BIN="${KEXT_SRC}/Contents/MacOS/YogaSMC"
if [[ ! -f "${INFO_PLIST}" || ! -f "${KEXT_BIN}" ]]; then
  echo "错误: 无效的 YogaSMC.kext（缺少 Info.plist 或 Contents/MacOS/YogaSMC）: ${KEXT_SRC}" >&2
  exit 1
fi

plutil -lint "${INFO_PLIST}" >/dev/null
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${INFO_PLIST}" 2>/dev/null || true)"
if [[ "${BUNDLE_ID}" != "org.zhen.YogaSMC" ]]; then
  echo "错误: CFBundleIdentifier 异常: '${BUNDLE_ID}' (期望 org.zhen.YogaSMC)" >&2
  exit 1
fi

if ! EFI_OC="$(discover_efi_oc)"; then
  echo "错误: 未找到已挂载的 OpenCore EFI/OC 目录（请先挂载 OCBOOT 或使用 --efi 指定）" >&2
  exit 1
fi

CONFIG_PLIST="${EFI_OC}/config.plist"
DEST_KEXT="${EFI_OC}/Kexts/YogaSMC.kext"
if [[ ! -f "${CONFIG_PLIST}" ]]; then
  echo "错误: 缺少 ${CONFIG_PLIST}" >&2
  exit 1
fi

plutil -lint "${CONFIG_PLIST}" >/dev/null

# 检查 config.plist 中 YogaSMC.kext 条目是否启用（仅提示，不盲改）
YOGA_STATUS="$(python3 - "${CONFIG_PLIST}" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    p = plistlib.load(f)
for item in p.get("Kernel", {}).get("Add", []):
    if item.get("BundlePath") == "YogaSMC.kext":
        print("enabled" if item.get("Enabled") else "disabled")
        raise SystemExit(0)
print("missing")
PY
)"

SRC_SHA="$(shasum -a 256 "${KEXT_BIN}" | awk '{print $1}')"
TS="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="${BACKUP_ROOT}/yogasmc-${TS}"

echo "源 kext:    ${KEXT_SRC}"
echo "源 SHA-256: ${SRC_SHA}"
echo "目标 EFI:   ${EFI_OC}"
echo "config 条目: ${YOGA_STATUS}"
echo "备份目录:   ${BACKUP_DIR}"

if [[ "${YOGA_STATUS}" != "enabled" ]]; then
  echo "警告: config.plist 中 YogaSMC.kext 状态为 '${YOGA_STATUS}'，安装后需人工确认 Kernel->Add。" >&2
fi

if [[ "${DRY_RUN}" -eq 1 ]]; then
  echo "DRY-RUN: 未做任何写入。"
  exit 0
fi

mkdir -p "${BACKUP_DIR}"
cp -p "${CONFIG_PLIST}" "${BACKUP_DIR}/config.plist"
if [[ -d "${DEST_KEXT}" ]]; then
  cp -a "${DEST_KEXT}" "${BACKUP_DIR}/YogaSMC.kext"
fi

STAGING="${EFI_OC}/Kexts/.YogaSMC.kext.staging.$$"
OLD_TMP="${EFI_OC}/Kexts/.YogaSMC.kext.old.$$"
trap 'rm -rf "${STAGING}"' EXIT

rm -rf "${STAGING}"
cp -a "${KEXT_SRC}" "${STAGING}"
DST_SHA="$(shasum -a 256 "${STAGING}/Contents/MacOS/YogaSMC" | awk '{print $1}')"
if [[ "${DST_SHA}" != "${SRC_SHA}" ]]; then
  echo "错误: 拷贝后 SHA-256 校验失败" >&2
  exit 1
fi

if [[ -d "${DEST_KEXT}" ]]; then
  mv "${DEST_KEXT}" "${OLD_TMP}"
fi
if ! mv "${STAGING}" "${DEST_KEXT}"; then
  [[ -d "${OLD_TMP}" ]] && mv "${OLD_TMP}" "${DEST_KEXT}"
  echo "错误: 替换 YogaSMC.kext 失败，已恢复原目录" >&2
  exit 1
fi
rm -rf "${OLD_TMP}"
plutil -lint "${CONFIG_PLIST}" >/dev/null

echo "完成: 已安装 YogaSMC.kext（SHA-256=${DST_SHA}）。请手动重启系统以测试；如需回滚请执行 rollback-yogasmc.sh。"
