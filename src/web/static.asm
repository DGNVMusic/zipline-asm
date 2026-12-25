; The dashboard's stylesheet and script, the chosen theme, the PWA manifest and
; the icons (src/server/routes/manifest.json.ts and favicon.ts).

%include "macros.inc"
%include "structs.inc"
%include "http.inc"
%include "app.inc"

extern reply, reply_json, res_header, not_found, sb_new, sb_put, json_escape
extern mem_eq, get_cookie, theme_css, request
extern st_theme_default, st_theme_dark, st_theme_light
extern st_pwa_enabled, st_pwa_title, st_pwa_short_name, st_pwa_description
extern st_pwa_theme_color, st_pwa_background_color

%define THEME_CSS_MAX 32768

; ICON name, file, needs_pwa
%macro ICON 2
section .rodata
%%name: db %1
%%name_len equ $ - %%name
%%f: incbin %strcat("assets/public/", %1)
%%e:
section .data
    dq %%name, %%name_len, %%f, %%e - %%f, %2
%endmacro
%define ICON_size 40

section .data
align 8
icons:
    ICON "favicon.ico", 0
    ICON "favicon-16x16.png", 1
    ICON "favicon-32x32.png", 1
    ICON "favicon-64x64.png", 1
    ICON "favicon-128x128.png", 1
    ICON "favicon-512x512.png", 1
icons_end:

section .rodata
css:    incbin "src/web/static/app.css"
css_len equ $ - css
js:     incbin "src/web/static/app.js"
js_len equ $ - js
view_css: incbin "src/web/static/view.css"
view_css_len equ $ - view_css
view_js: incbin "src/web/static/view.js"
view_js_len equ $ - view_js
LSTR t_css, "text/css; charset=utf-8"
LSTR t_js, "text/javascript; charset=utf-8"
LSTR t_ico, "image/x-icon"
LSTR t_png, "image/png"
LSTR h_cache, "cache-control"
LSTR h_nosniff, "x-content-type-options"
LSTR v_nosniff, "nosniff"
LSTR v_revalidate, "no-cache"
LSTR v_day, "public, max-age=86400"
global cookie_theme, cookie_theme_len
cookie_theme: db "zipline_theme"
cookie_theme_len equ $ - cookie_theme

section .text

; header(name, len, value, len)
%macro HEADER 2
    lea rdi, [%1]
    mov esi, %1_len
    lea rdx, [%2]
    mov ecx, %2_len
    call res_header
%endmacro

; chosen_theme() -> rax = the theme id the browser asked for, or the
; instance's default, rdx = length
FUNC chosen_theme
    lea rdi, [cookie_theme]
    mov esi, cookie_theme_len
    sub rsp, 8
    call get_cookie
    add rsp, 8
    test rax, rax
    jz .default
    test rdx, rdx
    jz .default
    ret
.default:
    mov rax, [st_theme_default]
    mov rdx, [st_theme_default + 8]
    ret

; GET /assets/app.css
FUNC st_css
    sub rsp, 8
    HEADER h_cache, v_revalidate
    add rsp, 8
    mov edi, 200
    lea rsi, [t_css]
    mov edx, t_css_len
    lea rcx, [css]
    mov r8d, css_len
    jmp reply

; GET /assets/app.js
FUNC st_js
    sub rsp, 8
    HEADER h_cache, v_revalidate
    add rsp, 8
    mov edi, 200
    lea rsi, [t_js]
    mov edx, t_js_len
    lea rcx, [js]
    mov r8d, js_len
    jmp reply

; GET /assets/view.css
FUNC st_view_css
    sub rsp, 8
    HEADER h_cache, v_revalidate
    add rsp, 8
    mov edi, 200
    lea rsi, [t_css]
    mov edx, t_css_len
    lea rcx, [view_css]
    mov r8d, view_css_len
    jmp reply

; GET /assets/view.js
FUNC st_view_js
    sub rsp, 8
    HEADER h_cache, v_revalidate
    add rsp, 8
    mov edi, 200
    lea rsi, [t_js]
    mov edx, t_js_len
    lea rcx, [view_js]
    mov r8d, view_js_len
    jmp reply

; GET /assets/theme.css
FUNC st_theme_css
    push rbx
    push r12
    push r13
    HEADER h_cache, v_revalidate
    mov edi, THEME_CSS_MAX
    call sb_new
    mov rbx, rax
    call chosen_theme
    mov rsi, rax
    mov rdi, rbx
    mov rcx, [st_theme_dark]
    mov r8, [st_theme_dark + 8]
    mov r9, [st_theme_light]
    push qword [st_theme_light + 8]     ; the seventh argument
    call theme_css
    add rsp, 8
    mov edi, 200
    lea rsi, [t_css]
    mov edx, t_css_len
    mov rcx, [rbx + SB.ptr]
    mov r8, [rbx + SB.len]
    call reply
    pop r13
    pop r12
    pop rbx
    ret

; GET /manifest.json
FUNC st_manifest
    push rbx
    push r12
    push r13
    cmp qword [st_pwa_enabled], 0
    je .off
    mov edi, 8192
    call sb_new
    mov rbx, rax
    mov rdi, rax
%macro TEXT 2
    SBL %1
    mov rsi, [%2]
    mov rdx, [%2 + 8]
    call json_escape
%endmacro
    TEXT `{"name":"`, st_pwa_title
    TEXT `","short_name":"`, st_pwa_short_name
    TEXT `","description":"`, st_pwa_description
    TEXT `","theme_color":"`, st_pwa_theme_color
    TEXT `","background_color":"`, st_pwa_background_color
    SBL `","start_url":"/","display":"standalone","icons":[`
%macro SIZE 2+
    SBL %1, `{"src":"/favicon-`, %2, `x`, %2, `.png","sizes":"`, %2, `x`, %2, `","type":"image/png"}`
%endmacro
    SIZE "", "16"
    SIZE ",", "32"
    SIZE ",", "64"
    SIZE ",", "128"
    SIZE ",", "512"
    SBL "]}"
    mov edi, 200
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call reply_json
    jmp .out
.off:
    call not_found
.out:
    pop r13
    pop r12
    pop rbx
    ret

; st_icon(): /favicon.ico and the sizes; the request's path says which
FUNC st_icon
    push rbx
    push r12
    push r13
    mov r12, [request + REQ.target_ptr]
    inc r12                         ; past '/'
    mov r13, [request + REQ.path_len]
    dec r13
    lea rbx, [icons]
.find:
    lea rax, [icons_end]
    cmp rbx, rax
    jae .missing
    mov rdi, [rbx]
    mov rsi, [rbx + 8]
    mov rdx, r12
    mov rcx, r13
    call mem_eq
    test eax, eax
    jnz .found
    add rbx, ICON_size
    jmp .find
.found:
    cmp qword [rbx + 32], 0
    je .send
    cmp qword [st_pwa_enabled], 0
    je .missing
.send:
    HEADER h_cache, v_day
    HEADER h_nosniff, v_nosniff
    mov edi, 200
    lea rsi, [t_png]
    mov edx, t_png_len
    cmp qword [rbx + 32], 0
    jne .body
    lea rsi, [t_ico]
    mov edx, t_ico_len
.body:
    mov rcx, [rbx + 16]
    mov r8, [rbx + 24]
    call reply
    jmp .out
.missing:
    call not_found
.out:
    pop r13
    pop r12
    pop rbx
    ret
