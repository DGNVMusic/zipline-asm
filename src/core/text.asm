; Text utilities that behave like their JavaScript counterparts upstream:
; trim, percent encoding, the `ms` and `bytes` packages, ISO dates and ids.

%include "macros.inc"
%include "structs.inc"
%include "app.inc"

extern sb_put, sb_putc, mem_eq, mem_eq_nocase, random_bytes, utf8_valid
extern hex_encode

section .rodata
hexdigits: db "0123456789ABCDEF"
base36:    db "0123456789abcdefghijklmnopqrstuvwxyz"

; unit name, milliseconds
%macro UNIT 2
    %strlen %%n %1
    db %%n, %1
    dq %2
%endmacro
units:
    UNIT "ms", 1
    UNIT "msec", 1
    UNIT "msecs", 1
    UNIT "millisecond", 1
    UNIT "milliseconds", 1
    UNIT "s", 1000
    UNIT "sec", 1000
    UNIT "secs", 1000
    UNIT "second", 1000
    UNIT "seconds", 1000
    UNIT "m", 60000
    UNIT "min", 60000
    UNIT "mins", 60000
    UNIT "minute", 60000
    UNIT "minutes", 60000
    UNIT "h", 3600000
    UNIT "hr", 3600000
    UNIT "hrs", 3600000
    UNIT "hour", 3600000
    UNIT "hours", 3600000
    UNIT "d", 86400000
    UNIT "day", 86400000
    UNIT "days", 86400000
    UNIT "w", 604800000
    UNIT "week", 604800000
    UNIT "weeks", 604800000
    UNIT "y", 31557600000
    UNIT "yr", 31557600000
    UNIT "yrs", 31557600000
    UNIT "year", 31557600000
    UNIT "years", 31557600000
    db 0
sizes:
    UNIT "kb", 1 << 10
    UNIT "mb", 1 << 20
    UNIT "gb", 1 << 30
    UNIT "tb", 1 << 40
    UNIT "pb", 1 << 50
    db 0

section .text

; ws_at(rdi = ptr, rsi = remaining) -> eax = width of the JS whitespace there
ws_at:
    xor eax, eax
    test rsi, rsi
    jz .out
    movzx ecx, byte [rdi]
    cmp ecx, ' '
    je .one
    lea edx, [rcx - 9]
    cmp edx, 4
    jbe .one
    cmp ecx, 0x80
    jb .out
    cmp rsi, 2
    jb .out
    cmp word [rdi], 0xa0c2          ; U+00A0
    je .two
    cmp rsi, 3
    jb .out
    movzx edx, byte [rdi + 2]
    movzx ecx, word [rdi]
    shl edx, 16
    or ecx, edx                     ; three bytes, first in the low byte
    cmp ecx, 0x809ae1               ; U+1680
    je .three
    cmp ecx, 0x9f81e2               ; U+205F
    je .three
    cmp ecx, 0x8080e3               ; U+3000
    je .three
    cmp ecx, 0xbfbbef               ; U+FEFF
    je .three
    mov edx, ecx
    and edx, 0xffff
    cmp edx, 0x80e2                 ; U+2000 block
    jne .out
    shr ecx, 16
    cmp ecx, 0x8a
    jbe .three                      ; U+2000..U+200A
    cmp ecx, 0xa8
    je .three
    cmp ecx, 0xa9
    je .three
    cmp ecx, 0xaf
    je .three
.out:
    ret
.one:
    mov eax, 1
    ret
.two:
    mov eax, 2
    ret
.three:
    mov eax, 3
    ret

; trim(ptr, len) -> rax = ptr, rdx = len
FUNC trim
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi
.front:
    mov rdi, rbx
    mov rsi, r12
    call ws_at
    test eax, eax
    jz .back
    add rbx, rax
    sub r12, rax
    jmp .front
.back:
%assign width 1
%rep 3
    cmp r12, width
    jb .done
    lea rdi, [rbx + r12 - width]
    mov esi, width
    call ws_at
    cmp eax, width
    je .shorten %+ width
%assign width width + 1
%endrep
.done:
    mov rax, rbx
    mov rdx, r12
    pop r12
    pop rbx
    ret
.shorten1:
    dec r12
    jmp .back
.shorten2:
    sub r12, 2
    jmp .back
.shorten3:
    sub r12, 3
    jmp .back

; hexval(al) -> eax = 0..15 | -1
hexval:
    movzx eax, al
    lea ecx, [rax - '0']
    cmp ecx, 9
    jbe .digit
    or eax, 32
    lea ecx, [rax - 'a']
    cmp ecx, 5
    ja .bad
    lea eax, [rcx + 10]
    ret
.digit:
    mov eax, ecx
    ret
.bad:
    mov eax, -1
    ret

; pct_decode(dst, src, len, plus_is_space) -> length | -EINVAL
; dst needs len bytes. As decodeURIComponent, a bad escape or a result that is
; not UTF-8 fails.
FUNC pct_decode
    push rbx
    push r12
    push r13
    mov r12, rdi                    ; dst
    mov r13, rdi
    mov r8, rsi                     ; src
    lea r9, [rsi + rdx]             ; end
    mov r10d, ecx                   ; plus
.next:
    cmp r8, r9
    jae .done
    movzx eax, byte [r8]
    inc r8
    cmp al, '%'
    je .escape
    cmp al, '+'
    jne .store
    test r10d, r10d
    jz .store
    mov al, ' '
.store:
    mov [r12], al
    inc r12
    jmp .next
.escape:
    mov rax, r9
    sub rax, r8
    cmp rax, 2
    jb .bad
    mov al, [r8]
    call hexval
    test eax, eax
    js .bad
    mov ebx, eax
    mov al, [r8 + 1]
    call hexval
    test eax, eax
    js .bad
    shl ebx, 4
    or eax, ebx
    add r8, 2
    jmp .store
.done:
    sub r12, r13
    mov rdi, r13
    mov rsi, r12
    call utf8_valid
    test eax, eax
    jz .bad
    mov rax, r12
    jmp .out
.bad:
    mov rax, -EINVAL
.out:
    pop r13
    pop r12
    pop rbx
    ret

; pct_encode(sb, ptr, len): as encodeURIComponent
FUNC pct_encode
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    lea r13, [rsi + rdx]
.next:
    cmp r12, r13
    jae .out
    movzx eax, byte [r12]
    mov ecx, eax
    or ecx, 32
    sub ecx, 'a'
    cmp ecx, 25
    jbe .plain
    lea ecx, [rax - '0']
    cmp ecx, 9
    jbe .plain
%assign i 0
%rep 9
  %substr c "-_.!~*'()" i + 1
    cmp al, c
    je .plain
  %assign i i + 1
%endrep
    mov rdi, rbx
    mov esi, '%'
    call sb_putc
    movzx eax, byte [r12]
    shr eax, 4
    lea rcx, [hexdigits]
    movzx esi, byte [rcx + rax]
    call sb_putc
    movzx eax, byte [r12]
    and eax, 15
    lea rcx, [hexdigits]
    movzx esi, byte [rcx + rax]
    call sb_putc
    inc r12
    jmp .next
.plain:
    mov rdi, rbx
    movzx esi, byte [r12]
    call sb_putc
    inc r12
    jmp .next
.out:
    pop r13
    pop r12
    pop rbx
    ret

; scan_digits(r8 = cursor, r9 = end) -> rax = value, ecx = digit count
; Stops counting at 15 digits so later arithmetic cannot overflow.
scan_digits:
    xor eax, eax
    xor ecx, ecx
.next:
    cmp r8, r9
    jae .out
    movzx edx, byte [r8]
    sub edx, '0'
    cmp edx, 9
    ja .out
    inc r8
    inc ecx
    cmp ecx, 15
    ja .next
    imul rax, rax, 10
    add rax, rdx
    jmp .next
.out:
    ret

; unit_lookup(rdi = name, rsi = len, rdx = table) -> rax = multiplier | 0
unit_lookup:
    push rbx
    push r12
    push r13
    mov rbx, rdx
    mov r12, rdi
    mov r13, rsi
.next:
    movzx eax, byte [rbx]
    test eax, eax
    jz .out
    mov rdi, r12
    mov rsi, r13
    lea rdx, [rbx + 1]
    mov ecx, eax
    push rax
    call mem_eq_nocase
    pop rcx
    test eax, eax
    jnz .found
    lea rbx, [rbx + rcx + 9]
    jmp .next
.found:
    mov rax, [rbx + rcx + 1]
.out:
    pop r13
    pop r12
    pop rbx
    ret

; number_unit(ptr, len, table, default_multiplier) -> floor(number * unit)
;   -> rax >= 0 | -EINVAL (no digits, unknown unit or too large)
; "1.5h" style: up to six decimals count.
number_unit:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r14, rdx                    ; table
    mov r15, rcx                    ; default
    mov r8, rdi
    lea r9, [rdi + rsi]
    call scan_digits
    cmp ecx, 15
    ja .bad
    mov rbx, rax                    ; whole part
    mov r10d, ecx                   ; digits seen
    xor r12d, r12d                  ; fraction
    mov r13d, 1                     ; scale
    cmp r8, r9
    jae .no_digits_check
    cmp byte [r8], '.'
    jne .no_digits_check
    inc r8
    xor r11d, r11d
.fraction:
    cmp r8, r9
    jae .fraction_done
    movzx edx, byte [r8]
    sub edx, '0'
    cmp edx, 9
    ja .fraction_done
    inc r8
    inc r11d
    cmp r13, 1000000
    jae .fraction
    imul r12, r12, 10
    add r12, rdx
    imul r13, r13, 10
    jmp .fraction
.fraction_done:
    test r11d, r11d
    jz .bad                         ; "1." is not a number here
    add r10d, r11d
.no_digits_check:
    test r10d, r10d
    jz .bad
.spaces:
    cmp r8, r9
    jae .no_unit
    cmp byte [r8], ' '
    jne .unit
    inc r8
    jmp .spaces
.no_unit:
    mov rax, r15
    jmp .scale
.unit:
    mov rdi, r8
    mov rsi, r9
    sub rsi, r8
    mov rdx, r14
    call unit_lookup
    test rax, rax
    jz .bad
.scale:
    mov rcx, rax                    ; multiplier
    imul rax, rbx
    jo .bad
    mov rbx, rax
    mov rax, rcx
    mul r12                         ; fraction * multiplier
    div r13
    add rax, rbx
    js .bad
    jmp .out
.bad:
    mov rax, -EINVAL
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; parse_duration(ptr, len) -> milliseconds | -EINVAL     (the `ms` package)
; Negative durations are refused: nothing here has a use for them.
FUNC parse_duration
    lea rdx, [units]
    mov ecx, 1
    jmp number_unit

; parse_size(ptr, len) -> bytes | -EINVAL                (the `bytes` package)
; As upstream, a string that is not "<number><unit>" counts its leading digits.
FUNC parse_size
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi
    lea rdx, [sizes]
    mov ecx, 1
    call number_unit
    test rax, rax
    jns .out
    mov r8, rbx
    lea r9, [rbx + r12]
    call scan_digits
    test ecx, ecx
    jnz .out
    mov rax, -EINVAL
.out:
    pop r12
    pop rbx
    ret

; days_from_civil(rdi = year, rsi = month, rdx = day) -> rax (year >= 1)
days_from_civil:
    mov r8, rdx                     ; day
    mov rax, rdi
    cmp rsi, 2
    ja .year_known
    dec rax
.year_known:
    xor edx, edx
    mov ecx, 400
    div rcx
    mov r9, rax                     ; era
    mov r10, rdx                    ; year of era
    lea rax, [rsi - 3]
    cmp rsi, 2
    ja .month_known
    lea rax, [rsi + 9]
.month_known:
    imul rax, rax, 153
    add rax, 2
    xor edx, edx
    mov ecx, 5
    div rcx
    lea r11, [rax + r8 - 1]         ; day of year
    imul rax, r10, 365
    add r11, rax
    mov rax, r10
    shr rax, 2
    add r11, rax
    mov rax, r10
    xor edx, edx
    mov ecx, 100
    div rcx
    sub r11, rax                    ; day of era
    imul rax, r9, 146097
    add rax, r11
    sub rax, 719468
    ret

; FIXED count, minimum, maximum -> rax        (r8/r9 cursor, else .bad)
%macro FIXED 3
    call scan_digits
    cmp ecx, %1
    jne .bad
    cmp rax, %2
    jb .bad
    cmp rax, %3
    ja .bad
%endmacro

; EXPECT char
%macro EXPECT 1
    cmp r8, r9
    jae .bad
    cmp byte [r8], %1
    jne .bad
    inc r8
%endmacro

; parse_iso_date(ptr, len) -> milliseconds since 1970 | -EINVAL
; YYYY-MM-DD[(T| )HH:MM[:SS[.fff]]][Z|+HH:MM|-HHMM]; no zone means UTC.
FUNC parse_iso_date
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r8, rdi
    lea r9, [rdi + rsi]
    FIXED 4, 1970, 9999
    mov r12, rax
    EXPECT '-'
    FIXED 2, 1, 12
    mov r13, rax
    EXPECT '-'
    FIXED 2, 1, 31
    mov rdi, r12
    mov rsi, r13
    mov rdx, rax
    push r8
    push r9
    call days_from_civil
    pop r9
    pop r8
    imul rbx, rax, 86400000         ; result
    cmp r8, r9
    jae .done
    movzx eax, byte [r8]
    inc r8
    cmp al, ' '
    je .time
    or al, 32
    cmp al, 't'
    jne .bad
.time:
    FIXED 2, 0, 23
    imul rax, rax, 3600000
    add rbx, rax
    EXPECT ':'
    FIXED 2, 0, 59
    imul rax, rax, 60000
    add rbx, rax
    cmp r8, r9
    jae .done
    cmp byte [r8], ':'
    jne .zone
    inc r8
    FIXED 2, 0, 59
    imul rax, rax, 1000
    add rbx, rax
    cmp r8, r9
    jae .done
    cmp byte [r8], '.'
    jne .zone
    inc r8
    mov r14d, 100
.millis:
    cmp r8, r9
    jae .done
    movzx eax, byte [r8]
    sub eax, '0'
    cmp eax, 9
    ja .zone
    inc r8
    imul eax, r14d
    add rbx, rax
    mov eax, r14d
    xor edx, edx
    mov ecx, 10
    div ecx
    mov r14d, eax
    jmp .millis
.zone:
    cmp r8, r9
    jae .done
    movzx eax, byte [r8]
    inc r8
    cmp al, '+'
    je .east
    cmp al, '-'
    je .west
    or al, 32
    cmp al, 'z'
    jne .bad
    jmp .end
.east:
    mov r15, -1                     ; east of UTC: subtract
    jmp .offset
.west:
    mov r15d, 1
.offset:
    mov rdx, r9
    sub rdx, r8
    cmp rdx, 4
    jb .bad
    mov r14, r9
    lea r9, [r8 + 2]
    FIXED 2, 0, 23
    imul r12, rax, 3600000
    mov r9, r14
    cmp byte [r8], ':'
    jne .offset_minutes
    inc r8
.offset_minutes:
    FIXED 2, 0, 59
    imul rax, rax, 60000
    add rax, r12
    imul rax, r15
    add rbx, rax
.end:
    cmp r8, r9
    jne .bad
.done:
    mov rax, rbx
    jmp .out
.bad:
    mov rax, -EINVAL
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; random_below(n <= 2^32) -> 0 .. n-1 | -errno, without modulo bias
FUNC random_below
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov rax, 1 << 32
    xor edx, edx
    div rbx
    imul rax, rbx
    mov r12, rax                    ; reject at or above this
.again:
    mov rdi, rsp
    mov esi, 4
    call random_bytes
    test rax, rax
    js .out
    mov eax, [rsp]
    cmp rax, r12
    jae .again
    xor edx, edx
    div rbx
    mov rax, rdx
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; make_cuid(dst): 24 characters in the shape of a cuid2 id
FUNC make_cuid
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov edi, 26
    call random_below
    add eax, 'a'
    mov [rbx], al
    mov r12d, 1
.next:
    mov edi, 36
    call random_below
    lea rcx, [base36]
    mov al, [rcx + rax]
    mov [rbx + r12], al
    inc r12
    cmp r12, 24
    jb .next
    add rsp, 8
    pop r12
    pop rbx
    ret

; make_uuid(dst): a version 4 UUID, 36 characters
FUNC make_uuid
    push rbx
    push r12
    sub rsp, 24
    mov rbx, rdi
    mov rdi, rsp
    mov esi, 16
    call random_bytes
    and byte [rsp + 6], 0x0f
    or byte [rsp + 6], 0x40
    and byte [rsp + 8], 0x3f
    or byte [rsp + 8], 0x80
    xor r12d, r12d                  ; input offset
%macro GROUP 1
    mov rdi, rbx
    lea rsi, [rsp + r12]
    mov edx, %1
    call hex_encode
    mov rbx, rax
    add r12, %1
%endmacro
    GROUP 4
    mov byte [rbx], '-'
    inc rbx
    GROUP 2
    mov byte [rbx], '-'
    inc rbx
    GROUP 2
    mov byte [rbx], '-'
    inc rbx
    GROUP 2
    mov byte [rbx], '-'
    inc rbx
    GROUP 6
    add rsp, 24
    pop r12
    pop rbx
    ret
