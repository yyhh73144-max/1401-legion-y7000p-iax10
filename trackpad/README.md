# 1401-legion-trackpad

Lenovo Legion Y7000P 2025 IAX10（macOS 26.7.3 Tahoe，1401 / NullMoth 3.4.1，`NMTrust` 代码签名开启）的 `ELAN06FA` I2C 触控板诊断与修复脚本仓库。

## 目录结构

- `polling/`：`-vi2c-force-polling` 幂等配置补丁、动态 `OCBOOT` 定位、安装/回滚与只读状态检查脚本。
  - `patch_polling.py`：幂等增删 `-vi2c-force-polling`（默认保留 `SSDT-TPD0-APIC.aml` 与全部无关键值，不新增 `amfi*` / `voodoo-layout-id=18`）。
  - `find_ocboot.py`：通过 `diskutil list -plist` 动态定位 `OCBOOT` 挂载点（禁止硬编码盘号）。
  - `install-polling.sh` / `rollback-polling.sh`：备份校验、原子替换、`plutil -lint` 校验（无 `sudo`、不自动重启、不触碰 `/Library/Extensions` 或 AuxKC）。
  - `check-trackpad.sh`：只读检查 `ELAN06FA` / `TPD0`、`Interrupt Mode`、`boot-args`、`SSDT-TPD0-APIC.aml`、`IdeaVPC` 与 `hidutil list`。
  - `dry-run-diff.txt`：针对 `diagnostics/current-oc-config.plist` 的 dry-run 统一 diff。
- `yogasmc-fix/`：`YogaSMC`（`IdeaVPC`）`Fn+F10` 触控板开关补丁、C11 状态机单测及安装/回滚脚本（实验性，不自动安装）。
- `docs/01-trackpad-diagnosis.md`：触控板诊断、`VoodooI2C 2.9.1` APIC vs Polling 反汇编证明、冷启动已知问题与 `QuietTimeAfterTyping` 说明。
- `docs/02-yogasmc-fnf10-fix.md`：`IdeaVPC` `Fn+F10` 反汇编分析与修复方案。
- `backups/`、`diagnostics/`（已 `.gitignore`）：本机备份、含 SMBIOS 序列号/UUID 的配置快照及 kext 二进制，严禁提交。

## 关键发现速览

**在当前 Y7000P IAX10 配置下，仅添加 `-vi2c-force-polling` 不会让触控板离开 APIC 模式**：`VoodooI2C 2.9.1` 的 `VoodooI2CDeviceNub::getDeviceResources()` 在 `0x204d..0x2054` 先调用 `validateAPICInterrupt()`，命中固件 `DSDT.aml` 返回的 `SBFI`（GSI `0x20 <= 0x2f`）即直接返回成功，跳过 `-vi2c-force-polling`（`0x209c`）检查；而 `SSDT-TPD0-APIC.aml` 仅配置 `PGPI` pad `0x1408` 路由，不含 `_CRS`。详见 [`docs/01-trackpad-diagnosis.md`](docs/01-trackpad-diagnosis.md)。

## 常用命令

```bash
make check            # 语法检查、脚本只读状态与 Git 隐私检查
make dry-run-polling  # 对 diagnostics/current-oc-config.plist 生成/校验 dry-run diff
make test             # 在临时目录验证 patch/idempotency/rollback 全流程

# 只读检查当前系统触控板状态
./polling/check-trackpad.sh

# 预览写入（不修改 EFI，不创建备份）
./polling/install-polling.sh --dry-run

# 回滚（预览 / 执行；无 sudo、需手动重启）
./polling/rollback-polling.sh --dry-run
./polling/rollback-polling.sh --efi /Volumes/OCBOOT --backup backups/<backup>/OC
```

## 安全与回滚约定

- 所有脚本均不执行 `sudo`，不自动重启，不修改 `/Library/Extensions` 或 AuxKC。
- `install-polling.sh` 在修改前完整备份 `EFI/OC` 并校验 `config.plist` SHA-256；若仅需恢复 APIC，可使用 `--mode apic` 或执行 `rollback-polling.sh`。
- 如从 Windows 重启后 `ELAN06FA` 整个启动周期无响应，请先完全关机等待约 10 秒再冷启动（`WTLI2CArrowLake` issue #3）。
