; SHA-1 (FIPS 180-4). Only for HMAC-SHA1 in TOTP.

%include "macros.inc"
%include "crypto.inc"

global sha1_desc

section .rodata
align 8
sha1_desc: dq 64, 20, 20, 4, sha1_iv, sha1_compress
sha1_iv:   dd 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0

section .text

; sha1_compress(state, block)
; a..e = r8d..r12d, the 16-word schedule lives on the stack, ecx = round.
sha1_compress:
    push rbx
    push r12
    sub rsp, 64
    mov r8d, [rdi]
    mov r9d, [rdi + 4]
    mov r10d, [rdi + 8]
    mov r11d, [rdi + 12]
    mov r12d, [rdi + 16]
    xor ecx, ecx
.round:
    mov edx, ecx
    and edx, 15
    cmp ecx, 16
    jae .expand
    mov eax, [rsi + rcx * 4]
    bswap eax
    jmp .have_w
.expand:
    lea ebx, [rcx + 13]         ; t - 3
    and ebx, 15
    mov eax, [rsp + rbx * 4]
    lea ebx, [rcx + 8]          ; t - 8
    and ebx, 15
    xor eax, [rsp + rbx * 4]
    lea ebx, [rcx + 2]          ; t - 14
    and ebx, 15
    xor eax, [rsp + rbx * 4]
    xor eax, [rsp + rdx * 4]    ; t - 16
    rol eax, 1
.have_w:
    mov [rsp + rdx * 4], eax
    add eax, r12d               ; w + e
    mov ebx, r8d
    rol ebx, 5
    add eax, ebx

    cmp ecx, 20
    jb .choose
    cmp ecx, 40
    jb .parity1
    cmp ecx, 60
    jb .majority
    mov ebx, r9d
    xor ebx, r10d
    xor ebx, r11d
    add ebx, 0xca62c1d6
    jmp .mix
.choose:
    mov ebx, r10d
    xor ebx, r11d
    and ebx, r9d
    xor ebx, r11d
    add ebx, 0x5a827999
    jmp .mix
.parity1:
    mov ebx, r9d
    xor ebx, r10d
    xor ebx, r11d
    add ebx, 0x6ed9eba1
    jmp .mix
.majority:
    mov ebx, r9d
    or ebx, r10d
    and ebx, r11d
    mov edx, r9d
    and edx, r10d
    or ebx, edx
    add ebx, 0x8f1bbcdc
.mix:
    add eax, ebx
    mov r12d, r11d
    mov r11d, r10d
    mov r10d, r9d
    rol r10d, 30
    mov r9d, r8d
    mov r8d, eax
    inc ecx
    cmp ecx, 80
    jb .round

    add [rdi], r8d
    add [rdi + 4], r9d
    add [rdi + 8], r10d
    add [rdi + 12], r11d
    add [rdi + 16], r12d
    add rsp, 64
    pop r12
    pop rbx
    ret
