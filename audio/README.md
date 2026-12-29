# 1401-legion-audio

面向 **Lenovo Legion Y7000P 2025 (IAX10)**（Intel Core Ultra 7 255HX Arrow Lake-HX + NVIDIA GeForce RTX 5060 Laptop，运行 **macOS 26.7.3 Tahoe `25G342`** 与 **1401 / NullMoth `3.4.1`**）的独立声卡适配工程。

采用**分层架构**：
1. **扬声器 / 模拟音频层**：OpenCore 注入 `VoodooHDA_BL.kext`（仅匹配 `8086:7f50`，不修改 `/Library/Extensions` 或 AuxKC）。
2. **Intel SST / OED DMIC 适配原型层**：离线逆向 Windows 驱动栈与拓扑、按需将专有固件提取到已 `.gitignore` 的 `local-firmware/`，并在 `dmic/` 下构建独立单元测试的 IPC4 / FW / 拓扑 / DMA 缓冲原型。

> **重要实机发现**：通过只读检查 Windows 11 注册表与驱动确认，本机声卡编解码器为 **Realtek ALC287 (`10EC:0287`, codec subsys `17AA:3908`)**（非 ALC257），控制器 `HDAS@1F,3` (`8086:7f50`, PCI subsys `17AA:3D73`, class `0x040100`)。内置麦克风阵列实际走 **ALC287 `NID 18`（`rtmicarwave`）**，本机并未枚举 `IntcDMic`。因此 `dmic/` 定位为可复用的 Arrow Lake-HX SST/OED DMIC 离线原型，而扬声器与内置麦克风调试主线落在 `speaker/`。

---

## 当前状态

| 模块 | 路径 | 当前状态 | 实机验证需求 |
|---|---|---|---|
| **1401 / NullMoth 兼容性审计** | [docs/00-overview-and-1401-compat.md](docs/00-overview-and-1401-compat.md) | 已完成审计：`NMXAudio` 仅匹配 `0x040300`，漏掉 `8086:7f50` (`0x040100`) | 排查 `NMXAudio` 未加载到 `10de:22eb` HDMI 为独立后续项 |
| **扬声器 / ALC287 调优** | `speaker/`、[docs/01-speaker-diagnosis.md](docs/01-speaker-diagnosis.md)、[docs/02-voodoohda-tuning.md](docs/02-voodoohda-tuning.md) | `VoodooHDA_BL.kext` 3.7.0 `Info.plist` 已调优（`LayoutId=0`、`VolumeChangeFix=true`、`MuteFix=true`、补齐 `MixerValues`、`Boost=0`、`IOPCIMatch=0x7f508086`），`SHA256SUMS` 与 `config-patch.py` 干跑/幂等/回滚均通过 | 需写入 `OCBOOT` 并手动重启后实测音量滑块、音质与 `NID 18` 录音 |
| **Windows 音频 / DMIC 逆向与固件清单** | `dmic/tools/`、`dmic/firmware-manifest.json`、[docs/03-windows-dmic-re.md](docs/03-windows-dmic-re.md)、[docs/04-dsp-topology-analysis.md](docs/04-dsp-topology-analysis.md) | 已提取 `dsp_fw_mtl-s_qs.bin` 等 7 个必需文件至 `local-firmware/` 并通过 `--check` | `local-firmware/` 已 gitignore，不入库 |
| **Intel SST/OED DMIC 原型** | `dmic/`、[docs/05-dmic-architecture.md](docs/05-dmic-architecture.md) | 离线架构与 C/C++ 核心原型及单元测试（按 `dmic/Makefile` 构建） | 未上机加载内核态代码；需后续独立实机 bring-up |
| **运维与安全脚本** | `scripts/`、[Makefile](Makefile) | `check-audio.sh`、`install-speaker-efi.sh`、`rollback-speaker-efi.sh`、`extract-dmic-fw.sh` 均已通过 `bash -n` 与 `/tmp` 模拟全流程测试 | 半自动模式：确认验收后由管理员显式执行 |

---

## 目录结构

```text
1401-legion-audio/
├── Makefile                        # 统一入口：check / build / test / fw-check / dry-run-speaker
├── README.md
├── .gitignore                      # 严格排除专有固件、备份、诊断日志、编译产物与密钥
├── docs/
│   ├── 00-overview-and-1401-compat.md
│   ├── 01-speaker-diagnosis.md
│   ├── 02-voodoohda-tuning.md
│   ├── 03-windows-dmic-re.md
│   ├── 04-dsp-topology-analysis.md
│   └── 05-dmic-architecture.md
├── scripts/
│   ├── check-audio.sh              # 只读健康检查（支持 --save-diagnostics）
│   ├── install-speaker-efi.sh      # 半自动部署 speaker/VoodooHDA_BL.kext + config-patch.py
│   ├── rollback-speaker-efi.sh     # 从 backups/ 原子回滚 config.plist 与 kext
│   └── extract-dmic-fw.sh          # extract_firmware.py 安全包装脚本
├── speaker/
│   ├── VoodooHDA_BL.kext/          # 调优后的 3.7.0 OpenCore 注入包
│   ├── SHA256SUMS
│   ├── config-patch.py             # 幂等、原子、保留无关项的 config.plist 补丁脚本
│   └── dry-run-diff.txt            # 相对当前配置的最小 diff 示例
├── dmic/
│   ├── firmware-manifest.json      # 仅元数据与 SHA-256，不含专有二进制
│   ├── tools/                      # 只读逆向与提取工具（含 extract_firmware.py）
│   ├── include/ src/ tests/        # 离线编译与单元测试的 DMIC 原型
│   └── Makefile
├── tools/
│   └── vhda_msgbuf.c               # 只读映射 VoodooHDADevice 日志环形缓冲的工具源码
├── local-firmware/                 # [gitignored] 本地提取的 Intel 固件与拓扑
├── backups/                        # [gitignored] OpenCore EFI/OC 时间戳备份
└── diagnostics/                    # [gitignored] 运行时诊断快照（含序列号/UUID/MAC 隐私信息）
```

---

## 快速开始

### 1. 只读健康检查

```bash
make check
# 或直接运行：
./scripts/check-audio.sh
# 如需在本地重新生成 diagnostics/ 快照（已 gitignore，请勿提交）：
./scripts/check-audio.sh --save-diagnostics
```

### 2. 编译与测试

```bash
make build          # 编译 tools/vhda_msgbuf 与 dmic/ 原型
make test           # 运行 bash -n、SHA256SUMS、plutil -lint、py_compile 与 dmic 单测
make fw-check       # 校验 local-firmware/ 与 dmic/firmware-manifest.json
```

### 3. 预览与部署扬声器修复（半自动）

```bash
# 干跑预览（不挂载、不写入、不重启）：
make dry-run-speaker
# 或针对指定 config.plist / EFI 挂载点预览：
./scripts/install-speaker-efi.sh --dry-run --config /path/to/config.plist
./scripts/install-speaker-efi.sh --dry-run --efi /Volumes/OCBOOT

# 确认 diff 无误后，由用户/管理员手动执行正式写入（会自动备份到 backups/speaker-<时间>/）：
sudo ./scripts/install-speaker-efi.sh
# 不会自动重启；确认无误后再自行重启，重启后运行 make check 验证。
```

### 4. 按需提取或校验 DMIC 固件（Windows 分区严格只读）

```bash
./scripts/extract-dmic-fw.sh --verify-only   # 仅校验 /Volumes/Win11Pro X64 源目录
./scripts/extract-dmic-fw.sh                 # 提取 7 个必需文件至 local-firmware/
./scripts/extract-dmic-fw.sh --check         # 校验 local-firmware/ 完整性
```

---

## 回滚指南

所有部署操作在写入前都会将完整的 `EFI/OC` 备份到 `backups/speaker-<YYYYMMDD-HHMMSS>/OC`（仓库初始备份位于 `backups/OC-initial-*/`）。

```bash
# 预览回滚（默认选择 backups/ 下最新备份）：
./scripts/rollback-speaker-efi.sh --dry-run

# 执行回滚（恢复 config.plist 与 VoodooHDA_BL.kext；若备份中不含该 kext 则移除）：
sudo ./scripts/rollback-speaker-efi.sh --backup backups/speaker-<时间>
# 或回滚至项目初始状态：
sudo ./scripts/rollback-speaker-efi.sh --backup backups/OC-initial-20261229-090319
```

回滚完成后脚本会运行 `plutil -lint` 校验且不会自动重启；请确认无误后手动重启。

---

## 安全与隐私规则

1. **绝不提交专有固件或驱动**：`.gitignore` 排除 `local-firmware/`、`*.bin`、`*.sys`、`*.oec`、`*.cat`、`*.dll`、`*.exe`、`*.zip`、`*.tar.gz`。
2. **绝不提交系统隐私与备份**：`backups/` 与 `diagnostics/`（含 SMBIOS `SystemSerialNumber`、`MLB`、`SystemUUID` 及完整 `dmesg` 中的 MAC/IP 信息）默认全部被 `.gitignore` 排除。
3. **绝不触碰 `/Library/Extensions` 或 AuxKC**：`install-speaker-efi.sh`、`rollback-speaker-efi.sh` 与 `extract-dmic-fw.sh` 均内置禁区路径检查，拒绝操作 `/Library/Extensions`、`/Library/KernelCollections`、`/System`、`AuxiliaryKernelExtensions*`。
4. **严格 PCI 设备隔离**：`speaker/VoodooHDA_BL.kext` 的 `IOPCIMatch` 必须保持 `0x7f508086`（部署脚本强制校验），避免误抢 RTX 5060 HDMI/DP 音频 `10de:22eb`。
5. **不自动提权、不自动重启**：所有脚本绝不内置 `sudo` 或 `reboot`。
