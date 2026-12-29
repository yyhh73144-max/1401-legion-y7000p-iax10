# 05 - Intel Arrow Lake-HX (`8086:7f50`) ACE/OED DMIC 适配架构与离线原型

> **重要前置事实（引用 `@win-dmic-re` #7、#9 及 `docs/03-windows-dmic-re.md`）**：
> 在本机 **Lenovo Legion Y7000P 2025 IAX10**（Core Ultra 7 255HX / `8086:7f50` / PCI 子系统 `17aa:3d73` / Codec 子系统 `17aa:3908`）上，Windows 11 Hive 证实：
> - **`IntcDMic` (`VEN_8086&DEV_AE20`) 并未被枚举，也未安装服务**（仅被 `IntcAudioBus.inf` `CopyINF` 预置）。
> - **活跃内置麦克风阵列为 Realtek ALC287 NID 18 (`0x90a60140`) 对应的 `rtmicarwave`**（2ch / 48 kHz / 32-bit），而 `IntcOED`（`20.40.12741.9`）承担 ALC287 的 SST Offload（`rearlineoutwavesst`、`ForceSST=1`、EQ/DRC/WoV）。
>
> 因此，本机内置麦克风的**首要实机修复路径**是优先调整 `VoodooHDA_BL` 对 ALC287 `NID 18 -> NID 35 -> ADC 8` 的混音增益与状态（见 `docs/01-speaker-diagnosis.md` / `docs/02-voodoohda-tuning.md`）。本文档与 `dmic/{include,src,tests}/` 提供的 Intel ACE 1.5/2.0 (`8086:7f50`) SST/OED DMIC 架构与离线 C11 核心原型，用于支撑后续 SST Offload 研究、采用 PCH DMIC 的同类 ARL-HX 机型适配，以及作为 macOS 26 Tahoe 上 `VoodooHDA_BL` BAR4 DSP 扩展的技术蓝图。

---

## 1. PCI / BAR4 所有权与 `VoodooHDA_BL` 共存架构对比

在 `diagnostics/ioreg-audio-pci.txt` 中，控制器 `IOACPIPlane:/_SB/PC02/HDAS@1f0003`（`8086:7f50`, class `0x040100`, rev `0x10`, PCI subsys `17aa:3d73`）已被 `org.voodoo.driver.VoodooHDA` (`VoodooHDA_BL` 3.7.0) 独占匹配并映射：

- **BAR0 (`0x10`)**：64-bit MMIO，`0x4000` (16 KiB) — 标准 HDA 控制器寄存器（CORB/RIRB、SDn 流 DMA、GCTL）。
- **BAR4 (`0x20`)**：64-bit MMIO，`0x200000` (2 MiB) — Intel ACE 1.5/2.0 DSP MMIO、IPC4 邮箱与 SRAM MemWin0–5。

macOS IOKit 的硬性约束是：**两个独立的 kext 不能同时对同一个 `IOPCIDevice` (`HDAS@1F,3`) 取得排他 `start()` / 匹配所有权**（若使用不同 `IOMatchCategory` 强行并发访问寄存器，会导致 CORB/RIRB、电源状态与中断竞态 panic）。

### 三种共存方案对比

| 方案 | 架构描述 | 优点 | 缺点 / 风险 | macOS 26 Tahoe 适用性 |
|---|---|---|---|---|
| **A. 内嵌 BAR4 子驱动（`VoodooHDA-SOF` 风格 fork）** | 在单一 `VoodooHDA` fork 内由 `VoodooHDADevice` 统一拥有 `HDAS@1F,3`，复用 BAR0 处理 ALC287，并在同一实例内通过 BAR4 子驱动引导 ACE DSP、创建 IPC4 管线，再注册独立 `IOAudioEngine` 采集流（参考 `new-green/VoodooHDA-SOF` 思路） | 无双 kext 所有权冲突；统一 D0/D3 电源与 MSI 中断分发；低延迟内核 DMA 直通 | 改动内核态代码量大；Tahoe `BL` 变体自带 `IOAudioFamily` 易与系统类冲突，而 `LE` 变体需写入 `/Library/Extensions` 并重建 AuxKC（依赖 `csr-active-config` 如 `0x0A43`），调试 panic 成本高 | **长期产品化首选**（需先在测试分区/双启动备份下完成） |
| **B. `IOUserClient` 桥 + 用户态 CoreAudio `AudioServerPlugIn`** | `VoodooHDA` 内核端仅增加极薄的受限 `IOUserClient`（暴露 BAR4 诊断快照、受控 IPC4 请求与 DMA 环形缓冲共享内存）；固件解析、拓扑构图、格式转换、降噪与 CoreAudio 设备发布均在用户态 `AudioServerPlugIn` 完成 | 协议/拓扑/DSP 逻辑崩溃只重启 `coreaudiod` 而非 kernel panic；易用 `lldb`/单元测试快速迭代；无需重启即可更新 HAL 插件 | 仍需修改内核态 kext 暴露安全的用户态边界（绝不可无校验开放任意 MMIO 写）；`AudioServerPlugIn` 需正确签名/权限及 `coreaudiod` 沙盒适配；端到端延迟略高 | **原型与实机首轮 bring-up 推荐方案** |
| **C. Boot-time / 独立预初始化 Handoff（UEFI/OpenCore 预加载 DSP）** | 在进入 macOS 前由 UEFI 阶段或单独工具加载固件并启动 DSP，macOS 侧只读采集缓冲 | macOS 内核无需实现完整 ROM 引导 | S3/S4 休眠唤醒后 DSP 掉电会丢失状态；与 `VoodooHDA` 的控制器复位 (`GCTL.CRST`) 极易互相踩踏；实机不可维护 | **不推荐**（仅适合一次性验证签名） |

### macOS 26 Tahoe 安全约束与分阶段 Bring-up 路线

1. **SIP / AuxKC / `IOAudioFamily`**：
   - 本机当前 `nvram.txt` 为 `csr-active-config = C%0a%00%00` (`0x0A43`)，允许未签名/未批准 kext，但**任何修改 `/Library/Extensions` 与 AuxKC 的操作都具有启动失败风险**。
   - **安全原则**：先保持 `VoodooHDA_BL` 仅通过 OpenCore EFI 注入（不碰 `/Library/Extensions` / AuxKC），以便异常时直接通过启动盘备份或 EFI 回滚恢复；仅在确认必须链接系统 `IOAudioFamily` 时才评估 `LE` 路线，并提前准备可回滚的 AuxKC 快照与另一块启动介质。
   - 另外，`legion.patch`（见 `WTLAudio-main`）指出了上游 `VoodooHDA` 3.7.0/3.7.1 `UserClient` 的 `SOUND_MIXER_NRDEVICES` 越界写缺陷——后续若基于 `VoodooHDA` fork 扩展 `IOUserClient`，**必须**合入完整边界检查与最小权限原则。
2. **推荐三阶段路线**：
   - **Phase 0（已完成 — 离线）**：完成 Windows 只读逆向（#7/#9）、提取并校验 `local-firmware/`、构建零硬件依赖的 C11 协议/解析/DMA/环形缓冲核心、`dmic_probe` 与单元测试。
   - **Phase 1（实机只读探测）**：在安全测试分支上给 `VoodooHDA` 增加**纯只读** BAR4 状态日志（仅读取 `HFDSSCS`、`HFIPCXTDR`、`HFIPCXIDR`、`DSP2CXCTL_PRIMARY`，不写任何寄存器），确认 Tahoe 下 `8086:7f50` 的实际 BAR4 物理/虚拟映射、上电初态及 `ACPI NHLT` 表是否存在 PCH PDM DMIC 描述符。
   - **Phase 2（受控原型 -> 完整采集）**：若目标 SKU 确实具备 PCH DMIC 或需要 SST Offload，优先用**方案 B**（薄 `IOUserClient` + `AudioServerPlugIn`）完成 FW 引导与 IPC4 握手抓包，验证通过后再决定是否收敛进**方案 A** 的内嵌 `IOAudioEngine`。

---

## 2. 硬件 Bring-up 状态机与协议映射

`dmic/include/dmic_macos_adapter.h` 以 `dmic_state_t` 严格约束转换顺序，任何越级调用均返回 `DMIC_ERR_NOT_READY`，硬件回调失败立即落入 `DMIC_STATE_ERROR` 并保存 `last_error`：

```mermaid
stateDiagram-v2
    [*] --> UNINITIALIZED
    UNINITIALIZED --> BAR4_MAPPED: map_bars() (BAR0=16KiB, BAR4=2MiB)
    BAR4_MAPPED --> DSP_RESET: reset_dsp() (HFDSSCS / DSP2CXCTL)
    DSP_RESET --> FW_LOADING: boot_fw() ($AE1+$CPD+CSS $MN2 DMA)
    FW_LOADING --> FW_READY: IPC4 NOTIFY_FW_READY
    FW_READY --> TOPOLOGY_READY: apply_topology() (OEC + INIT/BIND/LARGE_CONFIG)
    TOPOLOGY_READY --> STREAM_PREPARED: prepare() (128B aligned cyclic BDL)
    STREAM_PREPARED --> RUNNING: start() (SET_PIPELINE_STATE=RUNNING)
    RUNNING --> STREAM_PREPARED: stop() (PAUSE/RESET)
    RUNNING --> UNINITIALIZED: shutdown()
    STREAM_PREPARED --> UNINITIALIZED: shutdown()
    ERROR --> UNINITIALIZED: shutdown()
```

### 2.1 固件镜像选择与容器校验（来自 `@win-dmic-re` #9）

- **活跃驱动包**：`intcoed.inf_amd64_98e109786a536258`（`20.40.12741.9`，注册表 `BuildType=2` ⇒ **`qs`** 签名构建）。
- **主候选镜像**：`local-firmware/Fw/dsp_fw_mtl-s_qs.bin`（`768,216 B`，`$MN2` 版本 `20.40.3202.0`，CSS 日期 `2026-03-30`，SHA-256 `564af4cb14a6c678...`）。
  - 对比 `dsp_fw_mtl_qs.bin`：长度相同，全部 765 差异字节均位于 `0x0a74..0x0d77` 的 RSA-3072 公钥模数/签名块内，固件主体 `ADSP`（764,480 B）逐字节相同。
  - 伴随 DSP 库（`Libs/`）：`dsp_lib_{asrc,intel_wov,nld,whm}_mtl-s_qs.bin`。
- **容器结构（由 `dmic_fw_manifest.c` 严格越界校验）**：
  - `0x000000`: `$AE1` 扩展头（`ext_hdr_len = 0x8d8`, `ver = 1`, `26` 个可变长 UUID 元素，精确遍历至 `0x8d8`）
  - `0x0008d8`: `$CPD` 目录（`ADSP`, `nmod = 3`: `ADSP.man` @ `0x9f4` 1,112 B, `ADSP.met` @ `0xe4c` 72 B, `ADSP` @ `0xe98` 764,480 B）
  - `0x0009f4`: CSS 头（`header_type = 4`, `vendor_id = 0x8086`, `date_bcd = 0x20260330`）+ `$MN2` @ `0xa10` + RSA-3072 公钥模数 @ `0xa74`（384 B）、指数 `65537` @ `0xbf4`、签名 @ `0xbf8`（384 B）
  - **待实机验证**：Arrow Lake-HX `8086:7f50` ROM 是否接受 `dsp_fw_mtl-s_qs.bin` 的 QS 签名，以及是否需要额外的 IMR/Host DMA 代码加载器窗口设置。

### 2.2 BAR4 寄存器偏移与 IPC4 握手

来自 `IntcOED.sys` `20.40.12741.9` `PAGE` RVA `0x112b11..0x112c79`（已编码进 `dmic/include/dmic_ipc4.h`）：

| BAR4 偏移 | 名称 | 证据等级 |
|---|---|---|
| `0x001000` | `MTL_HFDSSCS`（DSP 子系统电源/状态） | 偏移已验证；名称交叉参考 SOF `mtl.h` |
| `0x073200` / `0x073204` | `HFIPCXTDR` / `+4`（TX 门铃与扩展字） | 偏移已验证；名称交叉参考 |
| `0x073210` / `0x073214` | `HFIPCXIDR` / `+4`（Host→DSP 门铃与扩展字） | 偏移已验证；名称交叉参考 |
| `0x073228` | `HFIPCXCTL`（IPC 中断控制） | 偏移已验证；名称推断 |
| `0x073300` / `0x073380` | IPC 邮箱窗口 A / B（各 128 B） | 偏移已验证；方向待实机/SOF 核对 |
| `0x178d00` / `0x178d04` / `0x178d50` | `MTL_DSP2CXCTL_PRIMARY_CORE`（主核复位/控制） | 偏移已验证；名称交叉参考 |
| `0x180000`..`0x1a8000` | SRAM `MemWin0..5`（大小 `0x2000`/`0x1000`/`0x8000`/`0x8000`/`0x2000`） | 偏移与前 5 窗口大小已验证 |
| `0x001140`, `0x00114c`, `0x001c20`, `0x001d10[4]`, `0x024000`, `0x162040`, `0x162080`, `0x162088`, `0x163200`, `0x163218`, `0x163220`, `0x17d810` | 未命名 ACE 寄存器 | 仅偏移在 `IntcOED.sys` 验证，位语义未知 |

**IPC4 编码说明**：`dmic_ipc4.{h,c}` 实现 64 位头打包（`target[30]`, `dir[29]`, `type[28:24]`, `low24[23:0]` + `extension[31:0]`）与类型化载荷编解码。**注意**：具体消息枚举序号（如 `CREATE_PIPELINE=17`, `INIT_INSTANCE=0`, `LARGE_CONFIG_SET=4`, `FW_READY=8`）取自公开 Intel/SOF IPC4 头规范，**尚未与实机 `dsp_fw_mtl-s_qs.bin` 应答报文核对**。

### 2.3 拓扑、PDM 网关与 DMA/PCM 桥接

- **二进制拓扑 `IntcOEDTopology.oec`**：精确 `58,449 B = 17 + 32×1652 + 32×174`；`dmic_topology.c` 已解析并定位 `Path[27]` (`Capture link speech DMIC`: `eWhmModule -> eCopierModule`) 与 `Stream[16,18,20]`（`eLinkPDM`, pipes 3/5）。
- **缺失参数警示**：`.oec`/`.xml` 不含 PDM 时钟、通道数、位深与采样率（PCH-DMIC 机型由 ACPI `NHLT` 提供），因此 `dmic_pdm_gateway_cfg_t` 严格参数化；`dmic_pdm_gateway_default_proto()`（2ch / 48 kHz / 24-in-32 / MCLK 24.576 MHz / PDM 3.072 MHz）明确标注为**临时占位配置**，且其 32 B 序列化格式为原型布局，**不可直接下发实机固件**。
- **DMA & 缓冲 & CoreAudio 桥**：
  - `dmic_dma.c` 构建 16 B/项、128 B 地址/长度对齐、含 IOC 标记的循环 HDA/ACE BDL 描述符，并以无溢出差值追踪 `DPIB`/`SDnLPIB` 环绕。
  - `dmic_ringbuf.c` 提供 C11 `<stdatomic.h>` acquire/release 无锁有界 SPSC 环形缓冲（零堆分配、整帧防撕裂、overrun/underrun 计数）。
  - `dmic_pcm.c` 支持 S16 / S24_3LE / S24_4LE_LSB / S24_4LE_MSB / S32 / F32 转换、声道重映射与纯整型电平统计；其中整数路径无浮点指令，F32 路径专供 `IOAudioEngine::convertInputSamples` 或用户态 `AudioServerPlugIn`。
  - `dmic_adapter_pull_audio()` 在部分/全部欠载时自动补零静音，防止实时音频输出陈旧数据。

---

## 3. 诚实状态矩阵（离线已验证 vs 待实机验证）

| 组件 / 能力 | 状态 | 证据 / 限制说明 |
|---|---|---|
| Windows 11 音频拓扑与内置麦真实路径确认 | **已验证** | `#7` Hive 解析：`IntcDMic` 未枚举，内置麦为 ALC287 NID 18 (`rtmicarwave`) |
| `dsp_fw_mtl-s_qs.bin` 固件选型依据与差异对比 | **离线已验证** | `#9` + `parse_fw_manifest.py`；仅 RSA-3072 块 765 B 差异 |
| `dmic_types` / `dmic_ipc4` / `dmic_dma` / `dmic_ringbuf` / `dmic_pcm` | **离线实现 + 单元测试通过** | `clang -std=c11 -Wall -Wextra -Werror -Wpedantic -Wshadow -Wconversion` 零警告，含多线程 SPSC 压测 |
| `dmic_fw_manifest`（`$AE1`/`$CPD`/CSS `$MN2`/RSA-3072 解析与防畸形） | **离线实现 + 真实镜像校验通过** | 合成合法/截断/越界/坏厂商/坏日期/坏指数用例 + 实测 `local-firmware/Fw/dsp_fw_mtl-s_qs.bin` |
| `dmic_topology`（`.oec` v1 解析 + 参数化 PDM 配置原型） | **离线实现 + 真实 `.oec` 校验通过** | 精确匹配 58,449 B 及 `Path[27]`/`Stream[16,18,20]`；PDM 序列化格式为原型占位 |
| `dmic_macos_adapter` 状态机与 `dmic_probe` CLI | **离线干跑验证通过** | 仅通过 `dmic_stub_hw_ops()` 做内存模拟；未触碰任何硬件 |
| BAR4 MMIO 实机读取、电源/复位 (`HFDSSCS`/`DSP2CXCTL`) | **未实现 / 待实机** | 需先完成只读探测与寄存器位语义核实 |
| HDA Code Loader DMA 引导 `dsp_fw_mtl-s_qs.bin` 与 ROM 验签 | **未实现 / 待实机** | 未在 Arrow Lake-HX 硬件上执行过 |
| IPC4 枚举值与 `dsp_fw_mtl-s_qs.bin` 实机应答一致性 | **待实机验证** | 当前按公开 SOF IPC4 规范定义 |
| 真实 DMIC / SST Offload 录音并输出至 CoreAudio | **未完成（不可声称可用）** | 本机内置麦实际应先通过 ALC287 / `VoodooHDA_BL` 修复验证 |
| 本机 ACPI `NHLT` 表导出与未命名 BAR4 寄存器语义确认 | **待实机 / 后续逆向** | 需在目标机导出 `NHLT` 并与 Linux SOF 源码核对 |
