# Replacement for the eDP AUX backlight write plan in NVRMBacklightHandler::applyFire
# in NullMoth 3.4.1 NVRMFB.kext (offset 0xfa3..0x102c, exactly 138 bytes).
#
# Target panel: CSOT MNG007DA6-2 (EDID 0e77:1659, eDP DPCD 0x701=0x9b, 0x702=0xa7).
# Evidence from VID_20261229_004422.mp4 (Boot 3, WorkBuddy v1 active, 00:44:23..00:44:28)
# correlated with kernel NVRM-fb logs (511 entries, RMSE = 10.1 ms, R^2 = 0.9778):
#   - Panel interprets DPCD 0x722 (MSB) : 0x723 (LSB) modulo 0x1000 (12-bit, 0..4095).
#   - 0x723 LSB is active (OLS b/a = 1.255, positive slope in 11/12 MSB bins).
#   - Stock (0..0xFFFF) wraps 15 times; WorkBuddy v1 ((100-p)*0x3333/100) runs reversed
#     and wraps 3 times (p=7%, 38%, 69%) + black at p=100%; WorkBuddy v2 (245..16383,
#     assuming 14-bit) still wraps 3 times (p=28%, 52%, 76%).
#
# New monotonic 12-bit mapping for hardware percent p clamped to [5, 100]:
#     V = 61 + round((p - 5) * (4095 - 61) / 95)     in [61, 4095] (0x003D..0x0FFF)
#     61/4095 = 1.49% (dim, backlight stays on); 4095 = 0x0FFF (never wraps to 0x1000).
#     Uses exact unsigned magic division: ceil(2^32 / 95) = 0x2b1da47
#     (verified exact for all numerators 0..383277).
#
# Entry (at 0xfa3):
#   rbx = NVRMBacklightHandler *this   (preserved)
#   rbp = frame pointer                (preserved)
#   r15 = IOService *fRM               (preserved)
#   r12d = hardware percent (5..100)   (preserved)
#   [rbp - 0x61] = ctl (DPCD 0x720)    (read)
#   [rbp - 0x62] = mode (DPCD 0x721)   (read)
#   [rbp - 0x60] = EdpWrite out[5]     (written; 8-byte stride: u32 addr, u8 val, pad[3])
#
# Exit (jumps to 0x1141, skipping 0x113d movb):
#   cl  = ctl (DPCD 0x720)
#   edx = count (2 if (mode & 3) == 2, else 3)
#   out[0..edx-1] populated with {0x721, ...} (if needed), {0x722, MSB}, {0x723, LSB}.
#   rbx, rbp, r12, r13, r14, r15 all preserved.

    .intel_syntax noprefix
    .text
    .globl _blob_v3
_blob_v3:
    movzx   ecx, byte ptr [rbp - 0x61]          # cl = ctl (DPCD 0x720)
    mov     eax, r12d                           # eax = percent
    cmp     eax, 5
    jae     1f
    mov     eax, 5                              # lower clamp to 5 (prevent underflow)
1:
    cmp     eax, 100
    jbe     2f
    mov     eax, 100                            # upper clamp to 100
2:
    sub     eax, 5                              # 0..95
    imul    eax, eax, 4034                      # 0..383230 (4095 - 61 = 4034)
    add     eax, 47                             # rounding offset for /95 (47..383277)
    mov     edi, eax                            # zero-extend to 64-bit
    imul    rax, rdi, 0x2b1da47                 # ceil(2^32 / 95)
    shr     rax, 32                             # eax = round((p - 5) * 4034 / 95)
    add     eax, 61                             # V in [61, 4095] (0x003D..0x0FFF)
    movzx   edi, byte ptr [rbp - 0x62]          # edi = mode (DPCD 0x721)
    mov     edx, edi                            # save full mode byte
    and     dil, 3
    xor     esi, esi                            # n = 0
    cmp     dil, 2
    je      3f
    and     edx, 0xfc                           # preserve upper 6 bits of DPCD 0x721
    or      edx, 2                              # select DPCD brightness mode
    mov     dword ptr [rbp - 0x60], 0x721       # out[0].addr = 0x721
    mov     byte ptr [rbp - 0x5c], dl           # out[0].value = (mode & 0xfc) | 2
    inc     esi                                 # n = 1
3:
    mov     dword ptr [rbp + rsi*8 - 0x60], 0x722   # out[n].addr = 0x722 (MSB)
    mov     byte ptr [rbp + rsi*8 - 0x5c], ah       # out[n].value = V >> 8 (0x00..0x0F)
    mov     dword ptr [rbp + rsi*8 - 0x58], 0x723   # out[n+1].addr = 0x723 (LSB)
    mov     byte ptr [rbp + rsi*8 - 0x54], al       # out[n+1].value = V & 0xFF
    lea     edx, [rsi + 2]                          # count = 2 or 3
#ifdef TEST_RET
    ret
#else
    .byte   0xE9
    .long   0x00000000                          # patched to rel32 -> 0x1141
#endif
