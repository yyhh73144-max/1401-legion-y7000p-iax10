# LegionMonitor

适用于 Lenovo Legion Y7000P 2025 (`IAX10`) 的原生 macOS（Swift 6 / SwiftUI / AppKit / Charts / SQLite3）系统与电源监控应用。

## 核心能力

- **全硬件域真实功耗采集**
  - **CPU 封装 (`PKG`) / 核心 (`IA / PP0`) / 核显 (`GPU 0 / PP1`) / `Uncore` 估算**：非 root 通过 `/usr/lib/libIOReport.dylib` (`pmtelemetry_cpu/msr`) 读取 Intel RAPL 能耗计数器（含 32 位回绕保护），缺失时回退 `LegionECMode` / `LegionCpuPower`。
  - **独显 (`GPU 1`: RTX 5060)**：`D3cold` / `off` 态永不探测并上报 `0.0 W`；混合无头 RTD3 模式下仅在 `D0` 且存在其他活跃 `IOUserClient` 时执行 2s 节流的单次 `NV00DE`（RUSD）短读（实测 `12.1 ms`）后立即关闭，绝不常驻 `NVRMUserClient` 干扰 0W 休眠；独显直连或外接直出保持常驻共享映射。
  - **电池净功率**：`AppleSmartBattery` 实时电压/有符号电流（充电正、放电负），对齐 `IOPowerSources` 显示百分比。
- **视图边界清晰**：`性能` 页面保持 **100% 只读**，双显模式下左侧拆分为独立 `GPU 0`（核显）与 `GPU 1`（独显）视图；性能模式、充电保护（`~80%` / `100%`）、风扇策略、`xeflip` 与独显分流名单统一收口在 `电源与电池` 页与菜单栏弹窗。
- **免密白名单控制**：一次性授权安装 `/usr/local/libexec/legion-ctl` 与 `/etc/sudoers.d/legion-monitor`（经 `visudo -cf` 校验与参数正则/白名单过滤）。
- **历史回溯**：SQLite3 WAL 保存最近 30 天采样（含 `cpu_w`、`igpu_w`、`gpu_w`、`bat_w`、`gpu_t`、`gpu_u` 及峰值进程快照），兼容旧库自动 `ALTER TABLE` 迁移。

## 构建与测试

```bash
# 依赖：macOS Command Line Tools；若需编译 NV00DE RUSD 桥接，请确保存在 open-gpu-kernel-modules-620.70.06 头文件
# （默认 ~/1401-gpu-tuning/src/open-gpu-kernel-modules-620.70.06，可用 LEGION_OGKM_DIR 覆盖）
bash ./build.sh --build-only
# 或直接运行单测、签名并安装到 /Applications/LegionMonitor.app
bash ./build.sh
```
