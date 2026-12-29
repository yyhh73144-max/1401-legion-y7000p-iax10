# VoodooI2C 2.9.1 S3 Wake Spinlock Deadlock — Forensic Root-Cause Proof & Staged Fix Report

**Target Machine**: Lenovo Legion Y7000P 2025 (IAX10, Intel Core Ultra 7 255HX / Arrow Lake-HX, 800-series PCH LPSS I2C `8086:7f4c` `I2C0@15` + `8086:7f4d` `I2C1@15,1`, `ELAN06FA` `04f3:327e` touchpad, macOS 26.7.3 `25G342`, XNU `25.6.0` `xnu-12377.161.15.701.48~2/RELEASE_X86_64`).  
**Crash Evidence**: `/Library/Logs/DiagnosticReports/Retired/Kernel-2026-12-29-081658.panic` (incident `93C2A7BE-4EF3-40DB-9099-7B07C397EC05`).  
**Scope**: **STAGING ONLY** under `${POLISH_DIR:-$HOME/1401-legion-polish}/voodooi2c-sleep-fix/`. Live `/Volumes/OCBOOT`, `/Library/`, `AuxKC`, `pmset`, NVRAM, and `$HOME/1401-legion-trackpad/` were **not modified**.

---

## 1. Executive Summary

Disassembly of XNU 25.6.0 (`BootKernelExtensions.kc`), live `VoodooI2C.kext` 2.9.1, and live `ioreg -p IOPower` proved that the S3 wake kernel panic (`Kernel-2026-12-29-081658.panic`, **5.052 s after S3 wake**) was caused by **three interlocking defects** in `VoodooI2C/VoodooI2C/VoodooI2CController/VoodooI2CControllerDriver.cpp`:

1. **Defect #1 (Primary P0 Trigger — Use-After-Free & Lock Type Confusion on `I2C0@15`)**:  
   `VoodooI2CControllerDriver::start()` calls `PMinit()`, `nub->joinPMtree(this)`, and `registerPowerDriver(...)` **before** `startI2CInterrupt()`. On this Arrow Lake laptop, `I2C0@15` (`8086:7f4c`) has `IOInterruptSpecifiers = ()`, so `startI2CInterrupt()` fails (`kIOReturnNoInterrupt`). The failure handler calls `releaseResources()`, which calls `IOLockFree(i2c_bus_lock)` **without zeroing `i2c_bus_lock` and without calling `PMstop()`**.  
   - Live `ioreg -p IOPower` confirms `I2C0`'s failed `VoodooI2CControllerDriver` (`id 0x1000003cb`, `!registered, !matched, active, retain 4`) remains alive in the `IOPower` tree right now, holding a **dangling pointer** into `data.kalloc.16`.  
   - In XNU 25.6.0, `site.lck_mtx_t` (size 16) and `site.lck_spin_t` (size 8 → 16-byte slot) share the **identical `KT_DATA_ONLY` kalloc_type signature (`0xffffff8000c53258`)** and **`data.kalloc.16` bucket**. Immediately after `I2C0` frees `i2c_bus_lock`, `I2C1@15,1` allocates `IOSharedInterruptController::controllerLock` (`lck_spin_t`) at the **exact same address (`0xffffff99e3323410`)**.  
   - On S3 wake, `IOPower` invokes `I2C0`'s zombie `setPowerState(1)` → `IOLockLock(dangling_i2c_bus_lock)` → `_lck_mtx_lock` writes `0x02000000` (`LCK_MTX_MLOCKED_MSK`) at `+0x00` and `current_thread()->ctid` (`0x000c462c`) at `+0x04` → combined 64-bit little-endian value **`0x000c462c02000000`** (`0xc462c02000000`) directly into `I2C1`'s live `IOSharedInterruptController::controllerLock`!  
   - While CPU 0 is still inside `I2C0`'s `toggleBusState(1)` holding that clobbered lock, GSI `0x21` (`I2C1`) interrupts CPU 0. `IOSharedInterruptController` attempts `lck_spin_lock(0xffffff99e3323410)`, sees `0x000c462c02000000` (non-zero and not equal to `current_thread` `0xffffff8b82ac44f8`), spins with interrupts disabled (`cli`) for **5.000009 s** (`14,400,025,836` TSC ticks @ 2.88 GHz) waiting for the interrupted thread underneath on the **same CPU 0**, and panics with `lock owner thread=0xc462c02000000, lock owner active on CPU -1`.  
   - **Critical insight**: Even without `handleInterrupt()` calling `nub->disableInterrupt(0)`, `IOSharedInterruptController::handleInterrupt()` itself acquires `controllerLock` at `+0xcf` (`0xffffff8000afeecf`) on every GSI `0x21` interrupt — so fixing *only* `handleInterrupt()` without fixing Defect #1 would **still have panicked on the next S3 wake**.

2. **Defect #2 (Primary-IRQ Spinlock Contention & `stopI2CInterrupt()` Race in `handleInterrupt()`)**:  
   `VoodooI2CControllerDriver::handleInterrupt()` runs in direct hardware interrupt context and unconditionally calls `nub->disableInterrupt(0)` at entry and `nub->enableInterrupt(0)` at exit. Disassembly of `IOSharedInterruptController::{disableInterrupt, enableInterrupt}` proves that inside primary IRQ context these calls **never touch the IO-APIC mask**, solely acquire `controllerLock` twice per IRQ, and actively **undo** a concurrent `stopI2CInterrupt()->disableInterrupt(0)` from another CPU.

3. **Defect #3 (S3 Wake Hardware IRQ Storm Ordering in `setPowerState()`)**:  
   On wake, `setPowerState(1)` calls `toggleBusState(kVoodooI2CStateOn)` (`DW_IC_ENABLE = 1`) **before** `initialiseBus()` (which immediately turns `DW_IC_ENABLE = 0` again) and **before** `toggleInterrupts(kVoodooI2CStateOff)` (`DW_IC_INTR_MASK = 0`). After S3 + `skylakeLPSSResetHack()`, DesignWare `DW_IC_INTR_MASK` resets to hardware default **`0x08FF`** (`M_TX_EMPTY` bit 4 unmasked), immediately asserting level-triggered GSI `0x21` the instant `DW_IC_ENABLE` is set to `1`. Sleep (`setPowerState(0)`) and transfer teardown (`prepareTransferI2C()`) also omitted explicit `DW_IC_INTR_MASK = 0` + `DW_IC_CLR_INTR` silencing.

### Staged Deliverables

| Path | Purpose | Verification |
|---|---|---|
| `patches/voodooi2c-wake-irq-deadlock.patch` | Minimal 186-line patch against `VoodooI2C 2.9.1` (`VoodooI2CControllerDriver.cpp` only; zero `.hpp` changes) | Applies cleanly with `patch -p1 --forward` (0 fuzz) |
| `build-voodooi2c.sh` | Reproducible CLT + `MacKernelSDK` build script with pinned tarball SHA-256 & 6 offline gates | `/bin/bash -n` OK; clean compile (`0` warnings); all 6 gates PASS |
| `staged/VoodooI2C.kext` | Drop-in patched `VoodooI2C.kext` (v2.9.1, UUID `64764D3B-395B-36F6-8F30-6A7FAADBF1C7`) | `308/308` exports, `12/12` `sizeof` & vtable match, `0` `___x86_return_thunk`, `0` unresolved via `kmutil libraries`, byte-identical `Contents/PlugIns/` |
| `staged/SHA256SUMS` | Deterministic SHA-256 manifest for all 11 files in `staged/VoodooI2C.kext` | Verified via `shasum -a 256 -c SHA256SUMS` |
| `apply-voodooi2c-fix.sh` | Staged atomic installer (`--dry-run`, SHA-256 verified backup before swap) | `/bin/bash -n`, live `--dry-run` (OCBOOT untouched), mock-EFI apply + idempotency PASS |
| `rollback-voodooi2c-fix.sh` | SHA-256 verified backup restorer (`--dry-run`, rejects tampered backups) | `/bin/bash -n`, mock-EFI rollback + tamper rejection PASS |

---

## 2. Root-Cause Proof: `Kernel-2026-12-29-081658.panic`

### 2.1 Exact Panic Metadata & Timing

From `/Library/Logs/DiagnosticReports/Retired/Kernel-2026-12-29-081658.panic`:

- **Panic string**:  
  `panic(cpu 0 caller 0xffffff80134cb051): Spinlock[0xffffff99e3323410] timeout after 14400025836 ticks ;lock owner thread=0xc462c02000000, current_thread: 0xffffff8b82ac44f8, lock owner active on CPU -1, start time: 11880836859, now: 26280862695, timeout: 1440000000 @locks_i386.c:487`
- **KernelCache slide**: `0x0000000013000000`
- **Timings**:
  - `Sleep`: `0x00000485da51ca59` (`4972.939955 s`)
  - `Wake`: `0x00000485e861d9a4` (`4973.175888 s`)
  - `Uptime` (panic): `0x00000487157dcaa8` (`4978.227661 s`) → **5.051773 s after Wake**
  - Spinlock spin duration: `26280862695 - 11880836859 = 14,400,025,836` TSC ticks @ `machdep.tsc.frequency = 2,880,000,000 Hz` = **5.000009 s**
  - Deadlock start: **51.76 ms after Wake** (`4973.227652 s`), directly during `IOPMrootDomain` S3 resume.
- **Zone map**: `. DATA : 0xffffff99e30e4000 - 0xffffffa049744000` → lock address `0xffffff99e3323410` lies at offset `+0x23f410` inside `kalloc.data` (early-boot allocation).

### 2.2 Exact Backtrace Frame-to-Instruction Mapping

Unsliding kernel frames by `-0x13000000` against live `/System/Library/KernelCollections/BootKernelExtensions.kc` and matching `VoodooI2C` (`0xffffff8017307000`, UUID `49691D8A-EA92-32CE-A2FD-24AD6DDF45A6`) against live `/Volumes/OCBOOT/EFI/OC/Kexts/VoodooI2C.kext/Contents/MacOS/VoodooI2C`:

| Frame | Unslid Address / Offset | Exact Call Site |
|---|---|---|
| `_lck_spin_lock_grp + 0xc1` | `0xffffff80004cb051` | Right after `0xffffff80004cb04c: callq _panic` (`locks_i386.c:487`) |
| `IOSharedInterruptController::disableInterrupt + 0x5b` | `0xffffff8000afed3b` | Right after `0xffffff8000afed36: callq 0xffffff8000375410` (`lck_spin_lock` on `controllerLock = 0x90(%rbx)`) |
| `VoodooI2CControllerDriver::handleInterrupt + 0x1c` | `0x5992 + 0x1c = 0x59ae` | Right after `0x59a8: callq *0x718(%rax)` (`nub->disableInterrupt(0)` on line 195!) |
| `IOSharedInterruptController::handleInterrupt + 0xa3` | `0xffffff8000afeea3` | Right after `0xffffff8000afee9e: callq *0x28(%r14,%r13)` (invoking `vector->handler`) |
| `AppleAPICInterruptController::handleInterrupt + 0x10b` | `0xffffff80015341f5` | Right after `0xffffff80015341f1: callq *0x28(%r13)` (GSI `0x21` primary dispatch) |
| `_hndl_allintrs + 0x9a` | Hardware IRQ entry on CPU 0 | Interrupted CPU 0 mid-execution of `toggleBusState` |
| `VoodooI2CControllerDriver::toggleBusState + 0x3a` | `0x60f4 + 0x3a = 0x612e` | Inside `toggleBusState(kVoodooI2CStateOn)` right after `DW_IC_ENABLE = 1` / `DW_IC_ENABLE_STATUS` |
| `VoodooI2CControllerDriver::setPowerState + 0x46` | `0x6924 + 0x46 = 0x696a` | Wake branch (`whichState != 0`), right after `0x6965: callq toggleBusState(kVoodooI2CStateOn)` — **while holding `IOLockLock(i2c_bus_lock)`**! |

### 2.3 Why `0xc462c02000000` Proves the `I2C0` Use-After-Free Beyond Doubt

Two apparent paradoxes in the panic backtrace force a single unique explanation:

1. **Paradox A**: `VoodooI2CControllerDriver::setPowerState(1)` (`0x6955`) only executes `toggleBusState(1)` when `bus_device.awake == false`, which means `setPowerState(0)` previously ran `stopI2CInterrupt()` (`nub->unregisterInterrupt(0)`). Disassembly of `IOSharedInterruptController::unregisterInterrupt` (`0xffffff8000afea41..0xffffff8000afea6a`) proves `unregisterInterrupt` unconditionally zeroes `vector->interruptRegistered = 0` and `vector->handler = NULL`. Therefore **a controller instance executing `setPowerState(1)+0x46` CANNOT have its own `handleInterrupt` registered yet**.  
   - **Resolution**: Live `ioreg -p IOPower` reveals **two** `VoodooI2CControllerDriver` instances in the `IOPower` tree:
     - `I2C0@15` (`8086:7f4c`, `IOInterruptSpecifiers = ()`): `VoodooI2CControllerDriver` `id 0x1000003cb` (**`!registered, !matched, active, retain 4, CurrentPowerState=1`**) — a **zombie** whose `start()` failed in `startI2CInterrupt()`, freed `i2c_bus_lock`, and never called `PMstop()`.
     - `I2C1@15,1` (`8086:7f4d`, `IOInterruptSpecifiers = (<2100000007000000>)`): `VoodooI2CControllerDriver` `id 0x1000003cf` (`registered, matched, active`, hosting `TPD0` = `ELAN06FA`).
   - On wake, `I2C1` had already resumed (registering `I2C1`'s `handleInterrupt` on GSI `0x21`) when `I2C0`'s zombie `setPowerState(1)` ran `IOLockLock(dangling_i2c_bus_lock)` and `toggleBusState(1)` on CPU 0.

2. **Paradox B**: `lck_spin_lock` stores raw `current_thread()` (`%gs:0x10`, a canonical `0xffffff8b...` pointer) into `*(uint64_t *)lock`. Why did `*(uint64_t *)0xffffff99e3323410` hold **`0x000c462c02000000`** instead of `0` or a `0xffffff8b...` pointer, and why was `lock owner active on CPU -1`?  
   - **Resolution**: See Section 3 below — `0x000c462c02000000` is the **exact 8-byte little-endian binary layout written by `_lck_mtx_lock` (`IOLockLock`)**!

---

## 3. XNU 25.6.0 Spinlock, Mutex & `IOSharedInterruptController` Disassembly

All addresses below are unslid virtual addresses in live `/System/Library/KernelCollections/BootKernelExtensions.kc` (`__TEXT_EXEC`, vm `0xffffff80002e8000`, fileoff `0xe8000`).

### 3.1 `_lck_mtx_lock` Bit Layout Matches `0x000c462c02000000` to the Single Bit

```asm
; _lck_mtx_lock (0xffffff80004cceb0) — alias of _IOLockLock
0xffffff80004cceb0 (+0x000): movq   %rdi, %rsi            ; lock = 0xffffff99e3323410
0xffffff80004cceb3 (+0x003): movl   (%rdi), %ecx          ; low 32-bit state (was 0x00000000)
0xffffff80004cceb5 (+0x005): andl   $0xf4ff0000, %ecx
0xffffff80004ccec3 (+0x013): leal   0x3000000(%rcx), %edx ; ILOCKED | MLOCKED
0xffffff80004ccecc (+0x01c): lock cmpxchgl %edx, (%rdi)
0xffffff80004cced1 (+0x021): movq   %gs:0x10, %rax        ; current_thread() = 0xffffff8b82ac44f8
0xffffff80004cceda (+0x02a): movl   0x730(%rax), %eax     ; current_thread()->ctid = 0x000c462c
0xffffff80004ccee0 (+0x030): movl   %eax, 0x4(%rsi)       ; *(uint32_t *)(lock + 4) = 0x000c462c
0xffffff80004ccee3 (+0x033): orl    $0x2000000, %ecx      ; LCK_MTX_MLOCKED_MSK (bit 25)
0xffffff80004ccee9 (+0x039): movl   %ecx, (%rsi)          ; *(uint32_t *)(lock + 0) = 0x02000000
```

Reading `*(uint64_t *)0xffffff99e3323410` as a little-endian 64-bit spinlock word produces:
- Bytes `0..3`: `0x02000000` (`LCK_MTX_MLOCKED_MSK`)
- Bytes `4..7`: `0x000c462c` (`current_thread()->ctid`)
- Combined `uint64_t`: `(0x000c462cULL << 32) | 0x02000000ULL` = **`0x000c462c02000000`** (`0xc462c02000000`).

### 3.2 Shared `data.kalloc.16` Allocator Bucket Between `lck_mtx_t` and `lck_spin_t`

Inspecting the `kalloc_type_view` descriptors referenced by `_lck_spin_alloc_init` (`0xffffff80004cae50`) and `_lck_mtx_alloc_init` (`0xffffff80004cb2e0`):

```text
site.lck_spin_t @ 0xffffff80002b3e80:
  +0x10 (name)      : "site.lck_spin_t"
  +0x20 (signature) : 0xffffff8000c53258   <-- IDENTICAL signature pointer
  +0x28 (size|flags): size = 0x0008 (rounded to 16-byte min bucket), flags = 0x006a (KT_DATA_ONLY)

site.lck_mtx_t  @ 0xffffff80002b3ec0:
  +0x10 (name)      : "site.lck_mtx_t"
  +0x20 (signature) : 0xffffff8000c53258   <-- IDENTICAL signature pointer
  +0x28 (size|flags): size = 0x0010 (16-byte bucket), flags = 0x006a (KT_DATA_ONLY)
```

Because both lock types allocate from the exact same `data.kalloc.16` bucket with identical `KT_DATA_ONLY` type signature, freeing `I2C0->i2c_bus_lock` via `IOLockFree()` immediately places `0xffffff99e3323410` onto the `data.kalloc.16` freelist, where `I2C1`'s `IOSharedInterruptController::initInterruptController()` (`0xffffff8000aff032: callq _lck_spin_alloc_init`) pops the exact same slot for `controllerLock`.

### 3.3 Why Spinlock Timeout Reports `lock owner active on CPU -1`

```asm
; lck_spin_lock fastpath (0xffffff8000375410) called from IOSharedInterruptController::disableInterrupt+0x56
0xffffff8000375414 (+0x004): movq   %gs:0x10, %rcx        ; current_thread = 0xffffff8b82ac44f8
0xffffff800037542b (+0x01b): movq   (%rdi), %rax          ; *lock = 0x000c462c02000000
0xffffff800037542e (+0x01e): testq  %rax, %rax
0xffffff8000375431 (+0x021): jne    0xffffff8000375448    ; -> _lck_spin_lock_slow (0xffffff8000375260)

; _lck_spin_lock_slow (0xffffff8000375260)
0xffffff80003752a5 (+0x045): cmpq   %rsi, (%rdi)          ; 0x000c462c02000000 != 0xffffff8b82ac44f8 (misses recursive check!)
; spins 10x timeout (5.000 s) with IF=0 (cli at 0xffffff8000afed2b) -> timeout callback _lck_spin_lock_grp+0x40:

; _lck_spinlock_timeout_hit (0xffffff8000374a40)
0xffffff8000374a56 (+0x016): cmpq   $0x100000, %rsi       ; 0x000c462c02000000 >= 0x100000 -> treated as thread_t
0xffffff8000374ad5 (+0x015): movl   $0xffffffff, 0x10(%rax) ; owner_cpu = -1
; loops all CPUs comparing cpu_data[c]->cpu_active_thread == 0x000c462c02000000 -> no match -> CPU stays -1!
```

### 3.4 `IOSharedInterruptController::{handleInterrupt, disableInterrupt, enableInterrupt}`

```asm
; IOSharedInterruptController::disableInterrupt (0xffffff8000afece0)
0xffffff8000afed18 (+0x038): movq   0x90(%rbx), %r14      ; controllerLock
0xffffff8000afed2b (+0x04b): cli
0xffffff8000afed36 (+0x056): callq  0xffffff8000375410    ; <-- PANIC SITE (+0x5b = 0xffffff8000afed3b)
0xffffff8000afed45 (+0x065): cmpb   $0x0, 0x1(%r15)       ; vector->interruptDisabledSoft
0xffffff8000afed4c (+0x06c): movb   $0x1, 0x1(%r15)       ; ONLY flips soft flag! Does NOT mask IO-APIC!
0xffffff8000afed51 (+0x071): decl   0xb0(%rbx)            ; vectorsEnabled--
0xffffff8000afed5e (+0x07e): callq  0xffffff80003755c0    ; lck_spin_unlock(controllerLock)
0xffffff8000afeda0 (+0x0c0): callq  *0x918(%rax)          ; atInterruptLevel() -> true -> returns immediately!

; IOSharedInterruptController::handleInterrupt (0xffffff8000afee00)
0xffffff8000afee53 (+0x053): movb   $0x1, (%r14,%r13)     ; vector->interruptActive = 1
0xffffff8000afee9e (+0x09e): callq  *0x28(%r14,%r13)      ; vector->handler() [controllerLock NOT held yet]
0xffffff8000afee30 (+0x030): movb   $0x0, (%r12)          ; vector->interruptActive = 0
; After handler loop:
0xffffff8000afeebe (+0x0be): movq   0x90(%rbx), %r15      ; controllerLock
0xffffff8000afeecf (+0x0cf): callq  0xffffff8000375410    ; ALWAYS acquires controllerLock here too!
0xffffff8000afeee4 (+0x0e4): cmpl   0xac(%rbx), %eax      ; if (vectorsEnabled != numVectors) disable provider IRQ
0xffffff8000afef0c (+0x10c): callq  0xffffff80003755c0    ; lck_spin_unlock(controllerLock)
```

---

## 4. Before / After `VoodooI2CControllerDriver` Disassembly

### 4.1 `VoodooI2CControllerDriver::handleInterrupt()`

**Before (live `2.9.1`, `0x5992`)**:
```asm
599c: movq  0x110(%rdi), %rdi         ; this->nub
59a3: movq  (%rdi), %rax
59a6: xorl  %esi, %esi
59a8: callq *0x718(%rax)              ; nub->disableInterrupt(0) -> controllerLock spinlock! (PANIC +0x1c)
59ae: cmpb  $0x0, 0xa0(%r14)          ; if (!bus_device.awake) goto exit
...
5ad0: movq  0x110(%r14), %rdi         ; exit: nub->enableInterrupt(0) -> controllerLock spinlock!
5ade: jmpq  *0x710(%rax)
```

**After (staged patched `2.9.1`, `0x46f0`)**:
```asm
46f7: testb $0x1, 0xa0(%rdi)          ; if (!bus_device.awake) return; (ZERO IOSharedInterruptController calls!)
46fe: je    0x482c                    ; -> pop/retq directly
4707: movq  0x110(%rdi), %rdi
470e: movl  $0x6c, %esi               ; DW_IC_ENABLE
4713: callq VoodooI2CControllerNub::readRegister(int)
4722: movl  $0x34, %esi               ; DW_IC_RAW_INTR_STAT
4727: callq VoodooI2CControllerNub::readRegister(int)
...
474f: callq VoodooI2CControllerDriver::readClearInterruptBits()
4754: testl %eax, %eax                ; if (!status) return; (guards empty masked DW_IC_INTR_STAT on shared GSI)
4756: je    0x482c
...
482c: popq  %rbx ; popq %r14 ; popq %rbp ; retq   ; ZERO enableInterrupt(0) call
```

### 4.2 `VoodooI2CControllerDriver::setPowerState()`

**Before (live `2.9.1`, `0x6924`)**:
```asm
; No null check on i2c_bus_lock (0x128(%rdi)) -> UAF on zombie I2C0!
693d: movq  0x128(%rdi), %rdi
6944: callq _IOLockLock
; Wake branch (whichState != 0):
6960: movl  $0x1, %esi
6965: callq toggleBusState(On)        ; BUG: enables DW_IC_ENABLE=1 while DW_IC_INTR_MASK=0x08FF! (PANIC +0x46)
696d: callq initialiseBus()           ; immediately disables DW_IC_ENABLE=0 again
697b: movl  $0x30, %edx               ; writeRegister(0, DW_IC_INTR_MASK) — too late, no DW_IC_CLR_INTR!
6985: movb  $0x1, 0xa0(%r15)          ; bus_device.awake = true
6990: callq startI2CInterrupt()
; Sleep branch (whichState == 0):
69a2: movb  $0x0, 0xa0(%r15)          ; no DW_IC_INTR_MASK=0, no DW_IC_CLR_INTR before stopI2CInterrupt()!
69af: callq toggleBusState(Off)
```

**After (staged patched `2.9.1`, `0x58f0`)**:
```asm
5902: movq  0x128(%rdi), %rdi
5909: testq %rdi, %rdi                ; defense-in-depth null guard on i2c_bus_lock
590c: je    0x5a9f
5915: callq _IOLockLock
; Wake branch (whichState != 0): NO toggleBusState(On)!
5939: xorl  %esi, %esi ; movl $0x30, %edx ; callq writeRegister(0, DW_IC_INTR_MASK)
5948: callq initialiseBus()           ; keeps DW_IC_ENABLE=0, programs SCL/SDA/FIFO/CON
5954: xorl  %esi, %esi ; movl $0x30, %edx ; callq writeRegister(0, DW_IC_INTR_MASK)
5967: movl  $0x40, %esi ; callq readRegister(DW_IC_CLR_INTR)
5971: movb  $0x1, 0xa0(%rbx)          ; bus_device.awake = true
59a5: callq *0x6f8(%rax)              ; startI2CInterrupt(): registerInterrupt(0) + enableInterrupt(0)
; Sleep branch (whichState == 0):
59e6: movb  $0x0, 0xa0(%rbx)          ; bus_device.awake = false
59f4: xorl  %esi, %esi ; movl $0x30, %edx ; callq writeRegister(0, DW_IC_INTR_MASK)
5a05: callq toggleBusState(Off)       ; DW_IC_ENABLE = 0
5a11: movl  $0x40, %esi ; callq readRegister(DW_IC_CLR_INTR)
5a37: callq *0x718(%rax)              ; stopI2CInterrupt(): disableInterrupt(0) + unregisterInterrupt(0)
```

### 4.3 `VoodooI2CControllerDriver::{start, stop, releaseResources}`

- **`start()` (`0x5b50`)**: `PMinit()` / `nub->joinPMtree(this)` / `registerPowerDriver(...)` moved strictly **after** `initialiseBus()`, `toggleInterrupts(Off)`, `readRegister(DW_IC_CLR_INTR)`, and `startI2CInterrupt()`. On `initialiseBus()` or `startI2CInterrupt()` failure (including `I2C0@15` with `IOInterruptSpecifiers = ()`), control jumps to `0x5cc9: callq releaseResources()` and returns `false` without ever joining `IOPower`.
- **`releaseResources()` (`0x57e0`)**: Guards `command_gate && work_loop` and zeroes `i2c_bus_lock` (`0x588c: movq $0x0, 0x128(%rbx)`) immediately after `IOLockFree()`.
- **`stop()` (`0x5d80`)**: Calls `PMstop()` (`0x5e58: callq *0x798(%rax)`) **before** silencing hardware and calling `releaseResources()` (`0x5ea1`), closing the teardown race with `setPowerState()`.
- **`transferI2C()` (`0x5ed0`)**: Null-guards `i2c_bus_lock` (`0x128`) and `command_gate` (`0x118`), returning `kIOReturnNotReady` (`0xe00002d8`) if uninitialized/torn down.

---

## 5. IRQ-Storm & Concurrency Safety Proof (Shared Level-Triggered GSI `0x21`)

Live `ioreg -l` confirms `I2C1@15,1` (`8086:7f4d`) uses `<2100000007000000>` (IO-APIC GSI `0x21`, level-triggered active-low, shared) and is currently the sole user of GSI `0x21` on this laptop (`TPD0` uses GSI `0x20` `<2000000003000000>`). Removing `nub->disableInterrupt(0)` / `nub->enableInterrupt(0)` from `handleInterrupt()` is strictly safer and **cannot cause an IRQ storm or lost IRQ** under any state:

1. **Hardware Serialization (No ISR Re-entrancy)**:  
   On x86-64, IO-APIC sets Remote IRR when delivering level-triggered GSI `0x21` and physically cannot re-deliver GSI `0x21` to any CPU until the LAPIC sends EOI. Disassembly of XNU `_interrupt` (`0xffffff80004d4a1c..0xffffff80004d4a5f`) confirms `AppleAPICInterruptController::handleInterrupt` → `IOSharedInterruptController::handleInterrupt` → `VoodooI2CControllerDriver::handleInterrupt` executes with CPU `IF = 0`, and EOI occurs only after return. Meanwhile, as proved in Section 3.4, `IOSharedInterruptController::{disable,enable}Interrupt` never masked the IO-APIC during primary IRQ execution anyway — and removing them eliminates the race where `handleInterrupt`'s trailing `enableInterrupt(0)` previously undid a concurrent `stopI2CInterrupt()->disableInterrupt(0)`.

2. **Exhaustive DesignWare I2C State Matrix**:

| Controller State | `DW_IC_ENABLE` | `DW_IC_INTR_MASK` | Behavior in Patched `handleInterrupt()` | Can Assert / Storm GSI `0x21`? |
|---|---|---|---|---|
| **Sleeping / Pre-wake** (`!awake`) | `0` | `0x0000` (cleared via `DW_IC_CLR_INTR` before `stopI2CInterrupt`) | Immediate `return;` (zero MMIO, zero locks) | **No** — IRQ unregistered & HW masked/disabled |
| **Post-wake idle** (`awake`, before 1st xfer) | `0` (`initialiseBus`) | `0x0000` (masked before & after `initialiseBus`, cleared via `DW_IC_CLR_INTR`) | `!enabled` → immediate `return;` | **No** — `DW_IC_ENABLE=0` & `DW_IC_INTR_MASK=0` |
| **Idle between transfers** | `0` (`prepareTransferI2C`) | `0x0000` (explicitly masked + `DW_IC_CLR_INTR` at transfer end) | `!enabled` → immediate `return;` | **No** — HW masked & disabled |
| **Active transfer — RX/TX normal** | `1` | `0x0254` (`RX_FULL\|TX_ABRT\|STOP_DET\|TX_EMPTY`), then `0x0244` once all bytes queued | `readClearInterruptBits()` clears latched bits; `readFromBus()` drains RX FIFO (`RX_FULL`); `transferMessageToBus()` refills TX FIFO or clears `TX_EMPTY` from `DW_IC_INTR_MASK` | **No** — identical to Linux `i2c_dw_isr()` (which never disables APIC IRQ in ISR) |
| **Active transfer — `TX_ABRT`** | `1` | Cleared to `0x0000` inside ISR (`writeRegister(0, DW_IC_INTR_MASK)`) | Clears `DW_IC_CLR_TX_ABRT`, masks all IRQs to `0`, wakes `command_gate` | **No** — all HW IRQs masked immediately |
| **Active transfer — timeout (`1000 ms`)** | Reset to `0` | Cleared to `0x0000` + `initialiseBus()` + `DW_IC_CLR_INTR` | Silences even a stuck `STOP_DET` with `receive_outstanding > 0` | **No** — bounded to 1 s and forcibly silenced |
| **Spurious / peer device on shared GSI `0x21`** | `0` or `1` | `DW_IC_INTR_STAT == 0` | `!enabled` or `if (!status) return;` avoids false `commandWakeup` / register writes | **No** — peer handler on shared GSI runs cleanly |
| **PCI D3 / unmapped (`0xFFFFFFFF`)** | `0xFFFFFFFF` | `DW_IC_RAW_INTR_STAT == 0xFFFFFFFF` | `status == 0xFFFFFFFF` → immediate `return;` | **No** |

---

## 6. Binary ABI & Ecosystem Compatibility Verification

All checks below were executed on `${POLISH_DIR:-$HOME/1401-legion-polish}/voodooi2c-sleep-fix/staged/VoodooI2C.kext` against live `/Volumes/OCBOOT/EFI/OC/Kexts/` and live macOS 26.7.3 KernelCollections:

| Verification Gate | Result | Evidence |
|---|---|---|
| **Compiler & Build Hygiene** | **PASS** | Apple clang 21.0.0 (`-Wall -Werror=return-type -Werror=uninitialized`), `0` compiler warnings across all 14 `.cpp` units + `kmod_info.c` |
| **Mach-O Format & Signing** | **PASS** | `MH_MAGIC_64 X86_64 KEXTBUNDLE`, `_kmod_info` present, `LC_UUID = 64764D3B-395B-36F6-8F30-6A7FAADBF1C7`, embedded ad-hoc `LC_CODE_SIGNATURE` (`Identifier=com.alexandred.VoodooI2C`, matching bundled PlugIns) |
| **`___x86_return_thunk` & C++ Runtime Check** | **PASS** | `0` `___x86_return_thunk`, `0` `__cxa_*`/`_Unwind_*`/`__gxx_*` undefined references |
| **Exported Symbol Parity vs Live `2.9.1`** | **PASS** | **`308 / 308`** exported global symbols (`0` missing, `0` extra) |
| **Undefined Symbol Diff vs Live `2.9.1`** | **PASS** | `0` new undefined symbols (`staged = 338`, `live = 340`; only difference is `-fno-stack-protector` omitting `___stack_chk_{fail,guard}`) |
| **`kmutil libraries` Symbol Resolution** | **PASS** | **`0` unresolved symbols** against live macOS 26.7.3 Apple KPIs + bundled `VoodooGPIO.kext` & `VoodooI2CServices.kext` |
| **`OSMetaClass` `sizeof()` Parity (all 12 classes)** | **PASS** | **`12 / 12` exact byte match**: `VoodooI2CControllerDriver` (`0x138`), `VoodooI2CDeviceNub` (`0xc8`), `VoodooI2CPCILakeController` (`0xd0`), `VoodooI2CDigitiserStylus` (`0x360`), `VoodooI2CDigitiserTransducer` (`0x2f0`), `VoodooI2CNativeEngine` (`0x2f8`), etc. |
| **Vtable Slot Parity (all 12 classes)** | **PASS** | **`12 / 12` exact slot count match** (269 / 270 / 272 / 38 slots) |
| **`VoodooI2CNativeEngine` ↔ `VoodooInput 1.1.6` ABI** | **PASS** | Disassembly confirms identical `VoodooInputEvent` offsets (`0x90`, `0x98`, `0xa0`, `memset` `0x230`, `0x2d8`, `0x2f0`) |
| **`LegionI2CArrowLake.kext` (1.1.0) Compatibility** | **PASS** | Codeless plist matching `IOClass = VoodooI2CPCILakeController`, `IOPCIMatch = 0x7f4c8086&0xFFFCFFFF`, `OSBundleLibraries: com.alexandred.VoodooI2C >= 2.0` (`OSBundleCompatibleVersion = 2.0.0`, `VoodooI2CPCILakeController` `sizeof=0xd0` / 270 vtable slots unchanged) |
| **Live Custom `VoodooI2CHID.kext` (`ELAN06FA` `RESET_ON_RESUME`)** | **PASS** | All **11 / 11** `VoodooI2C` symbols imported by live `VoodooI2CHID` (`VoodooI2CDeviceNub::{evaluateDSM,writeReadI2C,readI2C,writeI2C,metaClass}`, `VoodooI2CDigitiserStylus::{stylus,metaClass}`, `VoodooI2CDigitiserTransducer::{transducer,metaClass}`, `VoodooI2CMultitouchInterface::{handleInterruptReport,metaClass}`) exported with identical signatures & class layouts |
| **`Contents/PlugIns/` Byte-Identical Parity** | **PASS** | All **9 / 9** files in `VoodooGPIO.kext`, `VoodooI2CServices.kext`, and `VoodooInput.kext` verified SHA-256 identical to live `/Volumes/OCBOOT` |
| **`Info.plist` Validation** | **PASS** | `plutil -lint` OK; zero unexpanded `$(...)` macros; `IOKitPersonalities`, `OSBundleLibraries`, `OSBundleCompatibleVersion = 2.0.0`, `OSBundleRequired = Root` identical to live `2.9.1` |
| **`YogaSMC.kext` (`Fn+F10`) & `SSDT-TPD0-APIC.aml`** | **PASS** | No change to ACPI `TPD0` GSI `0x20` (`VoodooI2CDeviceNub`), HID report path, or `YogaSMC` EC/WMI toggle path |

### Staged vs Live Binary Digests

- **Live `/Volumes/OCBOOT/EFI/OC/Kexts/VoodooI2C.kext/Contents/MacOS/VoodooI2C`** (untouched, verified before and after all script tests):
  - SHA-256: `78213b539c31a158bd3fce3fea7bf0da8380c442a94f2b13ddd91d43717c9037`
  - `LC_UUID`: `49691D8A-EA92-32CE-A2FD-24AD6DDF45A6`
- **Staged `${POLISH_DIR:-$HOME/1401-legion-polish}/voodooi2c-sleep-fix/staged/VoodooI2C.kext/Contents/MacOS/VoodooI2C`**:
  - SHA-256: `7d3b4a5c0570d34187b355da9adbc14c88e0929d66ad5793cd2146f64421be10`
  - `LC_UUID`: `64764D3B-395B-36F6-8F30-6A7FAADBF1C7`

---

## 7. Script Validation Summary & Honest Post-Reboot S3 Wake Test Checklist

### Completed Offline Validation
- `/bin/bash -n` passed on `build-voodooi2c.sh`, `apply-voodooi2c-fix.sh`, and `rollback-voodooi2c-fix.sh` (macOS stock Bash 3.2.57).
- `apply-voodooi2c-fix.sh --dry-run` against live `/Volumes/OCBOOT` succeeded and left live `VoodooI2C.kext` SHA-256 unchanged (`78213b53...`) with zero backup dir created.
- Isolated temp-directory mock-EFI test verified: `--dry-run` no-write, real apply + SHA-256 backup creation, idempotent second apply, `rollback-voodooi2c-fix.sh --dry-run`, full bit-for-bit rollback to original live SHA-256, and **rejection of a 1-byte tampered backup**.

### What Is NOT Yet Verified (Requires User Apply + Reboot)
Because live `/Volumes/OCBOOT`, `pmset`, and real S3 sleep/wake were strictly off-limits during staging, runtime S3 wake behavior on hardware has **not yet been tested**. Follow this exact checklist when ready:

1. **Dry-run, apply staged kext, and confirm backup**:
   ```bash
   ${POLISH_DIR:-$HOME/1401-legion-polish}/voodooi2c-sleep-fix/apply-voodooi2c-fix.sh --dry-run
   ${POLISH_DIR:-$HOME/1401-legion-polish}/voodooi2c-sleep-fix/apply-voodooi2c-fix.sh
   ```
   *(Optionally also apply `${POLISH_DIR:-$HOME/1401-legion-polish}/sleep/apply-sleep-policy.sh` so `hibernatemode=0`, `standby=0`, `powernap=0`, `womp=0`, `proximitywake=0`, `tcpkeepalive=0` are in place before testing S3.)*

2. **Reboot macOS** and confirm patched `VoodooI2C.kext` loaded cleanly:
   ```bash
   # 1. Confirm ZERO zombie VoodooI2CControllerDriver under I2C0 in IOPower (only I2C1's active driver should appear!)
   ioreg -p IOPower -l | grep -B 2 -A 5 'VoodooI2CControllerDriver'

   # 2. Confirm patched kext UUID (64764D3B-395B-36F6-8F30-6A7FAADBF1C7) is loaded
   kextstat | grep -i voodoo

   # 3. Confirm trackpad + ELAN06FA + Fn+F10 work normally before testing sleep
   ioreg -r -c VoodooI2CHIDDevice -d 2 | grep -E 'VendorID|ProductID|Transport|IOInterrupt'
   ```
   **Immediate cold-boot pass criterion**: `ioreg -p IOPower` shows **exactly 1** `VoodooI2CControllerDriver` (under `I2C1@15,1`, `registered, matched, active`) and **0** `!registered, !matched` zombie `VoodooI2CControllerDriver` under `I2C0@15`.

3. **Controlled S3 Sleep/Wake Verification** (save all open work first):
   - Trigger one short S3 sleep (15–30 seconds) via Apple menu → Sleep (or lid close), then wake via keyboard/power button.
   - Verify:
     - Instant clean display wake (no black screen, no reboot, no 5-second freeze).
     - Trackpad cursor, two-finger scroll, gestures, and `Fn+F10` toggle work immediately after wake (`VoodooI2CHID` `RESET_ON_RESUME` completes cleanly).
     - Check logs for zero panics and clean `VoodooI2C` sleep/wake transitions:
       ```bash
       ls -la /Library/Logs/DiagnosticReports/*panic* 2>/dev/null || true
       /usr/bin/log show --last 5m --predicate 'eventMessage CONTAINS "VoodooI2C"' --style compact
       pmset -g log | tail -n 40
       ```
   - Repeat for 3 consecutive S3 sleep/wake cycles (including one > 2-minute cycle) to confirm zero regression and zero IRQ storm (verify `top -l 2 -n 5` shows normal low `kernel_task` CPU usage after wake).

4. **Instant Rollback (if any unexpected issue occurs)**:
   ```bash
   ${POLISH_DIR:-$HOME/1401-legion-polish}/voodooi2c-sleep-fix/rollback-voodooi2c-fix.sh
   ```
   (Then reboot; if macOS cannot boot, restore `EFI/OC/Kexts/VoodooI2C.kext` from `<backup_dir>/VoodooI2C.kext` via OpenCore Shell / Windows / macOS Recovery.)
