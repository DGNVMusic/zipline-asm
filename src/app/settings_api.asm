; What the settings endpoints need outside the database.

%include "macros.inc"
%include "structs.inc"
%include "endpoint.inc"

extern json_get, json_parse, sb_new, sb_put, mem_eq, req_arena
extern settings_changed

%define STAT_SIZE 144
%define STAT_MODE 24
%define S_IFMT    0o170000
%define S_IFDIR   0o040000
%define S_IFREG   0o100000

section .rodata
LSTR k_temp, "coreTempDirectory"
LSTR k_avatar, "websiteDefaultAvatar"
LSTR k_tos, "websiteTos"
LSTR k_links, "websiteExternalLinks"
LSTR k_upload, "discordOnUploadEmbed"
LSTR k_shorten, "discordOnShortenEmbed"
LSTR k_request, "discordOnFileRequestEmbed"
LSTR slash, "/"
%macro ISSUE 3
%1: db `[{"path":["`, %2, `"],"message":"`, %3, `"}]`
%1_len equ $ - %1
%endmacro
ISSUE no_directory, "coreTempDirectory", "Directory does not exist"
ISSUE no_avatar, "websiteDefaultAvatar", "File does not exist"
ISSUE no_tos, "websiteTos", "File does not exist"
ISSUE bad_links, "websiteExternalLinks", "Invalid JSON"
ISSUE bad_embed, "discordEmbed", "Invalid JSON"

section .text

; string_of(object, name, len) -> rax = the member when it is a non-empty string
string_of:
    sub rsp, 8
    call json_get
    add rsp, 8
    test rax, rax
    jz .out
    cmp qword [rax + JSON.type], J_STRING
    jne .none
    cmp qword [rax + JSON.len], 0
    je .none
.out:
    ret
.none:
    xor eax, eax
    ret

; file_type(node) -> rax = the S_IFMT bits of the file it names, or 0
file_type:
    push rbx
    push r12
    sub rsp, STAT_SIZE + 8
    mov rbx, rdi
    mov rdi, [rbx + JSON.len]
    cmp rdi, 4096
    ja .none
    inc rdi
    call sb_new
    mov r12, rax
    mov rdi, rax
    SBM [rbx + JSON.ptr], [rbx + JSON.len]
    mov rax, [r12 + SB.ptr]
    add rax, [r12 + SB.len]
    mov byte [rax], 0
    mov edi, AT_FDCWD
    mov rsi, [r12 + SB.ptr]
    mov rdx, rsp
    xor r10d, r10d
    SYSCALL SYS_newfstatat
    test rax, rax
    jnz .none
    mov eax, [rsp + STAT_MODE]
    and eax, S_IFMT
    jmp .out
.none:
    xor eax, eax
.out:
    add rsp, STAT_SIZE + 8
    pop r12
    pop rbx
    ret

; make_absolute(node): a relative path is taken from the working directory
make_absolute:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov rax, [rbx + JSON.ptr]
    cmp byte [rax], '/'
    je .out
    mov rdi, [rbx + JSON.len]
    add rdi, 4096 + 8
    call sb_new
    mov r12, rax
    mov rdi, [rax + SB.ptr]
    mov esi, 4096
    SYSCALL SYS_getcwd
    test rax, rax
    js .out
    dec rax
    mov [r12 + SB.len], rax
    mov rdi, r12
    SBL "/"
    SBM [rbx + JSON.ptr], [rbx + JSON.len]
    mov rax, [r12 + SB.ptr]
    mov [rbx + JSON.ptr], rax
    mov rax, [r12 + SB.len]
    mov [rbx + JSON.len], rax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; parse_member(object, name, len) -> 1, having replaced a string member by the
; JSON it holds; 0 when that is not JSON
parse_member:
    push rbx
    push r12
    sub rsp, 8
    call json_get
    test rax, rax
    jz .yes
    cmp qword [rax + JSON.type], J_STRING
    jne .yes
    mov rbx, rax
    mov rdi, [req_arena]
    mov rsi, [rbx + JSON.ptr]
    mov rdx, [rbx + JSON.len]
    call json_parse
    test rax, rax
    js .no
    mov rcx, [rax + JSON.type]
    mov [rbx + JSON.type], rcx
    mov rcx, [rax + JSON.ptr]
    mov [rbx + JSON.ptr], rcx
    mov rcx, [rax + JSON.len]
    mov [rbx + JSON.len], rcx
    mov rcx, [rax + JSON.child]
    mov [rbx + JSON.child], rcx
.yes:
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

%macro REFUSE 1
    lea rax, [%1]
    mov edx, %1_len
    jmp .out
%endmacro

; PATH_MEMBER name, wanted type, refusal
%macro PATH_MEMBER 3
    mov rdi, rbx
    lea rsi, [%1]
    mov edx, %1_len
    call string_of
    test rax, rax
    jz %%done
    mov r12, rax
    mov rdi, rax
    call file_type
    cmp eax, %2
    je %%done
    REFUSE %3
%%done:
%endmacro

%macro JSON_MEMBER 2
    mov rdi, rbx
    lea rsi, [%1]
    mov edx, %1_len
    call parse_member
    test eax, eax
    jnz %%done
    REFUSE %2
%%done:
%endmacro

; settings_verify(body) -> 0 | (rax, rdx) = the issues
FUNC settings_verify
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    PATH_MEMBER k_temp, S_IFDIR, no_directory
    PATH_MEMBER k_avatar, S_IFREG, no_avatar
    mov rdi, rbx
    lea rsi, [k_avatar]
    mov edx, k_avatar_len
    call string_of
    test rax, rax
    jz .tos
    mov rdi, rax
    call make_absolute
.tos:
    PATH_MEMBER k_tos, S_IFREG, no_tos
    JSON_MEMBER k_links, bad_links
    JSON_MEMBER k_upload, bad_embed
    JSON_MEMBER k_shorten, bad_embed
    JSON_MEMBER k_request, bad_embed
    xor eax, eax
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; every worker reads the settings again
FUNC settings_changed_reply
    sub rsp, 8
    call settings_changed
    add rsp, 8
    xor eax, eax
    ret
