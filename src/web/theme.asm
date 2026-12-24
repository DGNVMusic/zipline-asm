; Themes (src/lib/theme): upstream's built-in ones and any ./themes/*.theme.json,
; turned into CSS variables. The variable names are Mantine's, so a theme's
; mainBackgroundColor works as written.

%include "macros.inc"
%include "structs.inc"
%include "app.inc"

extern arena_init, arena_alloc, json_parse, json_get, mem_eq, mem_copy, read_file
extern sb_put, sb_putc, sb_put_u64, json_escape, json_write

%define THEMES_MAX 48
%define ARENA_SIZE (2 << 20)
%define FILE_MAX   65536

%macro BUILTIN 1
section .rodata
%%f: incbin %strcat("assets/themes/", %1, ".theme.json")
%%e:
section .data
    dq %%f, %%e - %%f
%endmacro

section .data
align 8
builtins:
    BUILTIN "dark_gray"
    BUILTIN "light_gray"
    BUILTIN "black_dark"
    BUILTIN "light_blue"
    BUILTIN "dark_blue"
    BUILTIN "catppuccin_frappe"
    BUILTIN "catppuccin_latte"
    BUILTIN "catppuccin_macchiato"
    BUILTIN "catppuccin_mocha"
    BUILTIN "midnight_orange"
    BUILTIN "midnight_blue"
    BUILTIN "midnight_purple"
builtins_end:
%define BUILTINS ((builtins_end - builtins) / 16)

; PROVIDER name, the colour of all its shades
%macro PROVIDER 2
section .rodata
%%n: db %1
%%len equ $ - %%n
%%c: db %2
section .data
    dq %%n, %%len, %%c
%endmacro
section .data
align 8
providers:
    PROVIDER "google", "#4285F4"
    PROVIDER "github", "#24292E"
    PROVIDER "oidc", "#72abcf"
    PROVIDER "discord", "#5865F2"
providers_end:

; PALETTE name, ten colours (Mantine's defaults, for themes that leave them out)
%macro PALETTE 11
section .rodata
%%n: db %1
%%n_len equ $ - %%n
%%c: db %2, " ", %3, " ", %4, " ", %5, " ", %6, " ", %7, " ", %8, " ", %9, " ", %10, " ", %11, " "
%%e:
section .data
    dq %%n, %%n_len, %%c, %%e - %%c
%endmacro

section .data
align 8
palettes:
    PALETTE "dark", "#C9C9C9", "#b8b8b8", "#828282", "#696969", "#424242", "#3b3b3b", "#2e2e2e", "#242424", "#1f1f1f", "#141414"
    PALETTE "gray", "#f8f9fa", "#f1f3f5", "#e9ecef", "#dee2e6", "#ced4da", "#adb5bd", "#868e96", "#495057", "#343a40", "#212529"
    PALETTE "blue", "#e7f5ff", "#d0ebff", "#a5d8ff", "#74c0fc", "#4dabf7", "#339af0", "#228be6", "#1c7ed6", "#1971c2", "#1864ab"
    PALETTE "orange", "#fff4e6", "#ffe8cc", "#ffd8a8", "#ffc078", "#ffa94d", "#ff922b", "#fd7e14", "#f76707", "#e8590c", "#d9480f"
    PALETTE "pink", "#fff0f6", "#ffdeeb", "#fcc2d7", "#faa2c1", "#f783ac", "#f06595", "#e64980", "#d6336c", "#c2255c", "#a61e4d"
palettes_end:

section .rodata
LSTR k_id, "id"
LSTR k_name, "name"
LSTR k_scheme, "colorScheme"
LSTR k_colors, "colors"
LSTR k_primary, "primaryColor"
LSTR k_background, "mainBackgroundColor"
LSTR v_light, "light"
LSTR v_system, "system"
LSTR v_blue, "blue"
LSTR v_fallback, "builtin:dark_blue"
LSTR dir_name, "themes"
LSTR suffix, ".theme.json"
css_dark: db "color-scheme:dark;--surface:var(--mantine-color-dark-7);--surface2:var(--mantine-color-dark-6);"
          db "--text:var(--mantine-color-dark-0);--muted:var(--mantine-color-dark-2);"
          db "--border:var(--mantine-color-dark-4);--shade:8;"
css_dark_len equ $ - css_dark
css_light: db "color-scheme:light;--surface:var(--mantine-color-white);--surface2:var(--mantine-color-gray-1);"
           db "--text:var(--mantine-color-black);--muted:var(--mantine-color-gray-7);"
           db "--border:var(--mantine-color-gray-3);--shade:6;"
css_light_len equ $ - css_light
LSTR css_base, "--mantine-color-white:#fff;--mantine-color-black:#000;"

section .bss align=16
arena:   resb ARENA_size
themes:  resq THEMES_MAX
count:   resq 1
entries: resb 8192
path:    resb 512

section .text

; add(ptr, len): parse a theme and keep it when it has an id and a name
add_theme:
    push rbx
    sub rsp, 16
    cmp qword [count], THEMES_MAX
    jae .out
    mov rdx, rsi
    mov rsi, rdi
    lea rdi, [arena]
    call json_parse
    test rax, rax
    js .out
    mov rbx, rax
    mov rdi, rax
    lea rsi, [k_id]
    mov edx, k_id_len
    call json_get
    test rax, rax
    jz .out
    cmp qword [rax + JSON.type], J_STRING
    jne .out
    mov rdi, rbx
    lea rsi, [k_name]
    mov edx, k_name_len
    call json_get
    test rax, rax
    jz .out
    cmp qword [rax + JSON.type], J_STRING
    jne .out
    mov rax, [count]
    lea rcx, [themes]
    mov [rcx + rax * 8], rbx
    inc qword [count]
.out:
    add rsp, 16
    pop rbx
    ret

; read_custom(): every readable ./themes/*.theme.json
read_custom:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov edi, AT_FDCWD
    lea rsi, [dir_path]
    mov edx, O_RDONLY | O_DIRECTORY | O_CLOEXEC
    xor r10d, r10d
    SYSCALL SYS_openat
    test rax, rax
    js .out
    mov r15, rax
.batch:
    mov rdi, r15
    lea rsi, [entries]
    mov edx, 8192
    SYSCALL SYS_getdents64
    test rax, rax
    jle .close
    mov r14, rax                    ; bytes
    xor r13d, r13d                  ; offset
.entry:
    cmp r13, r14
    jae .batch
    lea rbx, [entries]
    add rbx, r13
    movzx eax, word [rbx + 16]      ; d_reclen
    add r13, rax
    lea r12, [rbx + 19]             ; d_name
    xor ecx, ecx
.length:
    cmp byte [r12 + rcx], 0
    je .have_length
    inc rcx
    jmp .length
.have_length:
    cmp rcx, suffix_len
    jbe .entry
    cmp rcx, 255
    ja .entry
    mov rbx, rcx
    lea rdi, [r12 + rcx - suffix_len]
    mov esi, suffix_len
    lea rdx, [suffix]
    mov ecx, suffix_len
    call mem_eq
    test eax, eax
    jz .entry
    lea rdi, [path]
    lea rsi, [dir_path]
    mov edx, dir_name_len
    call mem_copy
    mov byte [rax], '/'
    lea rdi, [rax + 1]
    mov rsi, r12
    lea rdx, [rbx + 1]              ; with the NUL
    call mem_copy
    ; the file's text has to live as long as its tree
    lea rdi, [arena]
    mov esi, FILE_MAX
    call arena_alloc
    test rax, rax
    js .entry
    mov r12, rax
    lea rdi, [path]
    mov rsi, rax
    mov edx, FILE_MAX
    call read_file
    test rax, rax
    js .entry
    mov rdi, r12
    mov rsi, rax
    call add_theme
    jmp .entry
.close:
    mov rdi, r15
    SYSCALL SYS_close
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

section .rodata
dir_path: db "themes", 0
section .text

; theme_init() -> 0 | -errno
FUNC theme_init
    push rbx
    lea rdi, [arena]
    mov esi, ARENA_SIZE
    call arena_init
    test rax, rax
    js .out
    lea rbx, [builtins]
.builtin:
    lea rax, [builtins_end]
    cmp rbx, rax
    jae .custom
    mov rdi, [rbx]
    mov rsi, [rbx + 8]
    call add_theme
    add rbx, 16
    jmp .builtin
.custom:
    call read_custom
    xor eax, eax
.out:
    pop rbx
    ret

; text_of(node, key, len) -> rax = the member's string | 0, rdx
text_of:
    sub rsp, 8
    call json_get
    add rsp, 8
    xor edx, edx
    test rax, rax
    jz .out
    cmp qword [rax + JSON.type], J_STRING
    jne .none
    mov rdx, [rax + JSON.len]
    mov rax, [rax + JSON.ptr]
    ret
.none:
    xor eax, eax
.out:
    ret

; theme_find(id, len) -> rax = the theme | 0
FUNC theme_find
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    mov rbx, [count]
.next:
    test rbx, rbx
    jz .none
    dec rbx                         ; a custom theme overrides a built-in one
    lea rax, [themes]
    mov rdi, [rax + rbx * 8]
    lea rsi, [k_id]
    mov edx, k_id_len
    call text_of
    mov rdi, rax
    mov rsi, rdx
    mov rdx, r12
    mov rcx, r13
    call mem_eq
    test eax, eax
    jz .next
    lea rax, [themes]
    mov rax, [rax + rbx * 8]
    jmp .out
.none:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; themes_json(sb): every theme as /api/server/themes lists them: the custom ones
; first, each with its id, the sign-in colours and a main background
FUNC themes_json
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r14, rdi
    mov esi, '['
    call sb_putc
    mov r15d, BUILTINS              ; custom themes were added after those
    xor r13d, r13d                  ; how many are written
.next:
    cmp r13, [count]
    jae .done
    cmp r15, [count]
    jb .index
    xor r15d, r15d
.index:
    lea rax, [themes]
    mov r12, [rax + r15 * 8]
    mov rdi, r14
    test r13, r13
    jz .open
    mov esi, ','
    call sb_putc
    mov rdi, r14
.open:
    mov esi, '{'
    call sb_putc
    ; every member but the two that are completed below
    mov rbx, [r12 + JSON.child]
.member:
    test rbx, rbx
    jz .colors
    mov rdi, [rbx + JSON.key]
    mov rsi, [rbx + JSON.key_len]
    lea rdx, [k_colors]
    mov ecx, k_colors_len
    call mem_eq
    test eax, eax
    jnz .skip
    mov rdi, [rbx + JSON.key]
    mov rsi, [rbx + JSON.key_len]
    lea rdx, [k_background]
    mov ecx, k_background_len
    call mem_eq
    test eax, eax
    jz .write
    cmp qword [rbx + JSON.len], 0
    je .skip
.write:
    mov rdi, r14
    mov rsi, [rbx + JSON.key]
    mov rdx, [rbx + JSON.key_len]
    call json_key
    mov rdi, r14
    mov rsi, rbx
    call json_write
    mov rdi, r14
    mov esi, ','
    call sb_putc
.skip:
    mov rbx, [rbx + JSON.next]
    jmp .member
.colors:
    mov rdi, r14
    SBL `"colors":{`
    mov rdi, r12
    lea rsi, [k_colors]
    mov edx, k_colors_len
    call json_get
    xor r12d, r12d                  ; the theme's own colours, if any
    test rax, rax
    jz .provider
    cmp qword [rax + JSON.type], J_OBJECT
    jne .provider
    mov r12, rax
    mov rbx, [rax + JSON.child]
.own:
    test rbx, rbx
    jz .provider
    mov rdi, r14
    mov rsi, [rbx + JSON.key]
    mov rdx, [rbx + JSON.key_len]
    call json_key
    mov rdi, r14
    mov rsi, rbx
    call json_write
    mov rdi, r14
    mov esi, ','
    call sb_putc
    mov rbx, [rbx + JSON.next]
    jmp .own
.provider:
    lea rbx, [providers]
.each:
    lea rax, [providers_end]
    cmp rbx, rax
    jae .closed
    test r12, r12
    jz .lacks
    mov rdi, r12
    mov rsi, [rbx]
    mov rdx, [rbx + 8]
    call json_get
    test rax, rax
    jnz .has
.lacks:
    mov rdi, r14
    mov rsi, [rbx]
    mov rdx, [rbx + 8]
    call json_key
    mov rdi, r14
    mov esi, '['
    call sb_putc
    push r12
    mov r12d, 10
.shade:
    mov rdi, r14
    mov esi, '"'
    call sb_putc
    mov rdi, r14
    mov rsi, [rbx + 16]
    mov edx, 7
    call sb_put
    mov rdi, r14
    mov esi, '"'
    call sb_putc
    dec r12
    jz .shaded
    mov rdi, r14
    mov esi, ','
    call sb_putc
    jmp .shade
.shaded:
    pop r12
    mov rdi, r14
    SBL "],"
.has:
    add rbx, 24
    jmp .each
.closed:
    mov rax, [r14 + SB.ptr]
    add rax, [r14 + SB.len]
    cmp byte [rax - 1], ','
    jne .ended
    dec qword [r14 + SB.len]
.ended:
    mov rdi, r14
    mov esi, '}'
    call sb_putc
    ; a theme without a main background is given one
    lea rax, [themes]
    mov r12, [rax + r15 * 8]
    mov rdi, r12
    lea rsi, [k_background]
    mov edx, k_background_len
    call text_of
    test rax, rax
    jz .default
    test rdx, rdx
    jnz .complete
.default:
    mov rdi, r12
    lea rsi, [k_scheme]
    mov edx, k_scheme_len
    call text_of
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [v_light]
    mov ecx, v_light_len
    call mem_eq
    mov ebx, eax
    mov rdi, r14
    test ebx, ebx
    jz .dark
    SBL `,"mainBackgroundColor":"color-mix(in srgb, var(--mantine-color-white), black 3%)"`
    jmp .complete
.dark:
    SBL `,"mainBackgroundColor":"color-mix(in srgb, var(--mantine-color-gray-9), black 45%)"`
.complete:
    mov rdi, r14
    mov esi, '}'
    call sb_putc
    inc r13
    inc r15
    jmp .next
.done:
    mov rdi, r14
    mov esi, ']'
    call sb_putc
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; json_key(sb, name, len): "name":
json_key:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov esi, '"'
    call sb_putc
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    call json_escape
    mov rdi, rbx
    SBL `":`
    pop r13
    pop r12
    pop rbx
    ret

; theme_options(sb, selected, len): [{"id":..,"name":..,"selected":bool},..]
; "system" comes first.
FUNC theme_options
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r14, rdi
    mov r12, rsi
    mov r13, rdx
    SBL `[{"id":"system","name":"System","selected":`
    mov rdi, r12
    mov rsi, r13
    lea rdx, [v_system]
    mov ecx, v_system_len
    call mem_eq
    call .flag
    xor r15d, r15d
.next:
    cmp r15, [count]
    jae .done
    lea rax, [themes]
    mov rbx, [rax + r15 * 8]
    mov rdi, r14
    SBL `,{"id":"`
    mov rdi, rbx
    lea rsi, [k_id]
    mov edx, k_id_len
    call text_of
    mov rsi, rax
    mov rdi, r14
    call json_escape
    SBL `","name":"`
    mov rdi, rbx
    lea rsi, [k_name]
    mov edx, k_name_len
    call text_of
    mov rsi, rax
    mov rdi, r14
    call json_escape
    SBL `","selected":`
    mov rdi, rbx
    lea rsi, [k_id]
    mov edx, k_id_len
    call text_of
    mov rdi, rax
    mov rsi, rdx
    mov rdx, r12
    mov rcx, r13
    call mem_eq
    call .flag
    inc r15
    jmp .next
.done:
    mov rdi, r14
    SBL "]"
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.flag:                              ; eax -> "true}" or "false}"
    mov rdi, r14
    test eax, eax
    jz .no
    SBL "true}"
    ret
.no:
    SBL "false}"
    ret

; safe(ptr, len) -> 1 when the text can stand as a CSS value
safe:
    xor eax, eax
    test rdi, rdi
    jz .out
    test rsi, rsi
    jz .out
    cmp rsi, 200
    ja .out
    xor ecx, ecx
.next:
    cmp rcx, rsi
    jae .yes
    movzx edx, byte [rdi + rcx]
    inc rcx
    mov r8d, edx
    or r8d, 32
    sub r8d, 'a'
    cmp r8d, 25
    jbe .next
    mov r8d, edx
    sub r8d, '0'
    cmp r8d, 9
    jbe .next
%macro ALSO 1
    cmp edx, %1
    je .next
%endmacro
    ALSO '#'
    ALSO '('
    ALSO ')'
    ALSO ','
    ALSO '.'
    ALSO '%'
    ALSO ' '
    ALSO '-'
    ALSO '_'
    jmp .out
.yes:
    mov eax, 1
.out:
    ret

; variable(sb, palette, len, index, value, len): one --mantine-color declaration
declare:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov r15, r8
    push r9
    push r9
    SBL "--mantine-color-"
    SBM r12, r13
    SBL "-"
    mov rsi, r14
    call sb_put_u64
    SBL ":"
    pop rdx
    pop rdx
    mov rsi, r15
    call sb_put
    SBL ";"
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; variables(sb, theme): the declarations for one theme
variables:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24                     ; [0] the colour node, [8] dark or not
    mov rbx, rdi
    mov r12, rsi
    lea rsi, [css_base]
    mov edx, css_base_len
    call sb_put

    mov rdi, r12
    lea rsi, [k_scheme]
    mov edx, k_scheme_len
    call text_of
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [v_light]
    mov ecx, v_light_len
    call mem_eq
    xor eax, 1
    mov [rsp + 8], rax
    mov rdi, rbx
    cmp qword [rsp + 8], 0
    je .light
    lea rsi, [css_dark]
    mov edx, css_dark_len
    jmp .scheme
.light:
    lea rsi, [css_light]
    mov edx, css_light_len
.scheme:
    call sb_put

    ; the default palettes, then the theme's own, which win by coming later
    lea r13, [palettes]
.palette:
    lea rax, [palettes_end]
    cmp r13, rax
    jae .own
    mov r14, [r13 + 16]             ; "colour colour ..."
    mov r15, r14
    add r15, [r13 + 24]
    xor ebp, ebp                    ; index
.shade:
    cmp r14, r15
    jae .next_palette
    mov r8, r14
.word:
    cmp byte [r14], ' '
    je .word_end
    inc r14
    jmp .word
.word_end:
    mov rdi, rbx
    mov rsi, [r13]
    mov rdx, [r13 + 8]
    mov rcx, rbp
    mov r9, r14
    sub r9, r8
    call declare
    inc r14
    inc rbp
    jmp .shade
.next_palette:
    add r13, 32
    jmp .palette

.own:
    mov rdi, r12
    lea rsi, [k_colors]
    mov edx, k_colors_len
    call json_get
    test rax, rax
    jz .accent
    cmp qword [rax + JSON.type], J_OBJECT
    jne .accent
    mov r13, [rax + JSON.child]
.colour:
    test r13, r13
    jz .accent
    mov rdi, [r13 + JSON.key]
    mov rsi, [r13 + JSON.key_len]
    call safe
    test eax, eax
    jz .next_colour
    cmp qword [r13 + JSON.type], J_ARRAY
    jne .next_colour
    mov r14, [r13 + JSON.child]
    xor ebp, ebp
.value:
    test r14, r14
    jz .next_colour
    cmp ebp, 10
    jae .next_colour
    cmp qword [r14 + JSON.type], J_STRING
    jne .next_value
    mov rdi, [r14 + JSON.ptr]
    mov rsi, [r14 + JSON.len]
    call safe
    test eax, eax
    jz .next_value
    mov rdi, rbx
    mov rsi, [r13 + JSON.key]
    mov rdx, [r13 + JSON.key_len]
    mov rcx, rbp
    mov r8, [r14 + JSON.ptr]
    mov r9, [r14 + JSON.len]
    call declare
.next_value:
    inc rbp
    mov r14, [r14 + JSON.next]
    jmp .value
.next_colour:
    mov r13, [r13 + JSON.next]
    jmp .colour

.accent:
    mov rdi, r12
    lea rsi, [k_primary]
    mov edx, k_primary_len
    call text_of
    mov r13, rax
    mov r14, rdx
    mov rdi, rax
    mov rsi, rdx
    call safe
    test eax, eax
    jnz .have_primary
    lea r13, [v_blue]
    mov r14d, v_blue_len
.have_primary:
    mov rdi, rbx
    SBL "--accent:var(--mantine-color-"
    SBM r13, r14
    cmp qword [rsp + 8], 0
    je .shade_light
    SBL "-8);"
    jmp .background
.shade_light:
    SBL "-6);"
.background:
    mov rdi, r12
    lea rsi, [k_background]
    mov edx, k_background_len
    call text_of
    mov r13, rax
    mov r14, rdx
    mov rdi, rax
    mov rsi, rdx
    call safe
    mov rdi, rbx
    test eax, eax
    jz .default_background
    SBL "--bg:"
    SBM r13, r14
    SBL ";"
    jmp .out
.default_background:
    SBL "--bg:var(--surface);"
.out:
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; root(sb, id, len): ":root{...}" for that theme, or the fallback
root:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov rdi, rsi
    mov rsi, rdx
    call theme_find
    test rax, rax
    jnz .found
    lea rdi, [v_fallback]
    mov esi, v_fallback_len
    call theme_find
    test rax, rax
    jz .out
.found:
    mov r12, rax
    mov rdi, rbx
    SBL ":root{"
    mov rsi, r12
    call variables
    mov rdi, rbx
    SBL "}"
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; theme_css(sb, chosen, len, dark, len, light, len)
; The seventh argument (light's length) is on the stack. "system" follows the
; browser's preference between `light` and `dark`.
FUNC theme_css
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rcx                    ; dark
    mov r13, r8
    mov r14, r9                     ; light
    mov r15, [rsp + 48]
    push rsi
    push rdx
    mov rdi, rsi
    mov rsi, rdx
    lea rdx, [v_system]
    mov ecx, v_system_len
    call mem_eq
    pop rdx
    pop rsi
    test eax, eax
    jnz .system
    mov rdi, rbx
    call root
    jmp .out
.system:
    mov rdi, rbx
    mov rsi, r14
    mov rdx, r15
    call root
    mov rdi, rbx
    SBL "@media (prefers-color-scheme:dark){"
    mov rsi, r12
    mov rdx, r13
    call root
    mov rdi, rbx
    SBL "}"
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
