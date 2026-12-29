#!/usr/bin/env bash
set -euo pipefail

# 从备份恢复 YogaSMC.kext（可选恢复 config.plist），无 sudo、无自动重启

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BACKUP_ROOT="${PROJECT_ROOT}/backups"

BACKUP_DIR=""
EFI_OC=""
DRY_RUN=0
RESTORE_CONFIG=0

usage() {
  cat <<'EOF'
用法: rollback-yogasmc.sh [--backup <备份目录>] [--efi <EFI/OC 路径>] [--restore-config] [--dry-run]

说明:
  - 默认选择 backups/ 下最新的 yogasmc-* 目录；若不存在则回退查找 OC-before-trackpad-* 并提示。
  - 动态探测已挂载的 OCBOOT/EFI/OC（也可通过环境变量 OCBOOT_EFI 或 --efi 指定）。
  - 默认仅恢复 Kexts/YogaSMC.kext；如需一并恢复 config.plist 请加 --restore-config。
  - 不使用 sudo，不自动重启。
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backup)
      [[ $# -ge 2 ]] || { echo "错误: --backup 缺少参数" >&2; exit 1; }
      BACKUP_DIR="$2"
      shift 2
      ;;
    --efi)
      [[ $# -ge 2 ]] || { echo "错误: --efi 缺少参数" >&2; exit 1; }
      EFI_OC="$2"
      shift 2
      ;;
    --restore-config)
      RESTORE_CONFIG=1
      shift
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

if [[ -z "${BACKUP_DIR}" ]]; then
  BACKUP_DIR="$(ls -1d "${BACKUP_ROOT}"/yogasmc-* 2>/dev/null | sort | tail -n 1 || true)"
  if [[ -z "${BACKUP_DIR}" ]]; then
    BACKUP_DIR="$(ls -1d "${BACKUP_ROOT}"/OC-before-trackpad-* 2>/dev/null | sort | tail -n 1 || true)"
    [[ -n "${BACKUP_DIR}" ]] && echo "提示: 未找到 yogasmc-* 备份，回退到 ${BACKUP_DIR}"
  fi
fi

if [[ -z "${BACKUP_DIR}" || ! -d "${BACKUP_DIR}" ]]; then
  echo "错误: 未找到可用备份目录（请通过 --backup 指定）" >&2
  exit 1
fi

BAK_KEXT=""
BAK_CONFIG=""
for cand in "${BACKUP_DIR}/YogaSMC.kext" "${BACKUP_DIR}/OC/Kexts/YogaSMC.kext" "${BACKUP_DIR}/Kexts/YogaSMC.kext"; do
  if [[ -d "${cand}" ]]; then
    BAK_KEXT="${cand}"
    break
  fi
done
for cand in "${BACKUP_DIR}/config.plist" "${BACKUP_DIR}/OC/config.plist"; do
  if [[ -f "${cand}" ]]; then
    BAK_CONFIG="${cand}"
    break
  fi
done

if [[ -z "${BAK_KEXT}" ]]; then
  echo "错误: 备份目录中未找到 YogaSMC.kext: ${BACKUP_DIR}" >&2
  exit 1
fi

plutil -lint "${BAK_KEXT}/Contents/Info.plist" >/dev/null
if [[ "${RESTORE_CONFIG}" -eq 1 ]]; then
  if [[ -z "${BAK_CONFIG}" ]]; then
    echo "错误: --restore-config 已指定但备份中缺少 config.plist" >&2
    exit 1
  fi
  plutil -lint "${BAK_CONFIG}" >/dev/null
fi

if ! EFI_OC="$(discover_efi_oc)"; then
  echo "错误: 未找到已挂载的 OpenCore EFI/OC 目录（请先挂载 OCBOOT 或使用 --efi 指定）" >&2
  exit 1
fi

DEST_KEXT="${EFI_OC}/Kexts/YogaSMC.kext"
DEST_CONFIG="${EFI_OC}/config.plist"
BAK_SHA="$(shasum -a 256 "${BAK_KEXT}/Contents/MacOS/YogaSMC" | awk '{print $1}')"

echo "备份来源:   ${BAK_KEXT}"
echo "备份 SHA-256: ${BAK_SHA}"
echo "目标 EFI:   ${EFI_OC}"
echo "恢复 config: $([[ "${RESTORE_CONFIG}" -eq 1 ]] && echo "是 (${BAK_CONFIG})" || echo "否")"

if [[ "${DRY_RUN}" -eq 1 ]]; then
  echo "DRY-RUN: 未做任何写入。"
  exit 0
fi

STAGING="${EFI_OC}/Kexts/.YogaSMC.kext.restore.$$"
OLD_TMP="${EFI_OC}/Kexts/.YogaSMC.kext.prev.$$"
trap 'rm -rf "${STAGING}"' EXIT

rm -rf "${STAGING}"
cp -a "${BAK_KEXT}" "${STAGING}"
DST_SHA="$(shasum -a 256 "${STAGING}/Contents/MacOS/YogaSMC" | awk '{print $1}')"
if [[ "${DST_SHA}" != "${BAK_SHA}" ]]; then
  echo "错误: 恢复后 SHA-256 校验失败" >&2
  exit 1
fi

if [[ -d "${DEST_KEXT}" ]]; then
  mv "${DEST_KEXT}" "${OLD_TMP}"
fi
if ! mv "${STAGING}" "${DEST_KEXT}"; then
  [[ -d "${OLD_TMP}" ]] && mv "${OLD_TMP}" "${DEST_KEXT}"
  echo "错误: 恢复 YogaSMC.kext 失败，已保持原目录" >&2
  exit 1
fi
rm -rf "${OLD_TMP}"

if [[ "${RESTORE_CONFIG}" -eq 1 ]]; then
  cp -p "${BAK_CONFIG}" "${DEST_CONFIG}"
  plutil -lint "${DEST_CONFIG}" >/dev/null
fi

echo "完成: 已回滚 YogaSMC.kext（SHA-256=${DST_SHA}）。请手动重启系统使回滚生效。"
