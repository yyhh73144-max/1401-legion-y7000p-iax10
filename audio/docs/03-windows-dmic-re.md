# 03 - Windows 11 音频 / DMIC 驱动栈只读逆向分析

> 分析对象：`/Volumes/Win11Pro X64`（全程只读挂载，未做任何写入）
> 交叉校验：`diagnostics/vhda_msgbuf.txt`、`diagnostics/ioreg-audio-pci.txt`
> 复现工具：`dmic/tools/inspect_pe.py`、`dmic/tools/parse_fw_manifest.py`、`dmic/tools/parse_topology.py`、`dmic/tools/extract_firmware.py`

## 1. 最关键结论（已验证）

本机（Lenovo Legion Y7000P 2025 IAX10，Core Ultra 7 255HX / Arrow Lake-HX）的**内置麦克风阵列并非挂在 Intel PCH DMIC (`IntcDMic`, `VEN_8086&DEV_AE20`) 上，而是挂在 Realtek ALC287 (`10EC:0287`, codec 子系统 `17AA:3908`) 的 `rtmicarwave` 端点（NID `18` / `0x12`，Fixed Digital Mic）**。

来自只读解析 Windows 注册表 Hive `Windows/System32/config/{SYSTEM,SOFTWARE}` 的直接证据：

1. `ControlSet001\Enum\INTELAUDIO` 声明且仅遍历出 **2** 个子设备（`declared=2, walked=2`）：
   - `DSP_CTLR_DEV_7F50&VEN_8086&DEV_0222&SUBSYS_3D7317AA&REV_0010` → 服务 `IntcOED`（`oem87.inf`, `20.40.12741.9`）
   - `FUNC_01&VEN_10EC&DEV_0287&SUBSYS_17AA3908&REV_1000` → 服务 `IntcAzAudAddService`（`oem30.inf` / `HDXLVSST.inf`, `6.0.9882.1`）
2. **`IntcDMic` 未被枚举，且 `ControlSet001\Services` 下不存在 `IntcDMic` 或 `IntcSST` 服务**。`intcdmic.inf_amd64_d2a130ff9220af6b` 仅因 `IntcAudioBus.inf:57` 的 `CopyINF = ...,IntcDMic.inf,IntcSST.inf,...` 被预置进 DriverStore。
3. `SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio` 实际活跃端点：

| 方向 | Endpoint GUID（前缀） | 状态 | 名称 / 接口 | 默认格式 | KS Pin | 绑定设备 |
|---|---|---|---|---|---|---|
| Capture | `{9a9ea21e-...}` | `ACTIVE` | 麦克风阵列 / `Realtek(R) Audio` | 2ch, 48000 Hz, 32-bit (`0xfffe`) | `rtmicarwave` | `10EC:0287&SUBSYS_17AA3908` (`oem30.inf`) |
| Capture | `{9ee707a1-...}` | `UNPLUGGED` | 麦克风 / `Realtek(R) Audio` | 2ch, 48000 Hz, 16-bit (`0xfffe`) | `rtmicinwave` | `10EC:0287&SUBSYS_17AA3908` (`oem30.inf`) |
| Capture | `{d52c5a39-...}` | `0x10000001` | 立体声混音 / `Realtek(R) Audio` | 2ch, 48000 Hz, 16-bit (`0xfffe`) | `rtstereomixwave` | `10EC:0287&SUBSYS_17AA3908` (`oem30.inf`) |
| Render | `{3abbe494-...}` | `ACTIVE` | 扬声器 / `Realtek(R) Audio` | 2ch, 48000 Hz, 32-bit (`0xfffe`) | `rearlineoutwavesst` | `10EC:0287&SUBSYS_17AA3908` (`oem30.inf`) |
| Render | `{e6fba013-...}` | `UNPLUGGED` | 耳机 / `Realtek(R) Audio` | 2ch, 48000 Hz, 32-bit (`0xfffe`) | `rearlineoutwavesst3` | `10EC:0287&SUBSYS_17AA3908` (`oem30.inf`) |

> 含义：在 Windows 11 下，`IntcOED` 为 ALC287 提供 SST Offload（`rearlineoutwavesst` / `rearlineoutwavesst3` / `ForceSST=1` / EQ/DRC/Nahimic MFX/WoV），而不是通过 `IntcDMic` 单独枚举麦克风。因此 macOS 端内置麦克风首要应优先排查 ALC287 `NID 18`（`rtmicarwave` 对应路径），Intel ACE/OED DMIC 原型则作为平台级 `8086:7F50`（MTL-S/ARL-HX）DSP 适配基础与后续扩展能力保留。

## 2. PCI / ACPI / DriverStore 绑定矩阵（已验证）

### 2.1 PCI 控制器与 BAR 资源

来自 `diagnostics/ioreg-audio-pci.txt` 与 Windows `SYSTEM` Hive：

- ACPI 路径：`IOACPIPlane:/_SB/PC02/HDAS@1f0003`
- PCI ID：`8086:7f50`，revision `0x10`，class `0x040100`（DSP/Audio 设备模式）
- PCI Subsystem：`17aa:3d73`（注意与 HDA Codec Subsystem `17aa:3908` 不同！）
- BAR 解码（`reg` 属性小端 20B/项）：
  - `BAR0` (`0x10`, 64-bit MMIO): `0x4000` (16,384 B) — HDA 控制器寄存器
  - `BAR4` (`0x20`, 64-bit MMIO): `0x200000` (2,097,152 B) — Intel ACE 1.5/2.0 DSP MMIO + SRAM 窗口
- Windows 绑定：`PCI\VEN_8086&DEV_7F50&SUBSYS_3D7317AA&REV_10` → `IntcAudioBus`（`MSISupported = 1`）

### 2.2 DriverStore 包版本清单

| 组件 | DriverStore 包目录 | DriverVer | 状态 | 备注 |
|---|---|---|---|---|
| `IntcAudioBus` | `intcaudiobus.inf_amd64_f8d74e5eebd9c53a` | `05/07/2026, 20.40.12741.9` | **活跃** | 匹配 `DEV_7F50&CC_0401` / `CC_040380`；另存在旧版 `8e41d747296b4a90` (`20.40.12446.9`) |
| `IntcOED` | `intcoed.inf_amd64_98e109786a536258` | `05/07/2026, 20.40.12741.9` | **活跃** | Section `IntcOED_MTL_11.NT`；另存在旧版 `7dc2fb71793c1221` (`20.40.12446.9`, release 固件) |
| `IntcOED_OemLibPath` | `intcoed_oemlibpath.inf_amd64_49d1b7020c9b77bf` | 2025-10 | 仅预置/按子系统匹配 | INF 中 `7F50` 子系统仅列 `3DE5`/`3E10`/`3E17` 等，不含 `3D73` |
| `IntcDMic` | `intcdmic.inf_amd64_d2a130ff9220af6b` | `05/07/2026, 20.40.12741.9` | 未枚举 | 匹配 `CTLR_DEV_7F50&LINKTYPE_02&DEVTYPE_00&VEN_8086&DEV_AE20` |
| `IntcSST` | `intcsst.inf_amd64_3180de1a26ec3388` | `05/07/2026, 20.40.12741.9` | 未枚举 | 匹配 `CTLR_DEV_7F50&LINKTYPE_03&DEVTYPE_04&VEN_8086&DEV_AE34` |
| `HDXLVSST` | `hdxlvsst.inf_amd64_4eb36d6db6dc95a7` | `09/02/2025, 6.0.9882.1` | **活跃** | 第 124 行匹配 `INTELAUDIO\FUNC_01&VEN_10EC&DEV_0287&SUBSYS_17AA3908 ; Y5P` |

`setupapi.setup.log` 确认系统首启时 `PCI\VEN_8086&DEV_7F50&SUBSYS_3D7317AA&REV_10` 曾无驱动（`CM_PROB_FAILED_INSTALL`），随后 `setupapi.dev.20261016_033659.log` 导入 `intcaudiobus` / `intcoed` / `intcdmic` / `intcsst` (`20.40.12446.9`) 与 `hdxlvsst` (`6.0.9882.1`)，后续更新 `intcaudiobus` 与 `intcoed` 至 `20.40.12741.9`（包含 `*_qs.bin`）。

## 3. `IntcOED` 关键参数、固件选择与 BAR4 寄存器（已验证）

### 3.1 `Services\IntcOED\Parameters` 注册表参数

| 键名 | 值 | 含义 |
|---|---|---|
| `BaseDriverPath` | `...\intcoed.inf_amd64_98e109786a536258` | 活跃包路径 |
| `BaseFwPath` / `FirmwarePath` | `Fw` | 固件子目录 |
| `BaseLibPath` / `LibraryPath` | `Libs` | 库子目录 |
| `TopologyPath` | `Topology\IntcOEDTopology.oec` | 活跃二进制拓扑 |
| `BuildType` | `2` | **`qs` 签名构建**（见下方反汇编） |
| `VcSyncEnabled` / `WhmBypassEnabled` | `1` / `1` | 同步缓冲与 WHM bypass 标志 |
| `AecKpbGain` / `MicselNldGain` | `18` / `18` | 增益参数 |
| `EnablePurgeOnRTD3` | `0` | RTD3 不强制 purge |
| `WOVState` | `0` | WoV 关闭 |
| `ViolationsDisable` | `14` | 调试/校验掩码 |

### 3.2 `IntcOED.sys` PE 概况与固件选择反汇编

- 文件：`intcoed.inf_amd64_98e109786a536258/IntcOED.sys`（1,548,256 B，SHA-256 `3f9a461db15c71e3178287607146647763facf3e1ed103cec3a6672d94b5cb55`，PE32+ `0x8664`，`ImageBase=0x140000000`，时间戳 `0x69fc76a2`）
- PDB：`D:\qba1\workspace\36871\Output\BUILD_INT\Release\20.00.12741.9\MTL\HDAudioOEDrv\IntcOED.pdb`
- 关键源码模块名：`OEGraph.cpp`、`OECaptureGraph.cpp`、`OERenderGraph.cpp`、`OESensingGraph.cpp`、`OEIpcProcessor.cpp`、`OEFwHDAPath.cpp`、`OEFwLinkHDAPath.cpp`、`OEFwPathManager.cpp`、`OffloadEngineCore.cpp`、`OffloadEngineManager.cpp`
- 导入：`ntoskrnl.exe` (89)、`HAL.dll` (2)、`portcls.sys` (1)、`WppRecorder.sys` (4)、`WDFLDR.SYS` (5)
- 字符串证据：`HIPCI` / `HIPCIE` / `HIPCT` / `HIPCTE`、`DSP <- DMIC`（RVA `0xa3d10`）、`ACE_FW_Crash_%d_MemWin{0,2,3}.bin`、`RomTimeout`、`Rom has not started`、`Failed to reset FW load DMA`、`MclkSource`、`MclkDivider`、`EnableMclkAlwaysOn`、`PCD0i3Mngr`

**固件后缀与平台选择反汇编（已验证）**：
1. `PAGE` RVA `0x11d590..0x11d5e4`：根据 `BuildType` 选格式串：
   - `0` → `\dsp_fw_%.8ws_release.bin`（RVA `0xb2628`）
   - `1` → `\dsp_fw_%.8ws_es.bin`（RVA `0xb2660`）
   - `2` → `\dsp_fw_%.8ws_qs.bin`（RVA `0xb2690`）
   - `3` → 依据次级标志 `r15d` 选 `es` (`1`) 或 `qs` (`2`)
   - 注册表 `BuildType=2` ⇒ **`qs`**。
2. `PAGE` RVA `0x112a2e..0x112aa1`：读取设备上下文偏移 `+0x2ac`（来自父总线/描述符偏移 `+0x14`）：
   - `0x20` → UTF-16 `"mtl"`（RVA `0x16cc90`）
   - `0x21` → UTF-16 `"mtl-s"`（RVA `0x16cca0`）
   - `0x22` → UTF-16 `"mtl"`（RVA `0x16cc90`）
   - **未验证/推断**：`IntcOED.sys` 与 `IntcAudioBus.sys` 代码段内均未直接出现 `0x7f50`/`0x7e28`/`0x7728` 立即数（由总线/ACPI 描述符传入）；本机为 Arrow Lake-HX `8086:7F50`（MTL-S/ARL-S PCH 族），且 DriverStore 仅提供 `mtl` 与 `mtl-s` 两套镜像，因此主候选为 **`Fw/dsp_fw_mtl-s_qs.bin`**（详见 `04-dsp-topology-analysis.md` 对比两者仅 765B 签名公钥差异）。

### 3.3 `IntcOED.sys` BAR4 寄存器映射初始化（已验证偏移）

`PAGE` RVA `0x112b11..0x112c79` 直接基于 BAR4 映射基址 (`%rdi`) 写入上下文结构 (`%rbx`)：

| 上下文偏移 | BAR4 偏移 | 名称（交叉参考 Linux SOF `mtl.h` 或标记未知） | 证据等级 |
|---|---|---|---|
| `+0x4a0` | `0x001000` | `MTL_HFDSSCS`（DSP 子系统电源/状态控制） | 偏移已验证；名称交叉参考 |
| `+0x568` | `0x001140` | 未命名寄存器（HDA/Link/DSP 扩展块） | 仅偏移已验证 |
| `+0x570` | `0x00114c` | 未命名寄存器 | 仅偏移已验证 |
| `+0x580` | `0x001c20` | 未命名寄存器 | 仅偏移已验证 |
| `+0x548..0x560` | `0x001d10 + 4*i` (`i=0..3`) | 4 槽寄存器数组（可能为流/核心/链接寄存器） | 仅偏移已验证 |
| `+0x310` | `0x024000` | 未命名外设基址（可能与链接/DMA/SSP 相关） | 仅偏移已验证 |
| `+0x4c0` | `0x073200` | `MTL_DSP_REG_HFIPCXTDR`（TX 门铃/消息头） | 偏移已验证；名称交叉参考 |
| `+0x4d0` | `0x073204` | `HFIPCXTDR + 4`（扩展/数据寄存器） | 仅偏移已验证（未在公开检索中逐字确认宏名） |
| `+0x4d8` | `0x073210` | `MTL_DSP_REG_HFIPCXIDR`（RX/Host→DSP 门铃） | 偏移已验证；名称交叉参考 |
| `+0x4e0` | `0x073214` | `HFIPCXIDR + 4`（扩展/确认寄存器） | 仅偏移已验证 |
| `+0x4f0` / `+0x540` | `0x073228` | `HFIPCXCTL`（IPC 中断控制） | 偏移已验证；名称推断 |
| `+0x4c8` | `0x073300` | IPC 邮箱区域 A（待实机/SOF 头文件核对方向） | 仅偏移已验证 |
| `+0x4e8` | `0x073380` | IPC 邮箱区域 B | 仅偏移已验证 |
| `+0x518` | `0x162040` | 未命名 ACE DSP 配置/状态寄存器 | 仅偏移已验证 |
| `+0x510` | `0x162080` | 未命名 ACE DSP 配置/状态寄存器 | 仅偏移已验证 |
| `+0x520` | `0x162088` | 未命名 ACE DSP 配置/状态寄存器 | 仅偏移已验证 |
| `+0x4f8` | `0x163200` | 未命名 ACE DSP 状态寄存器 | 仅偏移已验证 |
| `+0x578` | `0x163218` | 未命名 ACE DSP 寄存器 | 仅偏移已验证 |
| `+0x500` | `0x163220` | 未命名 ACE DSP 寄存器 | 仅偏移已验证 |
| `+0x4a8` | `0x178d00` | `MTL_DSP2CXCTL_PRIMARY_CORE`（主核心控制/复位） | 偏移已验证；名称交叉参考 |
| `+0x4b0` | `0x178d04` | `DSP2CXCTL + 4`（主核心次寄存器） | 仅偏移已验证 |
| `+0x4b8` | `0x178d50` | `DSP2CXCTL` 扩展偏移 | 仅偏移已验证 |
| `+0x508` | `0x17d810` | 未命名寄存器 | 仅偏移已验证 |
| `+0x348` (`+0x318`) | `0x180000` | SRAM MemWin0（size `0x2000`） | 偏移/大小已验证（`0x1119c0`） |
| `+0x358` (`+0x338`) | `0x188000` | SRAM MemWin1（size `0x1000`） | 偏移/大小已验证 |
| `+0x368` (`+0x3a8`) | `0x190000` | SRAM MemWin2（size `0x8000`） | 偏移/大小已验证 |
| `+0x378` | `0x198000` | SRAM MemWin3（size `0x8000`） | 偏移/大小已验证 |
| `+0x388` | `0x1a0000` | SRAM MemWin4（size `0x2000`） | 偏移/大小已验证 |
| `+0x398` (`+0x320`) | `0x1a8000` | SRAM MemWin5（`+0x28000`） | 偏移已验证 |

## 4. `IntcDMic.sys` 与 `IntcAudioBus.sys` 概况（已验证）

- `IntcDMic.sys`（846,816 B，ts `0x69fc75b0`，PDB `20.00.12741.9\IntcDMic\IntcDMic.pdb`）：
  - 基于 PortCls 的 WaveRT/Topology 驱动（导入 `PcRegisterSubdevice`、`PcRegisterPhysicalConnection` 等）；
  - 注册端点名称：`IntcDMicWave` / `IntcDMicTopo`，电源策略 `ConservationIdleTime=1s`、`PerformanceIdleTime=1s`、`IdlePowerState=D3 (3)`；
  - 支持传感器扩展字符串（`MicArrayGeomFront`、`MicArrayGeomBack`、`Microphone_SensitivityInDbfs2`、`Microphone_SignalToNoiseRatioInDb`、`LpcmSadMask`、`ACAModules`）；
  - **关键事实**：`intcdmic.inf` 与 `IntcDMic.sys` 均不硬编码本机 DMIC 通道数/采样率/PDM 时钟（通常由平台 ACPI NHLT 表描述，本机因未枚举 `AE20` 而未使用）。代码段含常见时钟/采样率常量 `24576000`、`768000`、`48000`、`16000`。
- `IntcAudioBus.sys`（366,048 B，ts `0x69fc7415`）：
  - KMDF 1.31 总线驱动，负责映射 BAR、创建 `INTELAUDIO\DSP_CTLR_DEV_*` 与 `INTELAUDIO\FUNC_01&*` 子 PDO，并提供电源管理与 `IHDAudioBusInterface`。

## 5. `HDXLVSST.inf` 与 `RTKVHD64.sys` 检查（共享给 `@speaker-tuner`）

- 活跃匹配：`HDXLVSST.inf:124`：
  `"Realtek High Definition Audio(SST)" = IntcAzAudModel, INTELAUDIO\FUNC_01&VEN_10EC&DEV_0287&SUBSYS_17AA3908 ; Y5P`
  （注：同文件 `:78-81` 中的 `392C`/`392D` 注释为 `Y7 GENX Intel ARL HX`，但并非本机实际子系统 ID！）
- Windows 注册表 `Class\{4d36e96c-...}\0004\Settings`：`AIODatTableIndex = 765`、`AIOIdx = 765`、`ForceSST = 1`、`HAS_NAHIMIC_MFX = 1`、`EFFECT_CFG_ELV = 1`、`EAPDCtrlExtraDelayForS3 = 0`。
- 与 `diagnostics/vhda_msgbuf.txt` 交叉校验：
  - `ALC287` (`0x10ec0287`, rev `0x00`, step `0x02`), GPIO `NumGPIO=5`, `GPIUnsol=1`
  - `nid 18` (`0x90a60140`): Fixed Digital Mic（对应 Windows `rtmicarwave`），`Input val: [0x02 0x02]`，经 `nid 35`（conn 4 `[0x00 0x00]`）→ `ADC 8`（`[0x39 0x39]`）
  - `nid 20` (`0x90170110`): Internal Speaker（对应 `rearlineoutwavesst`），`EAPD: 0x02`
  - `nid 33` (`0x03211020`/`0x03211011`): Headphones（对应 `rearlineoutwavesst3`），`EAPD: 0x02`
  - `nid 25` (`0x03a11030`/`0x03a11041`): 3.5mm Ext Mic（对应 `rtmicinwave`）
- `RTKVHD64.sys`（6,798,336 B，ts `0x68b6bdeb`）含 `AzCLenovoAIO::ExtAmpDepopNewCtrl`、`AzCLenovoAIO::GPIODepopCtrl`、`CurrentDMICselect`、`DMIC ADC11 Input` 等逻辑。
- **未知/未解**：`RTAIODAT.DAT`（62,671,901 B，`MDTR` 魔数，头字段 `0x0b54=2900`、`0x0b73=2931`）中未检出字面量 `0x17aa3908`（LE/BE 均无），故本分析**不编造**未验证的 Realtek 私有 Verb/COEF 序列。

## 6. 仍需实机/进一步验证项

1. 本机 ACPI `NHLT` 表内容（在 macOS/Linux 上导出确认是否确实不存在 PCH PDM DMIC 端点）。
2. `ALC287` 在 macOS 下 `nid 18`（`rtmicarwave`）无法录音的原因（`iGain=0` / `Monitor` / `VolumeChangeFix` / EAPD 或 Realtek 私有 COEF 缺失）。
3. `IntcOED.sys` 未命名 BAR4 偏移（`0x162040`、`0x163200` 等）在 Linux SOF 或实机 MMIO 下的确切语义与位定义。
4. `dsp_fw_mtl-s_qs.bin` 在 macOS 侧通过 BAR4 直接引导时对 BIOS IMR/DMA 窗口与 QS 签名密钥的实际校验结果。
