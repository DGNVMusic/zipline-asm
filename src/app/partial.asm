; What is known about unfinished chunked uploads (src/lib/api/partial.ts).
; Upstream keeps a map in its one process; here it is a table the workers
; share. Each chunk is appended to one file in the temporary directory as it
; arrives, so the last one only has to move it into place.
;
; A worker holds at most one upload at a time, its "claim":
;   partial_claim or partial_begin, then partial_wait (more to come) or
;   partial_end (finished, or failed).

%include "macros.inc"
%include "structs.inc"

extern mem_eq, mem_copy, ralloc, random_chars, time_mono_ms
extern sha256_desc, hash_oneshot, st_temp_dir, dir_each

%define SLOTS       128
%define PER_ACTOR   4
%define TIMEOUT     (30 * 60 * 1000)        ; milliseconds without a chunk
%define IDENT_LEN   8
%define TOKEN_LEN   48
%define FREE        0
%define WAITING     1
%define CLAIMED     2

struc PS
    .state    resq 1
    .deadline resq 1
    .length   resq 1            ; bytes received
    .total    resq 1            ; bytes announced
    .chunks   resq 1
    .ident    resb IDENT_LEN
    .token    resb TOKEN_LEN    ; for the next chunk
    ; SHA-256 of each, in this order
    .actor    resb 32           ; who is sending
    .folder   resb 32
    .request  resb 32           ; the file request
    .owner    resb 32           ; whose quota it counts against
endstruc
%define MAPPING (8 + SLOTS * PS_size)
%define KEYS 128                ; bytes of the four hashes

section .rodata
LSTR partial_prefix, "zipline_partial_"
LSTR data_suffix, "_data"

section .bss align=8
table:   resq 1                 ; a lock word, then the slots
claim:   resq 1                 ; this worker's slot, or 0
held:    resb IDENT_LEN         ; its identifier: a slot may be taken over
path:    resb 4608
fresh:   resb TOKEN_LEN
orphan:  resb 4608

section .text

; partial_init() -> 0 | -errno: before the workers are forked
FUNC partial_init
    xor edi, edi
    mov esi, MAPPING
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_SHARED | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    cmp rax, -4095
    jae .out
    mov [table], rax
    xor eax, eax
.out:
    ret

; partial_hash(ptr, len, out32)
FUNC partial_hash
    mov rcx, rdx
    mov rdx, rsi
    mov rsi, rdi
    lea rdi, [sha256_desc]
    jmp hash_oneshot

lock_table:
    mov r8, [table]
.again:
    mov eax, 1
    xchg eax, [r8]
    test eax, eax
    jz .locked
    pause
    jmp .again
.locked:
    ret

unlock_table:
    mov rax, [table]
    mov dword [rax], 0
    ret

; data_path(ident, out): "<temporary directory>/zipline_partial_<ident>_data"
data_path:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov rdx, [st_temp_dir + 8]
    cmp rdx, 4500
    ja .long
    mov rdi, r12
    mov rsi, [st_temp_dir]
    call mem_copy
    mov byte [rax], '/'
    lea rdi, [rax + 1]
    lea rsi, [partial_prefix]
    mov edx, partial_prefix_len
    call mem_copy
    mov rdi, rax
    mov rsi, rbx
    mov edx, IDENT_LEN
    call mem_copy
    mov rdi, rax
    lea rsi, [data_suffix]
    mov edx, data_suffix_len
    call mem_copy
    mov byte [rax], 0
    jmp .out
.long:
    mov byte [r12], 0
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; drop(slot): forget it and remove its bytes (the table is locked)
drop:
    push rbx
    mov rbx, rdi
    lea rdi, [rbx + PS.ident]
    lea rsi, [orphan]
    call data_path
    mov edi, AT_FDCWD
    lea rsi, [orphan]
    xor edx, edx
    SYSCALL SYS_unlinkat
    mov qword [rbx + PS.state], FREE
    pop rbx
    ret

; expire(): drop the uploads nobody has continued (the table is locked)
expire:
    push rbx
    push r12
    push r13
    call time_mono_ms
    mov r12, rax
    mov rbx, [table]
    add rbx, 8
    mov r13d, SLOTS
.next:
    cmp qword [rbx + PS.state], FREE
    je .keep
    cmp [rbx + PS.deadline], r12
    ja .keep
    mov rdi, rbx
    call drop
.keep:
    add rbx, PS_size
    dec r13d
    jnz .next
    pop r13
    pop r12
    pop rbx
    ret

; take(slot): it becomes this worker's claim
take:
    push rbx
    mov rbx, rdi
    mov qword [rbx + PS.state], CLAIMED
    mov qword [rbx + PS.token], 0   ; a token works once
    call time_mono_ms
    add rax, TIMEOUT
    mov [rbx + PS.deadline], rax
    mov [claim], rbx
    mov rax, [rbx + PS.ident]
    mov [held], rax
    pop rbx
    ret

; partial_claim(token, len, keys, start, total) -> 1 | 0: the upload this token
; continues, if keys (actor, folder, request: 96 bytes) and the range fit
FUNC partial_claim
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov qword [claim], 0
    cmp rsi, TOKEN_LEN
    jne .none
    mov r12, rdi                    ; token
    mov r13, rdx                    ; keys
    mov r14, rcx                    ; start
    mov r15, r8                     ; total
    call lock_table
    call expire
    mov rbx, [table]
    add rbx, 8
    push SLOTS
.next:
    cmp qword [rbx + PS.state], WAITING
    jne .further
    lea rdi, [rbx + PS.token]
    mov esi, TOKEN_LEN
    mov rdx, r12
    mov ecx, TOKEN_LEN
    call mem_eq
    test eax, eax
    jz .further
    lea rdi, [rbx + PS.actor]
    mov esi, 96
    mov rdx, r13
    mov ecx, 96
    call mem_eq
    test eax, eax
    jz .stop
    cmp [rbx + PS.length], r14
    jne .stop
    cmp [rbx + PS.total], r15
    jne .stop
    mov rdi, rbx
    call take
    pop rax
    call unlock_table
    mov eax, 1
    jmp .out
.further:
    add rbx, PS_size
    dec qword [rsp]
    jnz .next
.stop:
    pop rax
    call unlock_table
.none:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; partial_begin(keys, total) -> 1 | 0 when the sender has too many already or
; the table is full. keys: actor, folder, request, owner (128 bytes).
FUNC partial_begin
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov qword [claim], 0
    mov r12, rdi
    mov r13, rsi
    call lock_table
    call expire
    mov rbx, [table]
    add rbx, 8
    mov r14d, SLOTS
    xor r15d, r15d                  ; the sender's
    push 0                          ; a free slot
.next:
    cmp qword [rbx + PS.state], FREE
    jne .used
    mov [rsp], rbx
    jmp .further
.used:
    lea rdi, [rbx + PS.actor]
    mov esi, 32
    mov rdx, r12
    mov ecx, 32
    call mem_eq
    add r15d, eax
.further:
    add rbx, PS_size
    dec r14d
    jnz .next
    pop rbx
    cmp r15d, PER_ACTOR
    jae .no
    test rbx, rbx
    jz .no
    mov rdi, rbx
    mov ecx, PS_size / 8
    xor eax, eax
    rep stosq
    mov [rbx + PS.total], r13
    lea rdi, [rbx + PS.actor]
    mov rsi, r12
    mov edx, KEYS
    call mem_copy
    lea rdi, [rbx + PS.ident]
    mov esi, IDENT_LEN
    call random_chars
    test rax, rax
    jnz .no
    mov rdi, rbx
    call take
    call unlock_table
    mov eax, 1
    jmp .out
.no:
    call unlock_table
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; partial_claimed() -> the claimed slot | 0 when there is none, or no longer
FUNC partial_claimed
    mov rax, [claim]
    test rax, rax
    jz .out
    cmp qword [rax + PS.state], CLAIMED
    jne .gone
    mov rcx, [held]
    cmp [rax + PS.ident], rcx
    je .out
.gone:
    xor eax, eax
.out:
    ret

; partial_length() -> the bytes the claimed upload has, -1 without a claim
FUNC partial_length
    call partial_claimed
    test rax, rax
    jz .none
    mov rax, [rax + PS.length]
    ret
.none:
    mov rax, -1
    ret

; partial_chunks() -> how many chunks the claimed upload has
FUNC partial_chunks
    call partial_claimed
    test rax, rax
    jz .out
    mov rax, [rax + PS.chunks]
.out:
    ret

; partial_path() -> rax = C path of the claimed upload's bytes | 0
FUNC partial_path
    push rbx
    call partial_claimed
    test rax, rax
    jz .out
    lea rdi, [rax + PS.ident]
    lea rsi, [path]
    call data_path
    lea rax, [path]
.out:
    pop rbx
    ret

; partial_advance(bytes): a chunk was added
FUNC partial_advance
    push rbx
    mov rbx, rdi
    call partial_claimed
    test rax, rax
    jz .out
    add [rax + PS.length], rbx
    inc qword [rax + PS.chunks]
.out:
    pop rbx
    ret

; partial_wait() -> rax = the token for the next chunk | 0, rdx = its length
FUNC partial_wait
    push rbx
    lea rdi, [fresh]
    mov esi, TOKEN_LEN
    call random_chars
    test rax, rax
    jnz .none
    call lock_table
    call partial_claimed
    test rax, rax
    jz .gone
    mov rbx, rax
    lea rdi, [rbx + PS.token]
    lea rsi, [fresh]
    mov edx, TOKEN_LEN
    call mem_copy
    call time_mono_ms
    add rax, TIMEOUT
    mov [rbx + PS.deadline], rax
    mov qword [rbx + PS.state], WAITING
    mov qword [claim], 0
    call unlock_table
    lea rax, [fresh]
    mov edx, TOKEN_LEN
    jmp .out
.gone:
    call unlock_table
.none:
    xor eax, eax
    xor edx, edx
.out:
    pop rbx
    ret

; partial_end(): give up the claim, and the bytes unless they were moved
FUNC partial_end
    sub rsp, 8
    cmp qword [claim], 0
    je .out
    call lock_table
    call partial_claimed
    test rax, rax
    jz .gone
    mov rdi, rax
    call drop
.gone:
    call unlock_table
    mov qword [claim], 0
.out:
    add rsp, 8
    ret

; partial_reserved(which, hash) -> rax = bytes, rdx = files: what unfinished
; uploads will add for an owner (which 0) or a file request (1), this worker's
; claim apart
FUNC partial_reserved
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12d, PS.owner
    test rdi, rdi
    jz .which
    mov r12d, PS.request
.which:
    mov r13, rsi                    ; hash
    xor r14d, r14d                  ; bytes
    xor r15d, r15d                  ; files
    call lock_table
    call expire
    mov rbx, [table]
    add rbx, 8
    push SLOTS
.next:
    cmp qword [rbx + PS.state], FREE
    je .further
    cmp rbx, [claim]
    je .further
    lea rdi, [rbx + r12]
    mov esi, 32
    mov rdx, r13
    mov ecx, 32
    call mem_eq
    test eax, eax
    jz .further
    add r14, [rbx + PS.total]
    inc r15
.further:
    add rbx, PS_size
    dec qword [rsp]
    jnz .next
    pop rax
    call unlock_table
    mov rax, r14
    mov rdx, r15
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; a file of the temporary directory: remove it when no upload owns it
stray:
    push rbx
    push r12
    push r13
    mov rbx, rdi                    ; name
    mov r12, rsi
    cmp rsi, partial_prefix_len + IDENT_LEN
    jb .out
    cmp rsi, 255
    ja .out
    mov esi, partial_prefix_len
    lea rdx, [partial_prefix]
    mov ecx, partial_prefix_len
    call mem_eq
    test eax, eax
    jz .out
    call lock_table
    mov r13, [table]
    add r13, 8
    push SLOTS
.next:
    cmp qword [r13 + PS.state], FREE
    je .further
    mov rax, [rbx + partial_prefix_len]
    cmp [r13 + PS.ident], rax
    je .owned
.further:
    add r13, PS_size
    dec qword [rsp]
    jnz .next
    mov rdx, [st_temp_dir + 8]
    cmp rdx, 4096
    ja .owned
    lea rdi, [orphan]
    mov rsi, [st_temp_dir]
    call mem_copy
    mov byte [rax], '/'
    lea rdi, [rax + 1]
    mov rsi, rbx
    lea rdx, [r12 + 1]
    call mem_copy
    mov edi, AT_FDCWD
    lea rsi, [orphan]
    xor edx, edx
    SYSCALL SYS_unlinkat
.owned:
    pop rax
    call unlock_table
.out:
    pop r13
    pop r12
    pop rbx
    ret

; partial_sweep(): run by the task process at start and every half hour
FUNC partial_sweep
    sub rsp, 8
    call lock_table
    call expire
    call unlock_table
    mov rdi, [st_temp_dir]
    lea rsi, [stray]
    xor edx, edx
    call dir_each
    add rsp, 8
    ret
