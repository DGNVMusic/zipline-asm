; The pieces of the dashboard that no page shows all of: plural forms, HTML
; escaping and sizes.

%include "macros.inc"
%include "structs.inc"
%include "test.inc"

extern i18n_init, i18n_lang, i18n_get, html_escape, bytes_text, sb_init

; PLURAL "language", count, "expected"
%macro PLURAL 3
    jmp %%after
%%code: db %1
%%after:
    lea rdi, [%%code]
    mov esi, %%after - %%code
    call i18n_lang
    mov rdi, rax
    mov rcx, %2
    lea rsi, [k_range]
    mov edx, k_range_len
    call i18n_get
    mov r12, rax
    mov r13, rdx
    CHECK_BYTES r12, r13, %3
%endmacro

; SIZE bytes, "expected"
%macro SIZE 2
    call fresh
    lea rdi, [sb]
    mov rsi, %1
    call bytes_text
    mov r12, [sb + SB.len]
    lea r13, [buffer]
    CHECK_BYTES r13, r12, %2
%endmacro

section .rodata
LSTR k_range, "dashboard:activity.range"
LSTR raw, `a<b>"c'&d é`

section .bss
sb:     resb SB_size
buffer: resb 256

section .text

fresh:
    lea rdi, [sb]
    lea rsi, [buffer]
    mov edx, 256
    jmp sb_init

FUNC test_plurals
    push r12
    push r13
    sub rsp, 8
    call i18n_init
    CHECK_EQ rax, 0
    PLURAL "en", 1, "{{count}} day"
    PLURAL "en", 0, "{{count}} days"
    PLURAL "en", 2, "{{count}} days"
    PLURAL "fr", 0, "{{count}} jour"
    PLURAL "fr", 1, "{{count}} jour"
    PLURAL "fr", 2, "{{count}} jours"
    PLURAL "ru", 1, "{{count}} день"
    PLURAL "ru", 2, "{{count}} дня"
    PLURAL "ru", 5, "{{count}} дней"
    PLURAL "ru", 11, "{{count}} дней"
    PLURAL "ru", 14, "{{count}} дней"
    PLURAL "ru", 21, "{{count}} день"
    PLURAL "ru", 104, "{{count}} дня"
    PLURAL "ru", 111, "{{count}} дней"
    PLURAL "ja", 1, "{{count}} 日間"
    add rsp, 8
    pop r13
    pop r12
    ret

FUNC test_html_escape
    push r12
    push r13
    sub rsp, 8
    call fresh
    lea rdi, [sb]
    lea rsi, [raw]
    mov edx, raw_len
    call html_escape
    mov r12, [sb + SB.len]
    lea r13, [buffer]
    CHECK_BYTES r13, r12, "a&lt;b&gt;&quot;c&#39;&amp;d é"
    add rsp, 8
    pop r13
    pop r12
    ret

FUNC test_bytes_text
    push r12
    push r13
    sub rsp, 8
    SIZE 0, "0 B"
    SIZE 1023, "1023 B"
    SIZE 1024, "1 KB"
    SIZE 1536, "1.5 KB"
    SIZE 5000, "4.88 KB"
    SIZE 1048576, "1 MB"
    add rsp, 8
    pop r13
    pop r12
    ret
