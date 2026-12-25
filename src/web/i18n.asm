; Translations: upstream's own locale files (src/lib/i18n), parsed once before
; the workers fork. A key is "namespace:dotted.path"; a text missing from a
; language comes from English, and one missing there too shows as its key.

%include "macros.inc"
%include "structs.inc"
%include "app.inc"

extern arena_init, json_parse, json_get, mem_eq, mem_copy

%define LANGS      13
%define SPACES     11
%define ARENA_SIZE (16 << 20)
%define KEY_MAX    128

; the order of the namespaces
%macro SPACE_NAMES 0
    NAME "auth"
    NAME "common"
    NAME "dashboard"
    NAME "file"
    NAME "files"
    NAME "layout"
    NAME "settings"
    NAME "upload"
    NAME "urls"
    NAME "fileRequests"
    NAME "view"
%endmacro

; LANG code, name: its files are embedded here
%macro LANG 2
section .rodata
%%code: db %1
%%code_len equ $ - %%code
%%name: db %2
%%name_len equ $ - %%name
%%f0: incbin %strcat("assets/locales/", %1, "/auth.json")
%%e0:
%%f1: incbin %strcat("assets/locales/", %1, "/common.json")
%%e1:
%%f2: incbin %strcat("assets/locales/", %1, "/dashboard.json")
%%e2:
%%f3: incbin %strcat("assets/locales/", %1, "/file.json")
%%e3:
%%f4: incbin %strcat("assets/locales/", %1, "/files.json")
%%e4:
%%f5: incbin %strcat("assets/locales/", %1, "/layout.json")
%%e5:
%%f6: incbin %strcat("assets/locales/", %1, "/settings.json")
%%e6:
%%f7: incbin %strcat("assets/locales/", %1, "/upload.json")
%%e7:
%%f8: incbin %strcat("assets/locales/", %1, "/urls.json")
%%e8:
%%f9: incbin %strcat("assets/locales/", %1, "/fileRequests.json")    ; "{}": not translated upstream
%%e9:
%%f10: incbin %strcat("assets/locales/", %1, "/view.json")
%%e10:
section .data
    dq %%code, %%code_len, %%name, %%name_len
    dq %%f0, %%e0 - %%f0, %%f1, %%e1 - %%f1, %%f2, %%e2 - %%f2
    dq %%f3, %%e3 - %%f3, %%f4, %%e4 - %%f4, %%f5, %%e5 - %%f5
    dq %%f6, %%e6 - %%f6, %%f7, %%e7 - %%f7, %%f8, %%e8 - %%f8, %%f9, %%e9 - %%f9, %%f10, %%e10 - %%f10
%endmacro
%define LANG_size (32 + SPACES * 16)

section .data
align 8
global i18n_table
i18n_table:
    LANG "en", "English"
    LANG "zh", "简体中文"
    LANG "zh-Hant", "繁體中文"
    LANG "ja", "日本語"
    LANG "fr", "Français"
    LANG "de", "Deutsch"
    LANG "es", "Español"
    LANG "pt", "Português"
    LANG "ru", "Русский"
    LANG "tr", "Türkçe"
    LANG "nl", "Nederlands"
    LANG "it", "Italiano"
    LANG "ro", "Română"

; indices used by the plural rules
%define L_EN 0
%define L_ZH 1
%define L_HANT 2
%define L_JA 3
%define L_FR 4
%define L_PT 7
%define L_RU 8
%define L_RO 12

section .rodata
%macro NAME 1
    db %%e - $ - 1, %1
%%e:
%endmacro
space_names:
    SPACE_NAMES
    db 0
LSTR s_zero, "_zero"
LSTR s_one, "_one"
LSTR s_few, "_few"
LSTR s_many, "_many"
LSTR s_other, "_other"
LSTR v_zh, "zh"
LSTR v_tw, "tw"
LSTR v_hk, "hk"
LSTR v_mo, "mo"
LSTR v_hant, "hant"

section .bss align=16
arena:  resb ARENA_size
roots:  resq LANGS * SPACES
key:    resb KEY_MAX + 16

section .text

; i18n_init() -> 0 | -errno
FUNC i18n_init
    push rbx
    push r12
    push r13
    lea rdi, [arena]
    mov esi, ARENA_SIZE
    call arena_init
    test rax, rax
    js .out
    xor r12d, r12d                  ; language
.language:
    cmp r12, LANGS
    jae .done
    imul rbx, r12, LANG_size
    lea rax, [i18n_table + 32]
    add rbx, rax
    xor r13d, r13d                  ; namespace
.space:
    cmp r13, SPACES
    jae .next
    lea rdi, [arena]
    mov rsi, [rbx]
    mov rdx, [rbx + 8]
    call json_parse
    test rax, rax
    js .out
    imul rcx, r12, SPACES
    add rcx, r13
    lea rdx, [roots]
    mov [rdx + rcx * 8], rax
    add rbx, 16
    inc r13
    jmp .space
.next:
    inc r12
    jmp .language
.done:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; i18n_lang(code, len) -> rax = its index | -1
FUNC i18n_lang
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    xor ebx, ebx
.next:
    cmp rbx, LANGS
    jae .none
    imul rax, rbx, LANG_size
    lea rcx, [i18n_table]
    mov rdx, [rcx + rax]
    mov rcx, [rcx + rax + 8]
    mov rdi, r12
    mov rsi, r13
    call mem_eq
    test eax, eax
    jnz .found
    inc rbx
    jmp .next
.found:
    mov rax, rbx
    jmp .out
.none:
    mov rax, -1
.out:
    pop r13
    pop r12
    pop rbx
    ret

; i18n_match(accept_language, len) -> rax = the first tag's language we have
;   | 0 (English)
FUNC i18n_match
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 32                     ; the tag in lower case
    mov rbx, rdi
    lea r12, [rdi + rsi]
.tag:
    cmp rbx, r12
    jae .english
    ; skip separators, then read up to ';' or ','
    mov al, [rbx]
    cmp al, ' '
    je .skip
    cmp al, ','
    je .skip
    xor r13d, r13d                  ; length of the tag
.read:
    cmp rbx, r12
    jae .match
    mov al, [rbx]
    cmp al, ','
    je .match
    cmp al, ';'
    je .quality
    cmp al, 'A'
    jb .keep
    cmp al, 'Z'
    ja .keep
    or al, 32
.keep:
    cmp r13, 31
    jae .advance
    mov [rsp + r13], al
    inc r13
.advance:
    inc rbx
    jmp .read
.quality:
    cmp rbx, r12
    jae .match
    cmp byte [rbx], ','
    je .match
    inc rbx
    jmp .quality
.skip:
    inc rbx
    jmp .tag
.match:
    xor r14d, r14d                  ; length of the primary part
.primary:
    cmp r14, r13
    jae .have_primary
    cmp byte [rsp + r14], '-'
    je .have_primary
    cmp byte [rsp + r14], '_'
    je .have_primary
    inc r14
    jmp .primary
.have_primary:
    mov rdi, rsp
    mov rsi, r14
    lea rdx, [v_zh]
    mov ecx, v_zh_len
    call mem_eq
    test eax, eax
    jz .plain
    ; Chinese: the script or region decides
%macro TRADITIONAL 1
    mov rax, r13
    sub rax, r14
    cmp rax, %1_len + 1
    jl %%no
    lea rdi, [rsp + r14 + 1]
    mov esi, %1_len
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
    jnz .traditional
%%no:
%endmacro
    TRADITIONAL v_hant
    TRADITIONAL v_tw
    TRADITIONAL v_hk
    TRADITIONAL v_mo
.simplified:
    mov eax, L_ZH
    jmp .out
.traditional:
    mov eax, L_HANT
    jmp .out
.plain:
    mov rdi, rsp
    mov rsi, r14
    call i18n_lang
    test rax, rax
    jns .out
    jmp .tag
.english:
    xor eax, eax
.out:
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; plural(lang, n) -> rax = suffix, rdx = its length   (CLDR, whole numbers)
plural:
    cmp rdi, L_ZH
    je .other
    cmp rdi, L_HANT
    je .other
    cmp rdi, L_JA
    je .other
    cmp rdi, L_RU
    je .russian
    cmp rdi, L_RO
    je .romanian
    cmp rdi, L_FR
    je .zero_is_one
    cmp rdi, L_PT
    je .zero_is_one
    cmp rsi, 1
    je .one
    jmp .other
.zero_is_one:
    cmp rsi, 1
    jbe .one
    jmp .other
.romanian:
    cmp rsi, 1
    je .one
    test rsi, rsi
    jz .few
    mov rax, rsi
    xor edx, edx
    mov ecx, 100
    div rcx
    cmp rdx, 1
    jb .other
    cmp rdx, 19
    jbe .few
    jmp .other
.russian:
    mov rax, rsi
    xor edx, edx
    mov ecx, 100
    div rcx
    mov r8, rdx                     ; n mod 100
    mov rax, rdx
    xor edx, edx
    mov ecx, 10
    div rcx                         ; rdx = n mod 10
    cmp r8, 11
    jb .low
    cmp r8, 14
    jbe .many
.low:
    cmp rdx, 1
    je .one
    cmp rdx, 2
    jb .many
    cmp rdx, 4
    jbe .few
.many:
    lea rax, [s_many]
    mov edx, s_many_len
    ret
.one:
    lea rax, [s_one]
    mov edx, s_one_len
    ret
.few:
    lea rax, [s_few]
    mov edx, s_few_len
    ret
.other:
    lea rax, [s_other]
    mov edx, s_other_len
    ret

; lookup(lang, space, path, len) -> rax = the string | 0, rdx = its length
lookup:
    push rbx
    push r12
    push r13
    imul rax, rdi, SPACES
    add rax, rsi
    lea rcx, [roots]
    mov rbx, [rcx + rax * 8]        ; the node
    mov r12, rdx                    ; segment start
    lea r13, [rdx + r8]             ; path end
.segment:
    mov rsi, r12
.scan:
    cmp rsi, r13
    jae .scanned
    cmp byte [rsi], '.'
    je .scanned
    inc rsi
    jmp .scan
.scanned:
    push rsi
    push rsi
    mov rdx, rsi
    sub rdx, r12
    mov rsi, r12
    mov rdi, rbx
    call json_get
    pop rsi
    pop rsi
    test rax, rax
    jz .none
    mov rbx, rax
    lea r12, [rsi + 1]
    cmp rsi, r13
    jb .segment
    cmp qword [rbx + JSON.type], J_STRING
    jne .none
    mov rax, [rbx + JSON.ptr]
    mov rdx, [rbx + JSON.len]
    jmp .out
.none:
    xor eax, eax
    xor edx, edx
.out:
    pop r13
    pop r12
    pop rbx
    ret

; i18n_get(lang, key, len, count) -> rax = text, rdx = its length.
; count is -1 when the text has no number to agree with.
FUNC i18n_get
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov rbx, rdi                    ; language
    mov r12, rsi                    ; key
    mov r13, rdx
    mov r14, rcx                    ; count

    ; the namespace before ':'
    xor ecx, ecx
.colon:
    cmp rcx, r13
    jae .unknown
    cmp byte [r12 + rcx], ':'
    je .split
    inc rcx
    jmp .colon
.split:
    mov rbp, rcx                    ; its length
    lea r8, [space_names]
    xor r15d, r15d                  ; index
.space:
    movzx ecx, byte [r8]
    test ecx, ecx
    jz .unknown
    lea rdx, [r8 + 1]
    push r8
    push rcx
    mov rdi, r12
    mov rsi, rbp
    call mem_eq
    pop rcx
    pop r8
    test eax, eax
    jnz .found
    lea r8, [r8 + rcx + 1]
    inc r15
    jmp .space
.found:
    ; the path, in `key`, where a plural suffix can follow it
    mov rdx, r13
    sub rdx, rbp
    dec rdx
    cmp rdx, KEY_MAX - 8
    ja .unknown
    mov r13, r12                    ; the whole key, to show when all fails
    push rdx
    push rbp
    lea rdi, [key]
    lea rsi, [r12 + rbp + 1]
    call mem_copy
    pop rbp
    pop r12                         ; path length
    lea rax, [r13 + rbp + 1]
    add rax, r12
    sub rax, r13
    mov rbp, rax                    ; whole key length
.in_language:
    mov rdi, rbx
    mov rsi, r15
    lea rdx, [key]
    mov r8, r12
    call lookup
    test rax, rax
    jnz .out
    cmp r14, -1
    je .fallback
    mov rdi, rbx
    mov rsi, r14
    call plural
    call .suffixed
    test rax, rax
    jnz .out
    lea rax, [s_other]
    mov edx, s_other_len
    call .suffixed
    test rax, rax
    jnz .out
.fallback:
    test rbx, rbx
    jz .missing
    xor ebx, ebx                    ; English
    jmp .in_language
.missing:
    mov rax, r13
    mov rdx, rbp
    jmp .out
.unknown:
    mov rax, r12
    mov rdx, r13
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; append the suffix in (rax, rdx) to the path and look it up
.suffixed:
    push rdx
    lea rdi, [key]
    add rdi, r12
    mov rsi, rax
    call mem_copy
    pop rcx
    mov rdi, rbx
    mov rsi, r15
    lea rdx, [key]
    lea r8, [r12 + rcx]
    sub rsp, 8
    call lookup
    add rsp, 8
    ret
