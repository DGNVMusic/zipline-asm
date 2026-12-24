%include "macros.inc"
%include "structs.inc"
%include "test.inc"

extern mem_eq_nocase, find_byte, parse_u64, fmt_u64
extern sb_init, sb_put, sb_putc, sb_put_u64, sb_put_pad
extern arena_init, arena_alloc, arena_reset
extern time_fmt_iso, time_fmt_http, json_escape
extern env_init, env_get, env_setting, parse_ipv4

section .rodata
env_port:  db "CORE_PORT=8080", 0
env_empty: db "EMPTY=", 0
env_long:  db "CORE_PORT_EXTRA=1", 0
env_file:  db "SECRET_FILE=/proc/sys/kernel/ostype", 0     ; contains "Linux\n"
env_gone:  db "MISSING_FILE=/nonexistent/zipline", 0
env_plain: db "MISSING=should-not-be-used", 0
align 8
fake_envp: dq env_long, env_port, env_empty, env_file, env_gone, env_plain, 0

section .bss align=8
sb:    resb SB_size
arena: resb ARENA_size
buf:   resb 512

section .text

%macro NEW_SB 1
    lea rdi, [sb]
    lea rsi, [buf]
    mov edx, %1
    call sb_init
%endmacro

FUNC test_mem_eq
    TEXT rdi, rsi, "Content-Length"
    TEXT rdx, rcx, "content-length"
    call mem_eq_nocase
    CHECK_EQ eax, 1
    TEXT rdi, rsi, "content-length"
    TEXT rdx, rcx, "content-lengtH2"
    call mem_eq_nocase
    CHECK_EQ eax, 0
    TEXT rdi, rsi, "[@"             ; neighbours of the letters do not fold
    TEXT rdx, rcx, "{`"
    call mem_eq_nocase
    CHECK_EQ eax, 0
    ret

FUNC test_find_byte
    TEXT rdi, rsi, "a?b?c"
    mov edx, '?'
    call find_byte
    CHECK_EQ rax, 1
    TEXT rdi, rsi, "abc"
    mov edx, '?'
    call find_byte
    CHECK_EQ rax, -1
    ret

%macro PARSE 2
    TEXT rdi, rsi, %1
    call parse_u64
    mov rcx, %2
    CHECK_EQ rax, rcx
%endmacro

FUNC test_parse_u64
    PARSE "0", 0
    PARSE "65535", 65535
    PARSE "9223372036854775807", 9223372036854775807
    PARSE "9223372036854775808", -EINVAL
    PARSE "18446744073709551617", -EINVAL
    PARSE "-1", -EINVAL
    PARSE "12a", -EINVAL
    PARSE " 1", -EINVAL
    TEXT rdi, rsi, "1"
    xor esi, esi
    call parse_u64
    CHECK_EQ rax, -EINVAL
    ret

FUNC test_fmt_u64
    lea rdi, [buf]
    xor esi, esi
    call fmt_u64
    lea rcx, [buf]
    sub rax, rcx
    mov rdx, rax
    CHECK_BYTES rcx, rdx, "0"
    lea rdi, [buf]
    mov rsi, -1
    call fmt_u64
    lea rcx, [buf]
    sub rax, rcx
    mov rdx, rax
    CHECK_BYTES rcx, rdx, "18446744073709551615"
    ret

FUNC test_sbuf
    NEW_SB 8
    TEXT rsi, rdx, "abc"
    call sb_put
    mov esi, 7
    mov edx, 3
    call sb_put_pad
    CHECK_BYTES [sb + SB.ptr], [sb + SB.len], "abc007"
    lea rdi, [sb]
    TEXT rsi, rdx, "xyz"            ; does not fit: dropped whole
    call sb_put
    CHECK_EQ qword [sb + SB.len], 6
    CHECK_EQ qword [sb + SB.overflow], 1
    mov esi, 'd'
    call sb_putc
    call sb_putc
    call sb_putc                    ; one too many
    CHECK_EQ qword [sb + SB.len], 8
    CHECK_BYTES [sb + SB.ptr], [sb + SB.len], "abc007dd"
    ret

FUNC test_arena
    lea rdi, [arena]
    mov esi, 5000                   ; rounds up to two pages
    call arena_init
    CHECK_EQ rax, 0
    lea rdi, [arena]
    mov esi, 1
    call arena_alloc
    mov rcx, [arena + ARENA.base]
    CHECK_EQ rax, rcx
    mov esi, 1
    call arena_alloc
    mov rcx, [arena + ARENA.base]
    add rcx, 16
    CHECK_EQ rax, rcx
    mov esi, 8192
    call arena_alloc
    CHECK_EQ rax, -ENOMEM
    mov rsi, -1                     ; must not wrap round
    call arena_alloc
    CHECK_EQ rax, -ENOMEM
    mov esi, 8192 - 32
    call arena_alloc
    mov rcx, [arena + ARENA.base]
    add rcx, 32
    CHECK_EQ rax, rcx
    mov esi, 1
    call arena_alloc
    CHECK_EQ rax, -ENOMEM
    call arena_reset
    mov esi, 8192
    call arena_alloc
    mov rcx, [arena + ARENA.base]
    CHECK_EQ rax, rcx
    ret

; Writing just past an arena must fault: try it in a child process.
FUNC test_arena_guard
    push rbx
    sub rsp, 16
    SYSCALL SYS_fork
    test rax, rax
    jnz .parent
    mov rax, [arena + ARENA.end]
    mov byte [rax], 1
    xor edi, edi
    SYSCALL SYS_exit_group
.parent:
    mov rdi, rax
    mov rsi, rsp
    xor edx, edx
    xor r10d, r10d
    SYSCALL SYS_wait4
    mov eax, [rsp]
    and eax, 0x7f
    CHECK_EQ eax, SIGSEGV
    add rsp, 16
    pop rbx
    ret

%macro DATES 3
    NEW_SB 64
    mov rsi, %1
    call time_fmt_iso
    CHECK_BYTES [sb + SB.ptr], [sb + SB.len], %2
    NEW_SB 64
    mov rsi, %1
    call time_fmt_http
    CHECK_BYTES [sb + SB.ptr], [sb + SB.len], %3
%endmacro

; expected values from GNU date
FUNC test_time
    DATES 0, "1970-01-01T00:00:00", "Thu, 01 Jan 1970 00:00:00 GMT"
    DATES 951827696, "2000-02-29T12:34:56", "Tue, 29 Feb 2000 12:34:56 GMT"
    DATES 1798115696, "2026-12-24T12:34:56", "Thu, 24 Dec 2026 12:34:56 GMT"
    DATES 4107542399, "2100-02-28T23:59:59", "Sun, 28 Feb 2100 23:59:59 GMT"
    DATES 4107542400, "2100-03-01T00:00:00", "Mon, 01 Mar 2100 00:00:00 GMT"
    ret

FUNC test_json_escape
    NEW_SB 128
    TEXT rsi, rdx, `a"b\\c\n\r\t\x01\x1f/\xc3\xa9`
    call json_escape
    CHECK_BYTES [sb + SB.ptr], [sb + SB.len], `a\\"b\\\\c\\n\\r\\t\\u0001\\u001f/\xc3\xa9`
    ret

%macro ENV 3
    TEXT rdi, rsi, %2
    call %1
    mov r8, rax
    mov r9, rdx
    CHECK_BYTES r8, r9, %3
%endmacro

%macro UNSET 2
    TEXT rdi, rsi, %2
    call %1
    CHECK_EQ rax, 0
%endmacro

FUNC test_env
    lea rdi, [fake_envp]
    call env_init
    ENV env_get, "CORE_PORT", "8080"
    ENV env_setting, "CORE_PORT", "8080"
    ENV env_setting, "SECRET", "Linux"
    TEXT rdi, rsi, "EMPTY"
    call env_get
    CHECK_EQ rdx, 0
    UNSET env_get, "CORE_POR"
    UNSET env_get, "CORE_PORTS"
    UNSET env_get, "NOPE"
    UNSET env_setting, "MISSING"       ; unreadable file: unset, not the plain value
    ret

%macro IPV4 2
    TEXT rdi, rsi, %1
    call parse_ipv4
    mov rcx, %2
    CHECK_EQ rax, rcx
%endmacro

FUNC test_parse_ipv4
    IPV4 "0.0.0.0", 0
    IPV4 "127.0.0.1", 0x0100007f
    IPV4 "255.255.255.255", 0xffffffff
    IPV4 "10.1.2.3", 0x0302010a
    IPV4 "256.0.0.1", -EINVAL
    IPV4 "1.2.3", -EINVAL
    IPV4 "1.2.3.4.5", -EINVAL
    IPV4 "1..3.4", -EINVAL
    IPV4 "1.2.3.", -EINVAL
    IPV4 "0001.2.3.4", -EINVAL
    IPV4 "::1", -EINVAL
    ret
