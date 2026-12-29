# 微信麦克风权限（TCC）与 Win ↔ Ctrl 键位互换

## 1. 微信无法访问麦克风 / 隐私列表为空

### 根因
- 微信本体（`com.tencent.xinWeChat`）签名正常（Tencent Developer ID），包含 `NSMicrophoneUsageDescription` 与 `com.apple.security.device.audio-input = true`。
- 实测 `tccd` 日志报：
  `Policy disallows prompt for Sub:{com.tencent.xinWeChat} ... access to kTCCServiceMicrophone denied`
- 原因：`1401` / NullMoth 旧模式在 `boot-args` 中保留了 `amfi_get_out_of_my_way=0x1 amfi=0x80 ipc_control_port_options=0` 并启用了 `AMFIPass.kext`，导致全局代码签名校验被关闭，macOS TCC 拒绝弹出权限申请框。

### 解决方式（已实机验证）
1. 先确认本机 `NMTrust` 已就绪：
   ```bash
   sysctl debug.nmtrust_routed debug.nmtrust_hashes debug.nmtrust_allowed
   ```
   （本机实测：`routed=2`、`hashes=16`、`allowed=726`。）
2. 打开 `/Applications/1401.app` → `This Mac` 顶部点击 **`Switch code signing on`**，按提示授权并重启。
   - `1401` 会自动移除 `amfi_get_out_of_my_way=0x1`、`amfi=0x80`、`ipc_control_port_options=0` 并关闭 `AMFIPass.kext`（改由 `NMTrust` 仅放行驱动自身文件）。
   - **切勿**手工单独删那三个启动参数，以便 `1401` 可随时一键切回（`Code signing` → `Switch off`）。
3. 重启后打开微信发起语音/录音，即可正常弹出权限框并出现在「系统设置 → 隐私与安全性 → 麦克风」。
   - 若本机存在多份 `WeChat.app`（例如桌面与 `/Applications`），建议统一从 `/Applications/WeChat.app` 启动。

## 2. Win（Command ⌘）与 Ctrl（Control ^）互换

- 已确认 `VoodooPS2Keyboard` 默认 `Swap command and option = No`、`Swap capslock and left control = No`。
- 采用 `hidutil` + 用户 LaunchAgent（`~/Library/LaunchAgents/local.swap-win-ctrl.plist`）互换左右两对修饰键：
  - `0x7000000E0` (`Left Ctrl`) ↔ `0x7000000E3` (`Left Win / Command`)
  - `0x7000000E4` (`Right Ctrl`) ↔ `0x7000000E7` (`Right Win / Command`)

### 安装与卸载
```bash
# 安装并立即生效（无需重启，登录后自动生效）
./keyboard/install-win-ctrl-swap.sh

# 卸载并恢复默认
./keyboard/uninstall-win-ctrl-swap.sh
```

> **注意**：不要再在「系统设置 → 键盘 → 修饰键」里重复互换 Control 和 Command，否则会二次反转回到原样。
