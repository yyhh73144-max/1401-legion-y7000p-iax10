# Test trampoline matching NVRMBacklightHandler::applyFire's frame layout at 0xfa3.
# Signature:
#   unsigned run_blob(int pct, unsigned char mode, unsigned char ctl,
#                     unsigned char *out, unsigned char *out_ctl,
#                     unsigned long *saved_check);
    .intel_syntax noprefix
    .text
    .globl _run_blob
_run_blob:
    push    rbp
    mov     rbp, rsp
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 0x80

    # Save args on stack before clobbering
    mov     qword ptr [rbp - 0x70], rcx         # out ptr
    mov     qword ptr [rbp - 0x78], r8          # out_ctl ptr
    mov     qword ptr [rbp - 0x80], r9          # saved_check ptr

    # Populate synthetic applyFire state
    mov     r12d, edi                           # r12d = percent
    mov     byte ptr [rbp - 0x62], sil          # [rbp-0x62] = mode (DPCD 0x721)
    mov     byte ptr [rbp - 0x61], dl           # [rbp-0x61] = ctl  (DPCD 0x720)

    # Sentinel values in preserved registers
    mov     rbx, 0x1122334455667788
    mov     r13, 0x2233445566778899
    mov     r14, 0x33445566778899aa
    mov     r15, 0x445566778899aabb

    # Initialize out[5] (40 bytes) + 8-byte guard to 0xCC
    lea     rdi, [rbp - 0x60]
    mov     eax, 0xcccccccc
    mov     ecx, 12
    rep     stosd

    call    _blob_v3

    # Record edx (count), cl (ctl), out[0..4] + guard, and sentinel regs
    mov     rdi, qword ptr [rbp - 0x70]
    lea     rsi, [rbp - 0x60]
    mov     r8d, ecx                            # save cl
    mov     ecx, 48
    rep     movsb
    mov     rsi, qword ptr [rbp - 0x78]
    mov     byte ptr [rsi], r8b                 # *out_ctl = cl

    # Check sentinels & r12d Preservation
    mov     rsi, qword ptr [rbp - 0x80]
    mov     qword ptr [rsi + 0x00], rbx
    mov     qword ptr [rsi + 0x08], r12
    mov     qword ptr [rsi + 0x10], r13
    mov     qword ptr [rsi + 0x18], r14
    mov     qword ptr [rsi + 0x20], r15

    mov     eax, edx                            # return count

    add     rsp, 0x80
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    pop     rbp
    ret
