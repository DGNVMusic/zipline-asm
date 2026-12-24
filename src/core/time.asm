; Clocks and UTC date formatting.

%include "macros.inc"
%include "structs.inc"

extern sb_put, sb_putc, sb_put_pad

section .rodata
wday_names:  db "SunMonTueWedThuFriSat"
month_names: db "JanFebMarAprMayJunJulAugSepOctNovDec"
LSTR sep_comma, ", "
LSTR suffix_gmt, " GMT"

section .text

; time_now() -> seconds since the epoch
FUNC time_now
    sub rsp, 16
    mov edi, CLOCK_REALTIME
    mov rsi, rsp
    SYSCALL SYS_clock_gettime
    mov rax, [rsp]
    add rsp, 16
    ret

; time_now_ms() -> milliseconds since the epoch
FUNC time_now_ms
    sub rsp, 16
    mov edi, CLOCK_REALTIME
    mov rsi, rsp
    SYSCALL SYS_clock_gettime
    mov rax, [rsp + 8]
    xor edx, edx
    mov ecx, 1000000
    div rcx
    imul rcx, [rsp], 1000
    add rax, rcx
    add rsp, 16
    ret

; time_mono_ms() -> monotonic milliseconds
FUNC time_mono_ms
    sub rsp, 16
    mov edi, CLOCK_MONOTONIC
    mov rsi, rsp
    SYSCALL SYS_clock_gettime
    mov rax, [rsp + 8]
    xor edx, edx
    mov ecx, 1000000
    div rcx
    imul rcx, [rsp], 1000
    add rax, rcx
    add rsp, 16
    ret

; time_civil(epoch_seconds >= 0, dt_out)
; The date part is Howard Hinnant's civil_from_days.
FUNC time_civil
    mov rax, rdi
    xor edx, edx
    mov ecx, 86400
    div rcx
    mov r8, rax                 ; days since 1970-01-01
    mov rax, rdx
    xor edx, edx
    mov ecx, 3600
    div rcx
    mov [rsi + DT.hour], rax
    mov rax, rdx
    xor edx, edx
    mov ecx, 60
    div rcx
    mov [rsi + DT.min], rax
    mov [rsi + DT.sec], rdx

    lea rax, [r8 + 4]           ; 1970-01-01 was a Thursday
    xor edx, edx
    mov ecx, 7
    div rcx
    mov [rsi + DT.wday], rdx

    lea rax, [r8 + 719468]
    xor edx, edx
    mov ecx, 146097
    div rcx
    mov r9, rax                 ; era
    mov r10, rdx                ; day of era

    ; yoe = (doe - doe/1460 + doe/36524 - doe/146096) / 365
    mov r11, r10
    mov rax, r10
    xor edx, edx
    mov ecx, 1460
    div rcx
    sub r11, rax
    mov rax, r10
    xor edx, edx
    mov ecx, 36524
    div rcx
    add r11, rax
    mov rax, r10
    xor edx, edx
    mov ecx, 146096
    div rcx
    sub r11, rax
    mov rax, r11
    xor edx, edx
    mov ecx, 365
    div rcx
    mov r11, rax                ; year of era
    imul r9, r9, 400
    add r9, r11                 ; year, counting from March

    ; doy = doe - (365*yoe + yoe/4 - yoe/100)
    imul r8, r11, 365
    mov rax, r11
    shr rax, 2
    add r8, rax
    mov rax, r11
    xor edx, edx
    mov ecx, 100
    div rcx
    sub r8, rax
    sub r10, r8                 ; day of year

    lea rax, [r10 + r10 * 4 + 2]
    xor edx, edx
    mov ecx, 153
    div rcx
    mov r11, rax                ; month, March = 0

    imul rax, r11, 153
    add rax, 2
    xor edx, edx
    mov ecx, 5
    div rcx
    sub r10, rax
    inc r10
    mov [rsi + DT.day], r10

    lea rax, [r11 + 3]
    cmp r11, 10
    jb .month_done
    lea rax, [r11 - 9]
.month_done:
    mov [rsi + DT.month], rax
    cmp rax, 2
    ja .year_done
    inc r9
.year_done:
    mov [rsi + DT.year], r9
    ret

; PUT_FIELD dt_field, width       (sb in rbx, DT at rsp)
%macro PUT_FIELD 2
    mov rdi, rbx
    mov rsi, [rsp + %1]
    mov edx, %2
    call sb_put_pad
%endmacro

%macro PUT_CHAR 1
    mov rdi, rbx
    mov esi, %1
    call sb_putc
%endmacro

; time_fmt_iso(sb, epoch): 2026-12-24T12:34:56          (preserves rdi)
FUNC time_fmt_iso
    push rbx
    sub rsp, DT_size
    mov rbx, rdi
    mov rdi, rsi
    mov rsi, rsp
    call time_civil
    PUT_FIELD DT.year, 4
    PUT_CHAR '-'
    PUT_FIELD DT.month, 2
    PUT_CHAR '-'
    PUT_FIELD DT.day, 2
    PUT_CHAR 'T'
    PUT_FIELD DT.hour, 2
    PUT_CHAR ':'
    PUT_FIELD DT.min, 2
    PUT_CHAR ':'
    PUT_FIELD DT.sec, 2
    mov rdi, rbx
    add rsp, DT_size
    pop rbx
    ret

; time_fmt_http(sb, epoch): Thu, 24 Dec 2026 12:34:56 GMT     (preserves rdi)
FUNC time_fmt_http
    push rbx
    sub rsp, DT_size
    mov rbx, rdi
    mov rdi, rsi
    mov rsi, rsp
    call time_civil

    imul rax, [rsp + DT.wday], 3
    lea rsi, [wday_names]
    add rsi, rax
    mov rdi, rbx
    mov edx, 3
    call sb_put
    lea rsi, [sep_comma]
    mov edx, sep_comma_len
    call sb_put
    PUT_FIELD DT.day, 2
    PUT_CHAR ' '
    imul rax, [rsp + DT.month], 3
    lea rsi, [month_names - 3]
    add rsi, rax
    mov rdi, rbx
    mov edx, 3
    call sb_put
    PUT_CHAR ' '
    PUT_FIELD DT.year, 4
    PUT_CHAR ' '
    PUT_FIELD DT.hour, 2
    PUT_CHAR ':'
    PUT_FIELD DT.min, 2
    PUT_CHAR ':'
    PUT_FIELD DT.sec, 2
    mov rdi, rbx
    lea rsi, [suffix_gmt]
    mov edx, suffix_gmt_len
    call sb_put
    add rsp, DT_size
    pop rbx
    ret
