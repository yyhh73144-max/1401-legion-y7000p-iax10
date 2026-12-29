# 04 - Intel ACE DSP 固件容器与拓扑分析

> 依据：`local-firmware/`（由 `dmic/tools/extract_firmware.py` 从只读 `/Volumes/Win11Pro X64` 提取，已通过 SHA-256 校验）与 `dmic/firmware-manifest.json`。
> 本仓库**不包含**任何专有 Intel/Realtek 二进制文件；本文仅记录元数据、结构格式与校验摘要。

## 1. 固件镜像盘点与 SHA-256

### 1.1 活跃包（`intcoed.inf_amd64_98e109786a536258`, `20.40.12741.9`, `BuildType=2 / qs`）

| 文件（DriverStore 相对路径） | 大小 (B) | SHA-256（前 16 / 全值见 `dmic/firmware-manifest.json`） | CSS 日期 | `$MN2` 版本 | 默认提取 |
|---|---:|---|---|---|---|
| `Fw/dsp_fw_mtl-s_qs.bin` | 768,216 | `564af4cb14a6c678...` | `2026-03-30` | `20.40.3202.0` | **是（主固件）** |
| `Fw/dsp_fw_mtl_qs.bin` | 768,216 | `1bf40a0651e2f4b1...` | `2026-03-30` | `20.40.3202.0` | 否（可选参考） |
| `Topology/IntcOEDTopology.oec` | 58,449 | `823244bf91d4d24b...` | — | v1 二进制 | **是（活跃拓扑）** |
| `Topology/IntcOEDTopology.xml` | 48,978 | `82d76a1bf12917a3...` | — | v2.1 / `20.00.12741.9` | **是（伴随 XML）** |
| `Libs/dsp_lib_asrc_mtl-s_qs.bin` | 73,836 | `79730d67a34d8669...` | `2026-03-30` | `20.40.3202.0` | **是** |
| `Libs/dsp_lib_intel_wov_mtl-s_qs.bin` | 102,524 | `c5c3a30f20a55f10...` | `2026-03-30` | `20.40.3202.0` | **是** |
| `Libs/dsp_lib_nld_mtl-s_qs.bin` | 57,428 | `d5c2fd3b534102a5...` | `2026-03-30` | `20.40.3202.0` | **是** |
| `Libs/dsp_lib_whm_mtl-s_qs.bin` | 110,720 | `7a5294a7acfefbf6...` | `2026-03-30` | `20.40.3202.0` | **是** |

### 1.2 旧版参考包（`intcoed.inf_amd64_7dc2fb71793c1221`, `20.40.12446.9`, `release`）

- `Fw/dsp_fw_mtl-s_release.bin`：776,500 B，SHA-256 `e0887c1e410bb60f...`，CSS 日期 `2025-11-24`，`$MN2` 版本 `20.40.2021.7`。
- `Fw/dsp_fw_mtl_release.bin`：776,500 B，SHA-256 `d6d122ed207b6529...`，CSS 日期 `2025-11-24`，`$MN2` 版本 `20.40.2021.7`。
- `Topology/IntcOEDTopology.oec`（58,449 B，`08448a93651becd8...`）与 `.xml`（48,596 B，`96a50f53237115db...`）。
- 未被默认提取，可通过 `extract_firmware.py --verify-only --include-optional` 校验。

## 2. `$AE1` / `$CPD` / CSS `$MN2` 容器解析（已验证）

用 `dmic/tools/parse_fw_manifest.py` 对 `dsp_fw_mtl-s_qs.bin` 解析结果：

```text
Offset 0x000000: $AE1 扩展头 (ext_hdr_len = 0x8d8 = 2264 B, header_version = 1, ext_count = 26)
                 26 个可变长 UUID 描述元素恰好遍历至 0x8d8（含模块 UUID 与加载/属性字段）
Offset 0x0008d8: $CPD 包目录 (name='ADSP', nmod=3, hver=2, ever=1, hdr_len=20, cksum=0x80)
  [0] ADSP.man   rel=0x11c (file 0x0009f4), len=1,112 B (0x458)  -- CSS + $MN2 + RSA-3072 签名
  [1] ADSP       rel=0x5c0 (file 0x000e98), len=764,480 B (0xbaa40) -- 固件代码/数据镜像
  [2] ADSP.met   rel=0x574 (file 0x000e4c), len=72 B (0x48)      -- 元数据 (vendor word 0x80860030)
```

CSS 清单（`0x0009f4`）布局：
- `header_type = 4`，`header_len = 0xe1` dwords (900 B)，`header_version = 0x21000`，`vendor_id = 0x8086`，`date_bcd = 0x20260330`（`2026-03-30`），`total_size = 0x116` dwords (1,112 B)。
- `0x000a10` (`+0x1c`)：`$MN2` 标签，`u16[4]` @ `+0x08` = `20.40.3202.0`。
- `0x000a74` (`+0x80`)：**RSA-3072 公钥模数（384 B）**，`0x000bf4` 指数 **`65537` (`0x10001`, 4 B)**，`0x000bf8` **签名（384 B，结束于 `0x000d78`）**。

### 2.1 `dsp_fw_mtl-s_qs.bin` vs `dsp_fw_mtl_qs.bin` 关键差异（已验证）

使用 `parse_fw_manifest.py --diff`：
- 总长度完全相同（768,216 B）。
- **全部 765 个差异字节均位于 `0x000a74..0x000d77`（772 B 跨度）之内**，即 CSS 头的 **RSA-3072 模数 + 指数 + 签名块**！
- `$AE1` 扩展头、`$CPD` 目录、`ADSP.met` 及整个 764,480 B `ADSP` 固件主体**逐字节完全相同**。
- 含义：ROM 校验签名时会严格匹配平台 SKU 对应的 Intel 签名密钥；Arrow Lake-HX (`8086:7F50`) 为 MTL-S/ARL-S PCH 族，应使用 `dsp_fw_mtl-s_qs.bin`（**待实机启动验证**是否被硬件 ROM 接受，若被拒可对照测试 `dsp_fw_mtl_qs.bin` 与旧版 `release` 镜像）。

### 2.2 `$AE1` 内建模块 UUID 样本（前 15 个可解析项）

`parse_fw_manifest.py --json` 可导出全部 26 个 `$AE1` 元素；以下列出含模块 ID 的核心描述项：

- `0x060`: `39656eb2-3b71-4049-8d3f-f92cd5c43c09` (module_id=1)
- `0x0ec`: `3c56505a-24d7-418f-bddc-c1f5a3ac2ae0` (module_id=2)
- `0x1f0`: `9ba00c83-ca12-4a83-943c-1fa2e82f9dda` (module_id=3)
- `0x2c4`: `8a171323-94a3-4e1d-afe9-fe5dbaa4c393` (module_id=4)
- `0x320`: `61bca9a8-18d0-4a18-8e7b-2639219804b7` (module_id=9)
- `0x3a4`: `a8a0cb32-4a77-4db1-85c7-53d7ee07bce6` (module_id=11)
- `0x460`: `32fe92c1-1e17-4fc2-9758-c7f3542e980a` (module_id=12, load_hint=`0x5d0000`)
- `0x4bc`: `64ce6e35-857a-4878-ace8-e2a2f42e3069` (module_id=6)
- `0x530`: `a0d88b77-92dc-41fd-a47b-b4089eafa724` (module_id=9, load_hint=`0x5d0000`)
- `0x58c`: `e61bb28d-149a-4c1f-b709-46823ef5f5ae` (module_id=7)
- `0x5e8`: `33441051-44cd-466a-83a3-178478708aea` (module_id=31)
- `0x644`: `b9b2b0ad-686f-45b8-b5cf-513d857d7322` (module_id=29)
- `0x808`: `46cb87fb-d2c9-4970-96d2-6d7e614bb605` (module_id=10, load_hint=`0x5d0000`)
- `0x87c`: `99f7166d-372c-43ef-81f6-22007aa15f03` (module_id=30)

（注：元素 `0x28` 字节固定长度项为平台/特性能力 GUID 标签，非模块代码段。）

## 3. `IntcOEDTopology.xml` 拓扑图解析（已验证）

根节点：`<Topology Version="2.1" BuildVersion="20.00.12741.9" PlatformName="MTL">`，共 **31 条 Path (`Idx 0..30`)**、**21 条 Stream (`Idx 0..20`)**。

### 3.1 管道（Pipe）与模式（Mode）

- Render Pipes：`eIntcOERenderPipeSystem` (0)、`eIntcOERenderPipeOffload` (2)、`eIntcOERenderPipeLoopback` (3)、`eIntcOERenderPipeUltrasound` (4)
- Capture Pipes：`eIntcOECapturePipeSystem` (0)、`eIntcOECapturePipeWindowsVAD` (3)、`eIntcOECapturePipeUltrasound` (4)、`eIntcOECapturePipeContext` (5)
- Capture Modes：`RAW` (`9E90EA20-...`)、`DEFAULT` (`C18E2F7E-...`)、`COMMUNICATIONS` (`98951333-...`)、`SPEECH` (`FC1CFC9B-...`)、`DET0..DET3` (`117ED150..153-...`)

### 3.2 与 DMIC / PDM 相关的 Path 与 Stream

| 类别 | Idx | ID / Name | 节点链 / 连接 | Pipe |
|---|---|---|---|---|
| Path | 27 | `eIntcPathCaptureLinkSpeechDmic` (`Capture link speech DMIC`) | `eWhmModule` → `eCopierModule` | `LINK` (`CAPTURE`) |
| Path | 25 | `eIntcPathCaptureLink` (`Capture link`) | `eCopierModule` → `eAsrcModule(opt)` → `eFxModule(opt)` → `eCopierModule` | `LINK` (`CAPTURE`) |
| Path | 23 | `eIntcPathCaptureKpb` (`Capture KPB`) | `eCopierModule` → `eAecModule` → `eKpbModule` | `OTHER` (`CAPTURE`) |
| Stream | 16 | `eIntcStreamCaptureWindowsVADDmic` | `Link=eLinkPDM`, `HandlePath=eIntcPathCaptureWindowsVAD` | `eIntcOECapturePipeWindowsVAD` (3) |
| Stream | 18 | `eIntcStreamCaptureAcaDmic` | `Link=eLinkPDM`, `HandlePath=eIntcPathCaptureAcaDetection` | `eIntcOECapturePipeContext` (5) |
| Stream | 20 | `eIntcStreamCapturePassiveDetectorDmic` | `Link=eLinkPDM`, `HandlePath=eIntcPathCapturePassiveDetector` | `eIntcOECapturePipeContext` (5) |

其余核心音频流：
- Render：`Legacy` (0)、`Chained` (1)、`System` (2)、`Offload` (3)、`Ultrasound` (4)、`ActiveDetector` (5)、`SdcaUltrasound` (6)、`Loopback Post` (7)、`Loopback Pre` (8)
- Capture：`Legacy` (9)、`Chained` (10)、`System` (11)、`Ultrasound` (12)、`ActiveDetector` (13)、`SdcaUltrasound` (14)、`WindowsVAD` (15)、`Aca` (17)、`PassiveDetector` (19)

**说明**：`IntcOEDTopology.xml` 与 `.oec` 仅定义拓扑图结构与模块类型，**不包含**硬件 DMIC PDM 时钟/采样率/位深/通道数（这些由平台 `NHLT` / 驱动动态下发给 `eCopierModule` 网关）。

## 4. `IntcOEDTopology.oec` 二进制格式逆向（已验证，逐字节匹配）

文件大小：**58,449 B**，未加密、未压缩，定长结构体数组：

```text
Offset 0x0000 (17 B)  Header:
  u8  version            = 1
  u8  reserved           = 0
  u8  max_paths          = 32 (0x20)
  u8  max_nodes_per_path = 8  (0x08)
  u8  max_streams        = 32 (0x20)
  u8  dims[3]            = [8, 8, 8] (推断为 max_conns / max_in_modes / max_out_modes)
  u8  pad                = 0
  u32 num_streams        = 21 (0x15)
  u32 num_paths          = 31 (0x1f)

Offset 0x0011 (52,864 B) Path[32]:  stride = 0x674 (1,652 B)
  char name[64]          -- 与 XML Path/@Name 逐一一致（Path[24] 为空）
  u8   meta/nodes[1588]  -- 前 8B 为方向/HostLink/Caps 位标志与节点数，后续为定长节点槽位

Offset 0xce91 (5,568 B)  Stream[32]: stride = 0xae (174 B)
  char name[64]          -- 与 XML Stream/@Name 对应（如 'Render legacy', 'Capture Windows VAD pin DMIC'）
  u8   meta[110]         -- StreamType / HandlePath 索引 / 连接表
```

校验等式：`17 + 32 × 1652 + 32 × 174 = 17 + 52864 + 5568 = 58449`（**100% 精确等于文件长度**）。`parse_topology.py` 交叉校验结果：`path_name_mismatches = 0`。

## 5. 工具与 CLI 契约

- `python3 dmic/tools/extract_firmware.py [--source <win-mount>] [--dest <dir>] [--manifest <path>] [--check] [--verify-only] [--include-optional] [--quiet]`
  - 默认提取 7 个活跃文件（共 ~1.22 MB）至 `local-firmware/{Fw,Topology,Libs}/`。
  - `--check`：只读校验 `--dest` 与 `dmic/firmware-manifest.json` 大小和 SHA-256。
  - `--verify-only`：只读校验 `--source` DriverStore 与清单，不写入磁盘。
- `python3 dmic/tools/parse_fw_manifest.py <fw.bin...> [--json] [--diff]`
- `python3 dmic/tools/parse_topology.py --xml <file> --oec <file> [--json]`
- `python3 dmic/tools/inspect_pe.py <driver.sys> [--strings <regex>] [--imm32 <hex,...>] [--disasm <s:e>] [--json]`
