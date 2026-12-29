# Intel ACE 1.5/2.0 (8086:7f50) SST/OED DMIC 适配原型

> **重要硬件结论（来自 Windows Hive 逆向 `#7`）**：
> 在本机 **Lenovo Legion Y7000P 2025 IAX10**（Core Ultra 7 255HX / `8086:7f50` / PCI 子系统 `17aa:3d73` / Codec 子系统 `17aa:3908`）上，Windows 11 **并未枚举 `IntcDMic` (`VEN_8086&DEV_AE20`)**，实际内置麦克风阵列为挂在 **Realtek ALC287 NID 18 (`0x90a60140`)** 上的 `rtmicarwave`，而 `IntcOED` 负责 ALC287 的 SST Offload。
> 因此，本模块是面向 `8086:7f50`（MTL-S/ARL-HX 类 ACE 1.5/2.0 DSP）的**离线可编译、可单元测试的协议与捕获管线原型**，供后续 SST Offload 研究、其他采用 PCH DMIC 的 Arrow Lake-HX SKU、或可选 DSP 侧适配复用。**它目前不包含可直接加载进 macOS 26 内核的 MMIO/DMA 驱动，也不能宣称已可在实机录音。**

详细架构、与 `VoodooHDA_BL` 的 PCI/BAR4 共存设计、状态机与诚实状态矩阵见 [05-dmic-architecture.md](../docs/05-dmic-architecture.md)。

## 目录结构

- `include/` & `src/`（零动态分配优先、严格 C11 `-Wall -Wextra -Werror -Wpedantic -Wshadow -Wconversion`）：
  - `dmic_types.{h,c}`：错误码、GUID/UUID 解析与格式化、端序/对齐安全读写与溢出保护。
  - `dmic_ipc4.{h,c}`：Intel ACE BAR4 偏移常量（来自 `IntcOED.sys` `20.40.12741.9` RVA `0x112b11..0x112c79`）与 IPC4 64 位消息头/类型化载荷编解码器（`CREATE_PIPELINE`, `SET_PIPELINE_STATE`, `INIT_INSTANCE`, `BIND`/`UNBIND`, `LARGE_CONFIG_GET`/`SET`, `MODULE_MSG`, `NOTIFICATION`, `REPLY`）。
  - `dmic_fw_manifest.{h,c}`：`$AE1` / `$CPD` / CSS `$MN2` / RSA-3072 签名固件容器严格越界校验解析器。
  - `dmic_topology.{h,c}`：`IntcOEDTopology.oec` v1 二进制拓扑解析器（精确 58,449 B 校验）与参数化 PDM DMIC 网关配置编码器。
  - `dmic_dma.{h,c}`：HDA/ACE 16B BDL 环形描述符构建/校验器与 DPIB/LPIB 环绕位置追踪器。
  - `dmic_ringbuf.{h,c}`：C11 原子操作无锁有界 SPSC PCM 采集环形缓冲（零堆分配）。
  - `dmic_pcm.{h,c}`：S16 / S24_3LE / S24_4LE_LSB / S24_4LE_MSB / S32 / F32 转换、声道重映射与整型电平统计。
  - `dmic_macos_adapter.{h,c}`：`dmic_hw_ops_t` 硬件抽象 vtable、严格状态机与 CoreAudio 拉取桥接桩。
  - `dmic_probe.c`：离线干跑 CLI（只读校验 `local-firmware/` 并执行内存模拟，不触碰 PCI/MMIO/kext）。
- `tests/test_dmic.c`：全模块单元测试（含异常/截断/溢出注入与多线程 SPSC 压测）。
- `Makefile`：`all` / `test` / `probe` / `clean`。
- `tools/` & `firmware-manifest.json`：由逆向提取流程维护的 Python 脚本与元数据清单（仓库不含任何专有 `.bin`/`.sys`/`.oec` 文件）。

## 构建与测试

```bash
make -C dmic clean all test
```

若 `local-firmware/` 尚未提取，先执行：

```bash
python3 dmic/tools/extract_firmware.py --source "/Volumes/Win11Pro X64" --dest local-firmware
make -C dmic probe
```

## 与 `VoodooHDA_BL` 并存边界

- `HDAS@1F,3` (`8086:7f50`, class `0x040100`) 已被 `VoodooHDA_BL` 绑定（`BAR0=0x4000`, `BAR4=0x200000`）；两个独立 kext 无法同时拥有同一个 `IOPCIDevice`。
- 本目录当前产物为**用户态静态库 `build/libdmic_core.a` + 干跑工具 `build/dmic_probe`**，不会修改 `/Library/Extensions`、AuxKC、OpenCore EFI 或任何实机硬件状态。
