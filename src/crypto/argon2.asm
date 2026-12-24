; argon2id, version 0x13 (RFC 9106). The block mixing uses AVX2.
; Lanes are filled one after another on the calling thread; the output is the
; same as with one thread per lane.

%include "macros.inc"
%include "crypto.inc"

extern blake2b_init, blake2b_update, blake2b_final, mem_copy

%define BLOCK 1024

section .rodata align=32
rot24: db 3,4,5,6,7,0,1,2, 11,12,13,14,15,8,9,10
       db 3,4,5,6,7,0,1,2, 11,12,13,14,15,8,9,10
rot16: db 2,3,4,5,6,7,0,1, 10,11,12,13,14,15,8,9
       db 2,3,4,5,6,7,0,1, 10,11,12,13,14,15,8,9

section .text

; a += b + 2 * lo32(a) * lo32(b), on four words at once
%macro MIX 2
    vpmuludq ymm4, %1, %2
    vpaddq %1, %1, %2
    vpaddq ymm4, ymm4, ymm4
    vpaddq %1, %1, ymm4
%endmacro

; GB on (ymm0, ymm1, ymm2, ymm3) = (a, b, c, d); ymm5 = rot24, ymm6 = rot16
%macro GB 0
    MIX ymm0, ymm1
    vpxor ymm3, ymm3, ymm0
    vpshufd ymm3, ymm3, 0xb1        ; rotate right 32
    MIX ymm2, ymm3
    vpxor ymm1, ymm1, ymm2
    vpshufb ymm1, ymm1, ymm5        ; 24
    MIX ymm0, ymm1
    vpxor ymm3, ymm3, ymm0
    vpshufb ymm3, ymm3, ymm6        ; 16
    MIX ymm2, ymm3
    vpxor ymm1, ymm1, ymm2
    vpsrlq ymm4, ymm1, 63           ; 63
    vpaddq ymm1, ymm1, ymm1
    vpxor ymm1, ymm1, ymm4
%endmacro

; The permutation P: GB down the columns of the 4x4, then along the diagonals.
%macro PERMUTE 0
    GB
    vpermq ymm1, ymm1, 0x39
    vpermq ymm2, ymm2, 0x4e
    vpermq ymm3, ymm3, 0x93
    GB
    vpermq ymm1, ymm1, 0x93
    vpermq ymm2, ymm2, 0x4e
    vpermq ymm3, ymm3, 0x39
%endmacro

; g_block(dst, x, y, with_xor): dst = G(x, y), XORed into dst if with_xor
g_block:
    push rbp
    mov rbp, rsp
    and rsp, -32
    sub rsp, 2 * BLOCK              ; [rsp] = Z, [rsp + BLOCK] = R
    xor eax, eax
.load:
    vmovdqu ymm0, [rsi + rax]
    vpxor ymm0, ymm0, [rdx + rax]
    vmovdqa [rsp + rax], ymm0
    vmovdqa [rsp + BLOCK + rax], ymm0
    add eax, 32
    cmp eax, BLOCK
    jb .load

    vmovdqa ymm5, [rot24]
    vmovdqa ymm6, [rot16]
    xor eax, eax                    ; rows of 16 words
.row:
    vmovdqa ymm0, [rsp + rax]
    vmovdqa ymm1, [rsp + rax + 32]
    vmovdqa ymm2, [rsp + rax + 64]
    vmovdqa ymm3, [rsp + rax + 96]
    PERMUTE
    vmovdqa [rsp + rax], ymm0
    vmovdqa [rsp + rax + 32], ymm1
    vmovdqa [rsp + rax + 64], ymm2
    vmovdqa [rsp + rax + 96], ymm3
    add eax, 128
    cmp eax, BLOCK
    jb .row

    xor eax, eax                    ; columns: word pairs 128 bytes apart
.column:
%assign r 0
%rep 4
    vmovdqa xmm %+ r, [rsp + rax + 256 * r]
    vinserti128 ymm %+ r, ymm %+ r, [rsp + rax + 256 * r + 128], 1
%assign r r + 1
%endrep
    PERMUTE
%assign r 0
%rep 4
    vmovdqa [rsp + rax + 256 * r], xmm %+ r
    vextracti128 [rsp + rax + 256 * r + 128], ymm %+ r, 1
%assign r r + 1
%endrep
    add eax, 16
    cmp eax, 128
    jb .column

    xor eax, eax
.store:
    vmovdqa ymm0, [rsp + rax]
    vpxor ymm0, ymm0, [rsp + BLOCK + rax]
    test ecx, ecx
    jz .write
    vpxor ymm0, ymm0, [rdi + rax]
.write:
    vmovdqu [rdi + rax], ymm0
    add eax, 32
    cmp eax, BLOCK
    jb .store
    mov rsp, rbp
    pop rbp
    ret

; hprime(out, out_len, in, in_len): the variable-length hash H'
struc HP
    .ctx resb BLAKE2B_size
    .v   resb 64
    .len resd 1
endstruc
%define HP_FRAME ((HP_size + 15) & -16)

hprime:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, HP_FRAME
    mov rbx, rdi                    ; out
    mov r12, rsi                    ; remaining
    mov r13, rdx                    ; in
    mov r14, rcx                    ; in_len
    mov [rsp + HP.len], r12d

    mov rdi, rsp
    mov rsi, r12
    mov eax, 64
    cmp rsi, rax
    cmova rsi, rax
    call blake2b_init
    mov rdi, rsp
    lea rsi, [rsp + HP.len]
    mov edx, 4
    call blake2b_update
    mov rdi, rsp
    mov rsi, r13
    mov rdx, r14
    call blake2b_update
    cmp r12, 64
    ja .long
    mov rdi, rsp
    mov rsi, rbx
    call blake2b_final
    jmp .out
.long:
    mov rdi, rsp
    lea rsi, [rsp + HP.v]
    call blake2b_final
.chain:
    mov rdi, rbx                    ; half of each link goes out
    lea rsi, [rsp + HP.v]
    mov edx, 32
    call mem_copy
    mov rbx, rax
    sub r12, 32
    mov rdi, rsp
    mov rsi, r12
    mov eax, 64
    cmp rsi, rax
    cmova rsi, rax
    call blake2b_init
    mov rdi, rsp
    lea rsi, [rsp + HP.v]
    mov edx, 64
    call blake2b_update
    mov rdi, rsp
    lea rsi, [rsp + HP.v]
    cmp r12, 64
    ja .more
    mov rsi, rbx                    ; last link goes out whole
    call blake2b_final
    jmp .out
.more:
    call blake2b_final
    jmp .chain
.out:
    add rsp, HP_FRAME
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; State of one argon2id run; rbp points at it.
struc ST
    .mem       resq 1       ; lanes * lane_len blocks, then the three below
    .input     resq 1       ; address generator input block
    .addr      resq 1       ; address block
    .zero      resq 1       ; all-zero block
    .map_len   resq 1
    .mprime    resq 1       ; total blocks
    .lanes     resq 1
    .lane_len  resq 1
    .seg_len   resq 1
    .passes    resq 1
    .pass      resq 1
    .slice     resq 1
    .lane      resq 1
    .index     resq 1       ; position within the segment
    .ctx       resb BLAKE2B_size
    .h0        resb 64
    .seed      resb 8       ; must follow .h0: block index, lane
    .word      resd 1
endstruc
%define ST_FRAME ((ST_size + 15) & -16)

; absorb a 32-bit value into H0
%macro PUT32 1
    mov rax, %1
    mov [rbp + ST.word], eax
    lea rdi, [rbp + ST.ctx]
    lea rsi, [rbp + ST.word]
    mov edx, 4
    call blake2b_update
%endmacro

; absorb a length-prefixed string given by two ARGON2 fields
%macro PUTSTR 2
    PUT32 [rbx + %2]
    lea rdi, [rbp + ST.ctx]
    mov rsi, [rbx + %1]
    mov rdx, [rbx + %2]
    call blake2b_update
%endmacro

; next_addresses: the data-independent stream of reference positions
next_addresses:
    mov rax, [rbp + ST.input]
    inc qword [rax + 6 * 8]
    mov rdi, [rbp + ST.addr]
    mov rsi, [rbp + ST.zero]
    mov rdx, rax
    xor ecx, ecx
    call g_block
    mov rdi, [rbp + ST.addr]
    mov rsi, [rbp + ST.zero]
    mov rdx, rdi
    xor ecx, ecx
    jmp g_block

; fill_segment: blocks of (pass, lane, slice)
fill_segment:
    push rbx
    push r12
    push r13
    push r14
    push r15
    xor r14d, r14d                  ; data-independent addressing?
    cmp qword [rbp + ST.pass], 0
    jne .start
    cmp qword [rbp + ST.slice], 2
    jae .start
    mov r14d, 1
    mov rdi, [rbp + ST.input]
    mov ecx, BLOCK / 8
    xor eax, eax
    rep stosq
    mov rdi, [rbp + ST.input]
    mov rax, [rbp + ST.pass]
    mov [rdi], rax
    mov rax, [rbp + ST.lane]
    mov [rdi + 8], rax
    mov rax, [rbp + ST.slice]
    mov [rdi + 16], rax
    mov rax, [rbp + ST.mprime]
    mov [rdi + 24], rax
    mov rax, [rbp + ST.passes]
    mov [rdi + 32], rax
    mov qword [rdi + 40], 2         ; argon2id
.start:
    mov qword [rbp + ST.index], 0
    mov rax, [rbp + ST.pass]
    or rax, [rbp + ST.slice]
    jnz .block
    mov qword [rbp + ST.index], 2   ; blocks 0 and 1 come from H0
    call next_addresses             ; only reached with r14d = 1
.block:
    mov rax, [rbp + ST.index]
    cmp rax, [rbp + ST.seg_len]
    jae .done

    mov rbx, [rbp + ST.slice]       ; rbx = column of the block being made
    imul rbx, [rbp + ST.seg_len]
    add rbx, rax
    mov r12, [rbp + ST.lane]        ; r12 = first block of this lane
    imul r12, [rbp + ST.lane_len]
    lea r13, [rbx - 1]              ; r13 = previous column, wrapping
    test rbx, rbx
    jnz .have_prev
    mov r13, [rbp + ST.lane_len]
    dec r13
.have_prev:
    add r13, r12
    add rbx, r12                    ; rbx = block number of the new block
    shl r13, 10
    add r13, [rbp + ST.mem]         ; r13 = previous block

    ; r15 = J2:J1
    test r14d, r14d
    jz .dependent
    mov rax, [rbp + ST.index]
    and eax, 127
    jnz .independent
    call next_addresses
.independent:
    mov rax, [rbp + ST.index]
    and eax, 127
    mov rcx, [rbp + ST.addr]
    mov r15, [rcx + 8 * rax]
    jmp .choose
.dependent:
    mov r15, [r13]

.choose:
    mov rax, r15                    ; reference lane = J2 mod lanes
    shr rax, 32
    xor edx, edx
    div qword [rbp + ST.lanes]
    mov r8, rdx                     ; r8 = reference lane
    mov rax, [rbp + ST.pass]
    or rax, [rbp + ST.slice]
    jnz .area
    mov r8, [rbp + ST.lane]
.area:
    ; r9 = number of blocks that may be referenced
    mov r9, [rbp + ST.slice]        ; pass 0: the finished slices
    imul r9, [rbp + ST.seg_len]
    cmp qword [rbp + ST.pass], 0
    je .have_base
    mov r9, [rbp + ST.lane_len]     ; later: everything but this segment
    sub r9, [rbp + ST.seg_len]
.have_base:
    cmp r8, [rbp + ST.lane]
    jne .other_lane
    add r9, [rbp + ST.index]        ; same lane: plus this segment so far,
    dec r9                          ; minus the previous block
    jmp .map
.other_lane:
    cmp qword [rbp + ST.index], 0
    jne .map
    dec r9
.map:
    mov eax, r15d                   ; J1, skewed towards recent blocks
    imul rax, rax
    shr rax, 32
    imul rax, r9
    shr rax, 32
    mov rcx, r9
    dec rcx
    sub rcx, rax                    ; relative position
    cmp qword [rbp + ST.pass], 0
    je .absolute
    cmp qword [rbp + ST.slice], 3
    je .absolute
    mov rax, [rbp + ST.slice]
    inc rax
    imul rax, [rbp + ST.seg_len]
    add rcx, rax
.absolute:
    mov rax, rcx
    xor edx, edx
    div qword [rbp + ST.lane_len]
    imul r8, [rbp + ST.lane_len]
    add rdx, r8
    shl rdx, 10
    add rdx, [rbp + ST.mem]         ; rdx = reference block

    mov rdi, rbx
    shl rdi, 10
    add rdi, [rbp + ST.mem]
    mov rsi, r13
    xor ecx, ecx
    cmp qword [rbp + ST.pass], 0
    setne cl
    call g_block

    inc qword [rbp + ST.index]
    jmp .block
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; argon2id(params) -> 0 | -errno
FUNC argon2id
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, ST_FRAME
    mov rbx, rdi                    ; params
    mov rbp, rsp

    ; refuse parameters outside the RFC's ranges or our limits
    mov rax, -EINVAL
    mov rcx, [rbx + ARGON2.t]
    dec rcx
    cmp rcx, ARGON2_MAX_T - 1
    ja .out
    mov rcx, [rbx + ARGON2.p]
    dec rcx
    cmp rcx, ARGON2_MAX_P - 1
    ja .out
    mov rcx, [rbx + ARGON2.p]
    shl rcx, 3
    cmp [rbx + ARGON2.m], rcx
    jb .out
    cmp qword [rbx + ARGON2.m], ARGON2_MAX_M
    ja .out
    cmp qword [rbx + ARGON2.out_len], 4
    jb .out

    mov rax, [rbx + ARGON2.t]
    mov [rbp + ST.passes], rax
    mov rcx, [rbx + ARGON2.p]
    mov [rbp + ST.lanes], rcx
    mov rax, [rbx + ARGON2.m]
    xor edx, edx
    shl rcx, 2
    div rcx                         ; blocks per segment
    mov [rbp + ST.seg_len], rax
    lea rdx, [4 * rax]
    mov [rbp + ST.lane_len], rdx
    imul rdx, [rbp + ST.lanes]
    mov [rbp + ST.mprime], rdx

    lea rsi, [rdx + 4]              ; + input, address, zero and result
    shl rsi, 10
    mov [rbp + ST.map_len], rsi
    xor edi, edi
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_PRIVATE | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    cmp rax, -4095
    jae .out
    mov [rbp + ST.mem], rax
    mov rcx, [rbp + ST.mprime]
    shl rcx, 10
    add rcx, rax
    mov [rbp + ST.input], rcx
    add rcx, BLOCK
    mov [rbp + ST.addr], rcx
    add rcx, BLOCK
    mov [rbp + ST.zero], rcx

    ; H0 over every parameter
    lea rdi, [rbp + ST.ctx]
    mov esi, 64
    call blake2b_init
    PUT32 [rbx + ARGON2.p]
    PUT32 [rbx + ARGON2.out_len]
    PUT32 [rbx + ARGON2.m]
    PUT32 [rbx + ARGON2.t]
    PUT32 0x13
    PUT32 2                         ; argon2id
    PUTSTR ARGON2.pass, ARGON2.pass_len
    PUTSTR ARGON2.salt, ARGON2.salt_len
    PUTSTR ARGON2.secret, ARGON2.secret_len
    PUTSTR ARGON2.ad, ARGON2.ad_len
    lea rdi, [rbp + ST.ctx]
    lea rsi, [rbp + ST.h0]
    call blake2b_final

    ; the first two blocks of every lane
    xor r12d, r12d                  ; lane
.seed_lane:
    mov [rbp + ST.seed + 4], r12d
    xor r13d, r13d                  ; column 0, 1
.seed_column:
    mov [rbp + ST.seed], r13d
    mov rdi, r12
    imul rdi, [rbp + ST.lane_len]
    add rdi, r13
    shl rdi, 10
    add rdi, [rbp + ST.mem]
    mov esi, BLOCK
    lea rdx, [rbp + ST.h0]
    mov ecx, 72
    call hprime
    inc r13d
    cmp r13d, 2
    jb .seed_column
    inc r12
    cmp r12, [rbp + ST.lanes]
    jb .seed_lane

    mov qword [rbp + ST.pass], 0
.pass:
    mov qword [rbp + ST.slice], 0
.slice:
    mov qword [rbp + ST.lane], 0
.lane:
    call fill_segment
    inc qword [rbp + ST.lane]
    mov rax, [rbp + ST.lane]
    cmp rax, [rbp + ST.lanes]
    jb .lane
    inc qword [rbp + ST.slice]
    cmp qword [rbp + ST.slice], 4
    jb .slice
    inc qword [rbp + ST.pass]
    mov rax, [rbp + ST.pass]
    cmp rax, [rbp + ST.passes]
    jb .pass

    ; XOR the last block of every lane, then stretch it to the output
    mov r14, [rbp + ST.zero]
    add r14, BLOCK                  ; result block, still zero
    xor r12d, r12d
.fold_lane:
    lea rsi, [r12 + 1]
    imul rsi, [rbp + ST.lane_len]
    dec rsi
    shl rsi, 10
    add rsi, [rbp + ST.mem]
    xor eax, eax
.fold:
    vmovdqu ymm0, [r14 + rax]
    vpxor ymm0, ymm0, [rsi + rax]
    vmovdqu [r14 + rax], ymm0
    add eax, 32
    cmp eax, BLOCK
    jb .fold
    inc r12
    cmp r12, [rbp + ST.lanes]
    jb .fold_lane
    vzeroupper

    mov rdi, [rbx + ARGON2.out]
    mov rsi, [rbx + ARGON2.out_len]
    mov rdx, r14
    mov ecx, BLOCK
    call hprime

    mov rdi, [rbp + ST.mem]
    mov rsi, [rbp + ST.map_len]
    SYSCALL SYS_munmap
    xor eax, eax
.out:
    add rsp, ST_FRAME
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
